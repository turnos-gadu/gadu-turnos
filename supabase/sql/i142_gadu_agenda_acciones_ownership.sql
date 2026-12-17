-- ============================================================================
-- GADU TURNOS · I142 · P1-B (F-12): ownership activo en acciones de agenda
--
-- Objetivo:
--   · Un ex-empleado con membersía inactiva NO puede operar por su
--     staff_user_id histórico.
--   · Owner conserva acceso total.
--   · Staff/profesional asignado solo si su membresía está activa.
--
-- Funciones:
--   · gadu_marcar_no_disponible (rama solicitud y rama turno)
--   · gadu_deshacer_aprobacion
--   · solicitud_rechazar (hardening 3VL de i141; sin editar i141 ni su test)
--
-- Regla:
--   owner
--   o (staff_user_id = auth.uid() Y existe miembro activo en el salón)
--   o (profesional_id = m.id Y m.user_id = auth.uid() Y m.activo IS TRUE)
--
-- Se usa IS NOT DISTINCT FROM para no permitir el fail-open de tres valores
-- cuando staff_user_id/profesional_id son NULL.
--
-- Mantiene firmas, SECURITY DEFINER, search_path, FOR UPDATE, grants y
-- begin/commit + notify pgrst. No edita i134 ni i141.
-- ============================================================================

begin;

create or replace function public.gadu_marcar_no_disponible(
    p_solicitud_id bigint default null,
    p_turno_id     bigint default null,
    p_motivo       text default 'No disponible'
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid       uuid := auth.uid();
    v_s         record;
    v_t         record;
    v_salon     uuid;
    v_miembro   uuid;
    v_staff     uuid;
    v_duracion  integer;
    v_fin_ts    timestamp;
    v_fin       time;
    v_bloqueo   bigint;
    v_es_owner  boolean := false;
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;
    if (p_solicitud_id is null) = (p_turno_id is null) then
        raise exception 'objetivo_invalido';
    end if;

    if p_solicitud_id is not null then
        select s.* into v_s
          from public.solicitudes_reserva s
         where s.id = p_solicitud_id
         for update;
        if not found then raise exception 'solicitud_no_existe'; end if;
        if v_s.estado <> 'pendiente' then raise exception 'solicitud_no_pendiente'; end if;

        v_salon := v_s.salon_id;
        v_es_owner := public.es_owner(v_salon);
        if not v_es_owner and not (
            (v_s.staff_user_id is not distinct from v_uid and exists (
                select 1 from public.miembros_salon m
                 where m.salon_id = v_salon
                   and m.user_id = v_uid
                   and m.activo is true
            ))
            or exists (
                select 1 from public.miembros_salon m
                 where m.id = v_s.profesional_id
                   and m.salon_id = v_salon
                   and m.user_id = v_uid
                   and m.activo is true
            )
        ) then
            raise exception 'sin_permisos';
        end if;

        if v_s.profesional_id is not null then
            select m.id, m.user_id into v_miembro, v_staff
              from public.miembros_salon m
             where m.id = v_s.profesional_id
               and m.salon_id = v_salon
               and m.activo
               and m.user_id is not null;
        else
            select m.id, m.user_id into v_miembro, v_staff
              from public.miembros_salon m
             where m.salon_id = v_salon
               and m.rol = 'owner'
               and m.activo
               and m.user_id is not null
             limit 1;
        end if;
        if v_miembro is null then raise exception 'profesional_no_disponible'; end if;

        perform pg_advisory_xact_lock(
            hashtextextended(v_salon::text || ':' || coalesce(v_staff::text, 'owner') || ':' || v_s.fecha::text, 0)
        );

        -- Revalidar después del lock.
        select s.* into v_s
          from public.solicitudes_reserva s
         where s.id = p_solicitud_id
         for update;
        if v_s.estado <> 'pendiente' then raise exception 'solicitud_no_pendiente'; end if;

        v_duracion := greatest(coalesce(nullif((select sr.servicio_duracion from public.solicitudes_reserva sr where sr.id = p_solicitud_id), 0), 60), 1);
        select (s.fecha + s.hora) + make_interval(mins => v_duracion)
          into v_fin_ts
          from public.solicitudes_reserva s where s.id = p_solicitud_id;
        if v_fin_ts::date <> (select s.fecha from public.solicitudes_reserva s where s.id = p_solicitud_id) then
            raise exception 'duracion_invalida';
        end if;
        v_fin := v_fin_ts::time;

        select b.id into v_bloqueo
          from public.profesional_bloqueos b
         where b.salon_id = v_salon
           and b.miembro_id = v_miembro
           and b.fecha = (select s.fecha from public.solicitudes_reserva s where s.id = p_solicitud_id)
           and b.hora_inicio = (select s.hora from public.solicitudes_reserva s where s.id = p_solicitud_id)
           and b.hora_fin = v_fin
           and b.activo
         limit 1;

        if v_bloqueo is null then
            insert into public.profesional_bloqueos
                (salon_id, miembro_id, fecha, hora_inicio, hora_fin, motivo, activo)
            select v_salon, v_miembro, s.fecha, s.hora, v_fin,
                   nullif(btrim(coalesce(p_motivo, '')), ''), true
              from public.solicitudes_reserva s where s.id = p_solicitud_id
            returning id into v_bloqueo;
        end if;

        update public.solicitudes_reserva
           set estado = 'rechazada',
               notas = coalesce(nullif(btrim(coalesce(p_motivo, '')), ''), notas),
               actualizado_en = now()
         where id = p_solicitud_id;

        return jsonb_build_object('ok', true, 'tipo', 'solicitud',
                                  'id', p_solicitud_id, 'bloqueo_id', v_bloqueo);
    end if;

    -- Turno existente.
    select t.* into v_t
      from public.turnos t
     where t.id = p_turno_id
     for update;
    if not found then raise exception 'turno_no_existe'; end if;
    if lower(coalesce(v_t.status, '')) in ('completed', 'realizado', 'cancelled', 'cancelado') then
        raise exception 'turno_cerrado';
    end if;

    v_salon := v_t.salon_id;
    v_es_owner := public.es_owner(v_salon);
    if not v_es_owner and not (
        v_t.staff_user_id is not distinct from v_uid
        and exists (
            select 1 from public.miembros_salon m
             where m.salon_id = v_salon
               and m.user_id = v_uid
               and m.activo is true
        )
    ) then
        raise exception 'sin_permisos';
    end if;

    select m.id, m.user_id into v_miembro, v_staff
      from public.miembros_salon m
     where m.salon_id = v_salon
       and m.activo
       and m.user_id = v_t.staff_user_id
     limit 1;
    if v_miembro is null and v_es_owner then
        select m.id, m.user_id into v_miembro, v_staff
          from public.miembros_salon m
         where m.salon_id = v_salon
           and m.rol = 'owner'
           and m.activo
           and m.user_id is not null
         limit 1;
    end if;
    if v_miembro is null then raise exception 'profesional_no_disponible'; end if;

    perform pg_advisory_xact_lock(
        hashtextextended(v_salon::text || ':' || coalesce(v_staff::text, 'owner') || ':' || v_t.appointment_date::text, 0)
    );

    -- Duración real del servicio si existe; fallback 60.
    select coalesce(nullif(s.duracion_minutos, 0), 60)
      into v_duracion
      from public.servicios s
     where s.id = v_t.servicio_id and s.salon_id = v_salon;
    if v_duracion is null or v_duracion < 1 then v_duracion := 60; end if;

    v_fin_ts := (v_t.appointment_date + v_t.appointment_time) + make_interval(mins => v_duracion);
    if v_fin_ts::date <> v_t.appointment_date then raise exception 'duracion_invalida'; end if;
    v_fin := v_fin_ts::time;

    select b.id into v_bloqueo
      from public.profesional_bloqueos b
     where b.salon_id = v_salon
       and b.miembro_id = v_miembro
       and b.fecha = v_t.appointment_date
       and b.hora_inicio = v_t.appointment_time
       and b.hora_fin = v_fin
       and b.activo
     limit 1;

    if v_bloqueo is null then
        insert into public.profesional_bloqueos
            (salon_id, miembro_id, fecha, hora_inicio, hora_fin, motivo, activo)
        values
            (v_salon, v_miembro, v_t.appointment_date, v_t.appointment_time, v_fin,
             nullif(btrim(coalesce(p_motivo, '')), ''), true)
        returning id into v_bloqueo;
    end if;

    update public.turnos
       set status = 'cancelled'
     where id = p_turno_id;

    return jsonb_build_object('ok', true, 'tipo', 'turno',
                              'id', p_turno_id, 'bloqueo_id', v_bloqueo);
end $$;

create or replace function public.gadu_deshacer_aprobacion(p_solicitud_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid      uuid := auth.uid();
    v_s        record;
    v_t        record;
    v_salon    uuid;
    v_es_owner boolean;
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;

    select s.* into v_s
      from public.solicitudes_reserva s
     where s.id = p_solicitud_id
     for update;
    if not found then raise exception 'solicitud_no_existe'; end if;
    if v_s.estado <> 'aprobada' or v_s.turno_id is null then
        raise exception 'solicitud_no_aprobada';
    end if;

    v_salon := v_s.salon_id;
    v_es_owner := public.es_owner(v_salon);
    if not v_es_owner and not (
        (v_s.staff_user_id is not distinct from v_uid and exists (
            select 1 from public.miembros_salon m
             where m.salon_id = v_salon
               and m.user_id = v_uid
               and m.activo is true
        ))
        or exists (
            select 1 from public.miembros_salon m
             where m.id = v_s.profesional_id
               and m.salon_id = v_salon
               and m.user_id = v_uid
               and m.activo is true
        )
    ) then
        raise exception 'sin_permisos';
    end if;

    select t.* into v_t
      from public.turnos t
     where t.id = v_s.turno_id
     for update;
    if not found then raise exception 'turno_no_existe'; end if;
    if lower(coalesce(v_t.status, '')) <> 'confirmed' then
        raise exception 'turno_cerrado';
    end if;
    if v_t.created_at is null or v_t.created_at < now() - interval '2 minutes' then
        raise exception 'undo_vencido';
    end if;

    -- No deshacer si la dueña/staff ya editó datos del turno aprobado.
    if v_t.price is distinct from coalesce(v_s.servicio_precio, 0)
       or v_t.service_type is distinct from coalesce(v_s.servicio_nombre, '')
       or v_t.client_name is distinct from v_s.cliente_nombre
       or v_t.appointment_date is distinct from v_s.fecha
       or v_t.appointment_time is distinct from v_s.hora
       or v_t.servicio_id is distinct from v_s.servicio_id then
        raise exception 'turno_editado';
    end if;

    perform pg_advisory_xact_lock(
        hashtextextended(v_salon::text || ':' || coalesce(v_t.staff_user_id::text, 'owner') || ':' || v_t.appointment_date::text, 0)
    );

    update public.turnos
       set status = 'cancelled'
     where id = v_t.id;

    update public.solicitudes_reserva
       set estado = 'pendiente',
           turno_id = null,
           actualizado_en = now()
     where id = p_solicitud_id;

    return jsonb_build_object('ok', true, 'solicitud_id', p_solicitud_id, 'turno_id', v_t.id);
end $$;


create or replace function public.solicitud_rechazar(p_id bigint, p_motivo text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    s record;
    v_motivo text := nullif(btrim(coalesce(p_motivo, '')), '');
    v_uid uuid := auth.uid();
begin
    if v_uid is null then
        raise exception 'sin_sesion';
    end if;

    select * into s
      from public.solicitudes_reserva
     where id = p_id
     for update;

    if not found then
        raise exception 'solicitud_no_existe';
    end if;
    if not public.es_owner(s.salon_id)
       and not (
           (s.staff_user_id is not distinct from v_uid and exists (
               select 1 from public.miembros_salon m
                where m.salon_id = s.salon_id
                  and m.user_id = v_uid
                  and m.activo is true
           ))
           or exists (
               select 1 from public.miembros_salon m
                where m.id = s.profesional_id
                  and m.salon_id = s.salon_id
                  and m.user_id = v_uid
                  and m.activo is true
           )
       ) then
        raise exception 'sin_permisos';
    end if;
    if s.estado <> 'pendiente' then
        raise exception 'solicitud_no_pendiente';
    end if;

    update public.solicitudes_reserva
       set estado = 'rechazada',
           notas = coalesce(v_motivo, notas),
           actualizado_en = now()
     where id = p_id;
end $$;

revoke all on function public.gadu_marcar_no_disponible(bigint, bigint, text) from public, anon;
grant execute on function public.gadu_marcar_no_disponible(bigint, bigint, text) to authenticated;

revoke all on function public.solicitud_rechazar(bigint, text) from public;
grant execute on function public.solicitud_rechazar(bigint, text) to authenticated;

revoke all on function public.gadu_deshacer_aprobacion(bigint) from public, anon;
grant execute on function public.gadu_deshacer_aprobacion(bigint) to authenticated;

notify pgrst, 'reload schema';

commit;
