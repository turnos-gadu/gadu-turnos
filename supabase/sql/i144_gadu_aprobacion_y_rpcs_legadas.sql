-- ============================================================================
-- GADU TURNOS · I144 · F-20 + F-08
--
-- F-20 · Falso horario_ocupado al aprobar para una empleada
--   · En solicitud_aprobar, el caso t.staff_user_id IS NULL (turno legado
--     sin staff asignado) solo debe chocar cuando el PROFESIONAL DESTINO
--     es el owner.
--   · Se agrega v_prof_es_owner:
--       - rama con profesional_id: (v_prof.rol = 'owner');
--       - rama sin profesional_id: true (el destino resuelto es el owner).
--   - El solapamiento usa v_prof_es_owner; v_es_owner queda solo
--     como autorizacion del aprobador.
--   · Se conserva la versión vigente de i140 (precio/lista, folio cliente,
--     teléfono, seña, lock y revalidaciones), firma, SECURITY DEFINER,
--     search_path, alias aprobar_solicitud y grants a authenticated.
--
-- F-08 · RPCs legadas anónimas
--   · Se revoca EXECUTE a public, anon y authenticated de
--     public_crear_solicitud(...) y reservar_turno_liberado(...).
--   · No se toca el grant explícito a service_role de public_crear_solicitud.
--   · No se revoca publicar_turno_liberado (sigue usada por index.html).
--
-- No edita i69, i71, i100, i140 ni ninguna migración existente.
-- ============================================================================

begin;

create or replace function public.solicitud_aprobar(p_id bigint)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare
    s             record;
    v_prof        record;
    v_cliente     bigint;
    v_cliente_user uuid;
    v_turno       bigint;
    v_staff       uuid;
    v_es_owner    boolean;
    v_prof_es_owner boolean := false;
    v_hoy         date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
    v_ahora       time := (now() at time zone 'America/Argentina/Buenos_Aires')::time;
    v_duracion    integer;
    v_inicio      integer;
    v_fin         integer;
    v_sena        integer := 0;
    v_plan_pro    boolean := false;
    v_miembro     uuid;
    v_horario_ok  boolean := false;
begin
    select * into s
      from public.solicitudes_reserva
     where id = p_id
     for update;

    if not found then
        raise exception 'solicitud_no_existe';
    end if;
    if not public.es_miembro(s.salon_id) then
        raise exception 'sin_permisos';
    end if;
    if s.estado <> 'pendiente' then
        raise exception 'solicitud_no_pendiente';
    end if;
    if s.fecha < v_hoy or (s.fecha = v_hoy and s.hora <= v_ahora) then
        raise exception 'solicitud_vencida';
    end if;
    if coalesce(s.requiere_sena, false) and coalesce(s.sena_estado, 'no_requiere') = 'pendiente' then
        raise exception 'sena_pendiente';
    end if;

    v_es_owner := public.es_owner(s.salon_id);
    v_plan_pro := public.gadu_es_pro(s.salon_id);

    if s.profesional_id is not null then
        select m.id, m.user_id, m.rol
          into v_prof
          from public.miembros_salon m
         where m.id = s.profesional_id
           and m.salon_id = s.salon_id
           and m.activo
           and m.user_id is not null;

        if not found then
            raise exception 'profesional_no_disponible';
        end if;
        v_prof_es_owner := (v_prof.rol = 'owner');
        if not v_plan_pro and v_prof.rol <> 'owner' then
            raise exception 'plan_no_permite_profesional';
        end if;

        v_staff := v_prof.user_id;
        v_miembro := v_prof.id;
    else
        select m.id, m.user_id into v_miembro, v_staff
          from public.miembros_salon m
         where m.salon_id = s.salon_id
           and m.rol = 'owner'
           and m.activo
           and m.user_id is not null
         limit 1;

        if v_miembro is null then
            raise exception 'profesional_no_disponible';
        end if;
        v_prof_es_owner := true;
        if v_staff is null then
            v_staff := auth.uid();
        end if;
    end if;

    if not v_es_owner and v_staff is distinct from auth.uid() then
        raise exception 'sin_permisos';
    end if;

    perform pg_advisory_xact_lock(
        hashtextextended(
            s.salon_id::text || ':' || coalesce(v_staff::text, 'owner') || ':' || s.fecha::text,
            0
        )
    );

    -- Revalidar después del lock: la solicitud pudo cambiar.
    if not exists (
        select 1 from public.solicitudes_reserva sr
         where sr.id = p_id and sr.estado = 'pendiente'
    ) then
        raise exception 'solicitud_no_pendiente';
    end if;

    v_duracion := coalesce(nullif(s.servicio_duracion, 0), 60);
    if v_duracion < 1 then v_duracion := 60; end if;
    v_inicio := (extract(epoch from s.hora)::integer / 60);
    v_fin := v_inicio + v_duracion;

    -- P0 · revalidar que el día/hora siga dentro de un tramo vigente.
    -- No usamos gadu_reserva_disponibilidad porque la solicitud actual sigue
    -- pendiente y se excluiría a sí misma.
    select exists (
        select 1
          from public.profesional_horarios h
         where h.miembro_id = v_miembro
           and h.salon_id = s.salon_id
           and h.activo
           and h.dia_semana = extract(dow from s.fecha)::int
           and s.hora >= h.hora_inicio
           and (s.hora + make_interval(mins => v_duracion)) <= h.hora_fin
    ) into v_horario_ok;

    if not v_horario_ok then
        -- Compatibilidad explícita: solo un profesional sin NINGUNA fila y
        -- con horarios_legacy=true conserva el fallback 09–20.
        if not (
            exists (
                select 1 from public.miembros_salon m
                 where m.id = v_miembro
                   and m.salon_id = s.salon_id
                   and m.horarios_legacy
            )
            and not exists (
                select 1 from public.profesional_horarios h2
                 where h2.miembro_id = v_miembro
                   and h2.salon_id = s.salon_id
            )
            and s.hora >= time '09:00'
            and (s.hora + make_interval(mins => v_duracion)) <= time '20:00'
        ) then
            raise exception 'horario_no_disponible';
        end if;
    end if;

    if s.profesional_id is not null and exists (
        select 1
          from public.profesional_bloqueos bl
         where bl.miembro_id = s.profesional_id
           and bl.salon_id = s.salon_id
           and bl.activo
           and bl.fecha = s.fecha
           and v_inicio < (extract(epoch from bl.hora_fin)::integer / 60)
           and (extract(epoch from bl.hora_inicio)::integer / 60) < v_fin
    ) then
        raise exception 'horario_ocupado';
    end if;

    if exists (
        select 1
          from public.turnos t
          left join public.servicios v on v.id = t.servicio_id
         where t.salon_id = s.salon_id
           and t.appointment_date = s.fecha
           and t.status not in ('cancelled', 'cancelado')
           and (
                t.staff_user_id = v_staff
                or (v_prof_es_owner and t.staff_user_id is null)
           )
           and (
                v_inicio < ((extract(epoch from t.appointment_time)::integer / 60)
                   + greatest(coalesce(nullif(v.duracion_minutos, 0), 60), 1))
           )
           and (
                ((extract(epoch from t.appointment_time)::integer / 60) < v_fin)
           )
    ) then
        raise exception 'horario_ocupado';
    end if;

    -- I116 · la ficha puede no tener cuenta (reserva anónima).
    select c.id, c.user_id
      into v_cliente, v_cliente_user
      from public.clientes c
     where c.salon_id = s.salon_id
       and public.gadu_normalizar_telefono(c.telefono)
           = public.gadu_normalizar_telefono(s.cliente_telefono)
     limit 1;

    if v_cliente is null then
        insert into public.clientes (salon_id, user_id, nombre, telefono, staff_user_id)
        values (s.salon_id, null, s.cliente_nombre, s.cliente_telefono, v_staff)
        returning id into v_cliente;
        v_cliente_user := null;
    end if;

    -- P0 · una ficha creada por la dueña pudo quedar con user_id = dueña/staff
    -- por el DEFAULT auth.uid(). Nunca asignamos ese ownership a la clienta.
    if v_cliente_user is not null and exists (
        select 1 from public.miembros_salon m
         where m.salon_id = s.salon_id
           and m.user_id = v_cliente_user
    ) then
        update public.clientes set user_id = null where id = v_cliente;
        v_cliente_user := null;
    end if;

    if coalesce(s.sena_estado, 'no_requiere') = 'recibida' then
        v_sena := coalesce(s.sena_monto, 0);
    end if;

    insert into public.turnos
        (salon_id, user_id, cliente_id, servicio_id, client_name, service_type,
         appointment_date, appointment_time, price, precio_lista, precio_tipo,
         descuento_puntos, sena, notes, status, staff_user_id)
    values
        (s.salon_id, v_cliente_user, v_cliente, s.servicio_id, s.cliente_nombre,
         coalesce(s.servicio_nombre, ''), s.fecha, s.hora,
         coalesce(s.servicio_precio, 0), coalesce(s.servicio_precio, 0), 'lista',
         0, v_sena,
         'Solicitud online · ' || s.cliente_telefono, 'confirmed', v_staff)
    returning id into v_turno;

    update public.solicitudes_reserva
       set estado = 'aprobada',
           turno_id = v_turno,
           staff_user_id = v_staff,
           actualizado_en = now()
     where id = p_id;

    return v_turno;
end $$;


revoke all on function public.solicitud_aprobar(bigint) from public;
grant execute on function public.solicitud_aprobar(bigint) to authenticated;

-- F-08 · RPCs legadas: sin acceso para clientes anónimos/autenticados.
revoke execute on function public.public_crear_solicitud(
    uuid, text, text, date, time, bigint
) from public, anon, authenticated;

revoke execute on function public.reservar_turno_liberado(
    uuid, text, text, text
) from public, anon, authenticated;

notify pgrst, 'reload schema';

commit;
