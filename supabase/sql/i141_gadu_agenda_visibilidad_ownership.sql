-- ============================================================================
-- GADU TURNOS · I141 · P1-A: visibilidad de publicados y ownership de rechazo
--
-- F-10:
--   · gadu_reserva_disponibilidad filtra el CTE de profesionales por
--     miembros_salon.horario_publicado_en IS NOT NULL.
--   · gadu_reserva_solicitud_v2 filtra igual la selección de v_prof.
--   · No se filtra por filas activas: un profesional publicado con todas
--     sus filas inactivas sigue entrando y devuelve cerrado (cerrado=true).
--   · Se conserva el fallback legado 09-20 solo con horarios_legacy=true y
--     cero filas (i138 backfillea el flag de esos legados).
--
-- F-11:
--   · solicitud_rechazar ya no acepta a cualquier es_miembro.
--   · Solo owner o staff/profesional asignado con membresía activa:
--       s.staff_user_id = auth.uid()  (con miembro activo en el salón)
--       o s.profesional_id = m.id con m.user_id = auth.uid() y m.activo=true.
--   · Se mantienen firma, FOR UPDATE, grant a authenticated y el alias
--     rechazar_solicitud (que sigue delegando en esta función).
--
-- Prerrequisito: i138 aplicada (columna horario_publicado_en).
-- Idempotente: CREATE OR REPLACE; no se editan migraciones anteriores.
-- ============================================================================

begin;

create or replace function public.gadu_reserva_disponibilidad(
    p_salon_id       uuid,
    p_profesional_id uuid,
    p_servicio_id    bigint,
    p_fecha          date
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_salon       record;
    v_servicio    record;
    v_hoy         date;
    v_ahora       timestamp;
    v_duracion    integer;
    v_slots       jsonb;
    v_configurado boolean := false;
    v_cerrado     boolean := false;
begin
    if p_fecha is null or p_servicio_id is null then
        raise exception 'fecha_invalida';
    end if;

    v_ahora := now() at time zone 'America/Argentina/Buenos_Aires';
    v_hoy := v_ahora::date;

    -- I118 · diagnóstico del salón, con mensajes que se distinguen.
    select s.*
      into v_salon
      from public.salones s
     where s.id = p_salon_id;

    if not found then
        raise exception 'salon_no_existe'
            using hint = 'El id no corresponde a un salón de este proyecto. Revisá el ref de Supabase.';
    end if;

    if v_salon.activo is not true then
        raise exception 'salon_inactivo'
            using hint = 'El salón existe pero está desactivado (salones.activo = false).';
    end if;

    -- I138 · configuración explícita: un profesional puede estar publicado
    -- incluso con la semana vacía (cerrado); ya no se infiere sólo de las filas.
    select exists (
        select 1
          from public.miembros_salon m
         where m.salon_id = p_salon_id
           and m.activo
           and m.user_id is not null
           and (public.gadu_es_pro(p_salon_id) or m.rol = 'owner')
           and (p_profesional_id is null or m.id = p_profesional_id)
           and m.horario_publicado_en is not null
    ) into v_configurado;

    if p_fecha < v_hoy then
        return jsonb_build_object(
            'slots', '[]'::jsonb,
            'configurado', v_configurado,
            'cerrado', true,
            'motivo', 'fecha_pasada'
        );
    end if;

    if not exists (
        select 1
          from public.planes pl
         where pl.id = v_salon.plan_id
           and coalesce((pl.caracteristicas ->> 'reservas_link')::boolean, false)
    ) then
        raise exception 'reservas_no_habilitadas';
    end if;

    select v.*
      into v_servicio
      from public.servicios v
     where v.id = p_servicio_id
       and v.salon_id = p_salon_id;

    if not found then
        raise exception 'servicio_invalido';
    end if;

    -- I118 · el profesional pedido tiene que ser del salón y estar activo.
    if p_profesional_id is not null and not exists (
        select 1
          from public.miembros_salon m
         where m.id = p_profesional_id
           and m.salon_id = p_salon_id
           and m.activo
           and m.user_id is not null
    ) then
        raise exception 'profesional_no_disponible'
            using hint = 'El miembro no pertenece a este salón, está inactivo o no tiene cuenta.';
    end if;

    v_duracion := greatest(coalesce(nullif(v_servicio.duracion_minutos, 0), 60), 1);

    with profesionales as (
        select m.id as miembro_id, m.user_id, m.rol, m.horarios_legacy
          from public.miembros_salon m
          join public.salones s on s.id = m.salon_id
         where m.salon_id = p_salon_id
           and m.activo
           and m.user_id is not null
           and (p_profesional_id is null or m.id = p_profesional_id)
           and (public.gadu_es_pro(s.id) or m.rol = 'owner')
           and m.horario_publicado_en is not null
    ),
    horarios as (
        select p.miembro_id, h.hora_inicio, h.hora_fin
          from profesionales p
          join public.profesional_horarios h
            on h.miembro_id = p.miembro_id
           and h.salon_id = p_salon_id
           and h.activo
           and h.dia_semana = extract(dow from p_fecha)::int
        union all
        -- Compat: solo si el profesional NO tiene ninguna fila cargada.
        select p.miembro_id, time '09:00', time '20:00'
          from profesionales p
         where p.horarios_legacy
           and not exists (
             select 1 from public.profesional_horarios h2
              where h2.miembro_id = p.miembro_id
                and h2.salon_id = p_salon_id
         )
    )
    select coalesce(jsonb_agg(jsonb_build_object(
               'hora', to_char(q.slot_ts, 'HH24:MI'),
               'profesional_id', q.miembro_id
           ) order by q.slot_ts), '[]'::jsonb)
      into v_slots
      from (
          select distinct on (g.slot_ts) g.slot_ts, b.miembro_id
            from (
                select p.miembro_id, p.user_id, p.rol, h.hora_inicio, h.hora_fin
                  from profesionales p
                  join horarios h on h.miembro_id = p.miembro_id
            ) b
            cross join lateral generate_series(
                (p_fecha + b.hora_inicio)::timestamp,
                (p_fecha + b.hora_fin)::timestamp - make_interval(mins => v_duracion),
                interval '30 minutes'
            ) as g(slot_ts)
           where g.slot_ts > v_ahora
             and (
                 not exists (
                     select 1
                       from public.servicio_profesionales sp0
                      where sp0.miembro_id = b.miembro_id
                        and sp0.salon_id = p_salon_id
                        and sp0.activo
                 )
                 or exists (
                     select 1
                       from public.servicio_profesionales sp
                      where sp.miembro_id = b.miembro_id
                        and sp.salon_id = p_salon_id
                        and sp.servicio_id = p_servicio_id
                        and sp.activo
                 )
             )
             and not exists (
                 select 1
                   from public.profesional_bloqueos bl
                  where bl.miembro_id = b.miembro_id
                    and bl.salon_id = p_salon_id
                    and bl.activo
                    and bl.fecha = p_fecha
                    and g.slot_ts < (p_fecha + bl.hora_fin)::timestamp
                    and (p_fecha + bl.hora_inicio)::timestamp
                        < g.slot_ts + make_interval(mins => v_duracion)
             )
             and not exists (
                 select 1
                   from public.turnos t
                   left join public.servicios sv on sv.id = t.servicio_id
                  where t.salon_id = p_salon_id
                    and t.appointment_date = p_fecha
                    and t.status not in ('cancelled', 'cancelado')
                    and (
                        t.staff_user_id = b.user_id
                        or (b.rol = 'owner' and t.staff_user_id is null)
                    )
                    and g.slot_ts
                        < (p_fecha + t.appointment_time)::timestamp
                          + make_interval(mins => greatest(coalesce(nullif(sv.duracion_minutos, 0), 60), 1))
                    and (p_fecha + t.appointment_time)::timestamp
                        < g.slot_ts + make_interval(mins => v_duracion)
             )
             and not exists (
                 select 1
                   from public.solicitudes_reserva sr
                  where sr.salon_id = p_salon_id
                    and sr.estado = 'pendiente'
                    and sr.fecha = p_fecha
                    and (
                        sr.staff_user_id = b.user_id
                        or sr.profesional_id = b.miembro_id
                    )
                    and g.slot_ts
                        < (p_fecha + sr.hora)::timestamp
                          + make_interval(mins => greatest(coalesce(nullif(sr.servicio_duracion, 0), v_duracion), 1))
                    and (p_fecha + sr.hora)::timestamp
                        < g.slot_ts + make_interval(mins => v_duracion)
             )
           order by g.slot_ts, b.miembro_id
      ) q;

    -- I117 · ¿hay configuración pero ese día no hay ningún tramo activo?
    v_cerrado := v_configurado
      and not exists (
          select 1
            from public.profesional_horarios h
            join public.miembros_salon m on m.id = h.miembro_id
           where h.salon_id = p_salon_id
             and m.activo
             and m.salon_id = p_salon_id
             and h.activo
             and h.dia_semana = extract(dow from p_fecha)::int
             and (p_profesional_id is null or h.miembro_id = p_profesional_id)
      )
      -- I138: el fallback legado 09-20 sigue siendo agenda abierta.
      and not exists (
          select 1
            from public.miembros_salon m
           where m.salon_id = p_salon_id
             and m.activo
             and m.user_id is not null
             and (p_profesional_id is null or m.id = p_profesional_id)
             and (public.gadu_es_pro(p_salon_id) or m.rol = 'owner')
             and coalesce(m.horarios_legacy, false)
             and not exists (
                 select 1
                   from public.profesional_horarios h2
                  where h2.miembro_id = m.id
                    and h2.salon_id = p_salon_id
             )
      );

    return jsonb_build_object(
        'slots', coalesce(v_slots, '[]'::jsonb),
        'configurado', v_configurado,
        'cerrado', v_cerrado
    );
end $$;

create or replace function public.gadu_reserva_solicitud_v2(
    p_salon_id          uuid,
    p_profesional_id    uuid,
    p_cliente_nombre    text,
    p_cliente_telefono  text,
    p_fecha             date,
    p_hora              time,
    p_servicio_id       bigint
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_nombre text := btrim(coalesce(p_cliente_nombre, ''));
    v_tel text := public.gadu_normalizar_telefono(p_cliente_telefono);
    v_hoy date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
    v_ahora time := (now() at time zone 'America/Argentina/Buenos_Aires')::time;
    v_salon record;
    v_prof record;
    v_servicio record;
    v_disp jsonb;
    v_cantidad integer;
    v_id bigint;
    v_requiere_sena boolean := false;
    v_sena_monto integer := 0;
    v_sena_estado text := 'no_requiere';
begin
    if v_nombre = '' or char_length(v_nombre) > 80 then
        raise exception 'nombre_invalido';
    end if;
    if char_length(v_tel) < 6 or char_length(v_tel) > 20 then
        raise exception 'telefono_invalido';
    end if;
    if p_fecha is null then
        raise exception 'fecha_invalida';
    end if;
    if p_hora is null then
        raise exception 'hora_invalida';
    end if;
    if p_fecha < v_hoy or (p_fecha = v_hoy and p_hora <= v_ahora) then
        raise exception 'hora_invalida';
    end if;

    select s.*
      into v_salon
      from public.salones s
     where s.id = p_salon_id
       and s.activo is true;

    if not found then
        raise exception 'salon_no_disponible';
    end if;

    if not exists (
        select 1
          from public.planes pl
         where pl.id = v_salon.plan_id
           and coalesce((pl.caracteristicas ->> 'reservas_link')::boolean, false)
    ) then
        raise exception 'reservas_no_habilitadas';
    end if;

    select m.id, m.user_id, m.rol
      into v_prof
      from public.miembros_salon m
     where m.salon_id = p_salon_id
       and m.activo
       and m.user_id is not null
       and (p_profesional_id is null or m.id = p_profesional_id)
       and (public.gadu_es_pro(p_salon_id) or m.rol = 'owner')
       and m.horario_publicado_en is not null
     order by case when m.rol = 'owner' then 0 else 1 end, m.creado_en
     limit 1;

    if not found then
        raise exception 'profesional_no_disponible';
    end if;

    -- Serializa solicitudes y aprobaciones del mismo salÃ³n/profesional/fecha.
    perform pg_advisory_xact_lock(
        hashtextextended(
            p_salon_id::text || ':' || v_prof.user_id::text || ':' || p_fecha::text,
            0
        )
    );

    select v.*
      into v_servicio
      from public.servicios v
     where v.id = p_servicio_id
       and v.salon_id = p_salon_id;

    if not found then
        raise exception 'servicio_invalido';
    end if;

    v_disp := public.gadu_reserva_disponibilidad(
        p_salon_id,
        v_prof.id,
        p_servicio_id,
        p_fecha
    );

    if not exists (
        select 1
          from jsonb_array_elements(coalesce(v_disp -> 'slots', '[]'::jsonb)) s
         where s ->> 'hora' = to_char(p_hora, 'HH24:MI')
           and s ->> 'profesional_id' = v_prof.id::text
    ) then
        raise exception 'horario_no_disponible';
    end if;

    v_requiere_sena := coalesce(v_salon.sena_online_activa, false)
        and coalesce(v_salon.sena_online_monto, 0) > 0;
    v_sena_monto := case when v_requiere_sena then coalesce(v_salon.sena_online_monto, 0) else 0 end;
    v_sena_estado := case when v_requiere_sena then 'pendiente' else 'no_requiere' end;

    select count(*)
      into v_cantidad
      from public.solicitudes_reserva sr
     where sr.salon_id = p_salon_id
       and sr.cliente_telefono = v_tel
       and sr.fecha = p_fecha
       and sr.hora = p_hora
       and sr.estado = 'pendiente';

    if v_cantidad > 0 then
        raise exception 'solicitud_duplicada';
    end if;

    select count(*)
      into v_cantidad
      from public.solicitudes_reserva sr
     where sr.salon_id = p_salon_id
       and sr.cliente_telefono = v_tel
       and sr.estado = 'pendiente'
       and sr.creado_en > now() - interval '24 hours';

    if v_cantidad >= 3 then
        raise exception 'demasiadas_solicitudes';
    end if;

    insert into public.solicitudes_reserva
        (salon_id, profesional_id, staff_user_id,
         cliente_nombre, cliente_telefono, fecha, hora,
         servicio_id, servicio_nombre, servicio_precio, servicio_duracion,
         requiere_sena, sena_monto, sena_estado, estado)
    values
        (p_salon_id, v_prof.id, v_prof.user_id,
         v_nombre, v_tel, p_fecha, p_hora,
         v_servicio.id, v_servicio.nombre, v_servicio.precio_base, v_servicio.duracion_minutos,
         v_requiere_sena, v_sena_monto, v_sena_estado, 'pendiente')
    returning id into v_id;

    return jsonb_build_object(
        'id', v_id,
        'estado', 'pendiente',
        'profesional_id', v_prof.id,
        'requiere_sena', v_requiere_sena,
        'sena_monto', v_sena_monto,
        'sena_estado', v_sena_estado
    );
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
           (s.staff_user_id = v_uid and exists (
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


revoke all on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) from public;
grant execute on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) to anon, authenticated;

revoke all on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) from public;
grant execute on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) to anon, authenticated;

revoke all on function public.solicitud_rechazar(bigint, text) from public;
grant execute on function public.solicitud_rechazar(bigint, text) to authenticated;

comment on function public.solicitud_rechazar(bigint, text) is
    'GADU Turnos I69/I141: owner o staff/profesional asignado activo rechaza una solicitud pendiente; mantener alias rechazar_solicitud.';

notify pgrst, 'reload schema';

commit;
