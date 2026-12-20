-- ============================================================================
-- GADU TURNOS · I153 · Vencimiento automático de señas (tramos 4–5)
--
-- Depende de I152 (columnas sena_online_horas y sena_vence_en).
--
-- Qué hace:
--   · extrae la transición de i150 a gadu_liberar_impago_core;
--   · mantiene gadu_liberar_por_falta_de_pago con auth/permisos originales;
--   · agrega gadu_expirar_senas_vencidas (solo service_role/postgres), con
--     FOR UPDATE SKIP LOCKED y solo solicitudes pendientes con seña vencida;
--   · endurece gadu_marcar_sena (lock + estado pendiente) y reafirma el guard
--     de solicitud_aprobar;
--   · gadu_reserva_disponibilidad ignora solicitudes pendientes con seña
--     vencida para que el horario no quede bloqueado si el cron se atrasa.
--
-- No inserta en profesional_bloqueos ni agrega estados nuevos: mantiene
-- turnos.status = cancelled y solicitudes_reserva.estado = rechazada, con
-- motivo_liberacion = 'falta_pago' (misma semántica de i150).
--
-- No destructivo e idempotente. Ejecutar a mano en SQL Editor cuando se apruebe.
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

    -- I151 · modo "casilla = inicio de turno" (global).
    -- Las filas marcadas son inicios candidatos; legacy 09-20 sigue siendo rango.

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
        select p.miembro_id, h.hora_inicio, h.hora_fin, false as es_legacy
          from profesionales p
          join public.profesional_horarios h
            on h.miembro_id = p.miembro_id
           and h.salon_id = p_salon_id
           and h.activo
           and h.dia_semana = extract(dow from p_fecha)::int
        union all
        -- Compat: solo si el profesional NO tiene ninguna fila cargada.
        select p.miembro_id, time '09:00', time '20:00', true as es_legacy
          from profesionales p
         where p.horarios_legacy
           and not exists (
             select 1 from public.profesional_horarios h2
              where h2.miembro_id = p.miembro_id
                and h2.salon_id = p_salon_id
         )
    ),
    -- I151: unir filas contiguas o solapadas del mismo profesional/día y del
    -- mismo origen (filas marcadas o fallback legacy) para leer todas las
    -- casillas marcadas como un solo rango de inicios. es_legacy conserva la
    -- regla de rango anterior solo para el fallback 09-20.
    horarios_ordenados as (
        select h.miembro_id, h.es_legacy, h.hora_inicio, h.hora_fin,
               max(h.hora_fin) over (
                   partition by h.miembro_id, h.es_legacy
                   order by h.hora_inicio, h.hora_fin
                   rows between unbounded preceding and current row
               ) as max_fin_hasta
          from horarios h
    ),
    horarios_saltos as (
        select o.miembro_id, o.es_legacy, o.hora_inicio, o.hora_fin,
               case
                   when lag(o.max_fin_hasta) over (
                            partition by o.miembro_id, o.es_legacy
                            order by o.hora_inicio, o.hora_fin
                        ) is null
                        or o.hora_inicio > lag(o.max_fin_hasta) over (
                            partition by o.miembro_id, o.es_legacy
                            order by o.hora_inicio, o.hora_fin
                        )
                   then 1 else 0 end as nuevo_grupo
          from horarios_ordenados o
    ),
    horarios_grupos as (
        select s.miembro_id, s.es_legacy, s.hora_inicio, s.hora_fin,
               sum(s.nuevo_grupo) over (
                   partition by s.miembro_id, s.es_legacy
                   order by s.hora_inicio, s.hora_fin
                   rows between unbounded preceding and current row
               ) as grupo
          from horarios_saltos s
    ),
    horarios_fusionados as (
        select g.miembro_id, g.es_legacy,
               min(g.hora_inicio) as hora_inicio,
               max(g.hora_fin) as hora_fin
          from horarios_grupos g
         group by g.miembro_id, g.es_legacy, g.grupo
    )
    select coalesce(jsonb_agg(jsonb_build_object(
               'hora', to_char(q.slot_ts, 'HH24:MI'),
               'profesional_id', q.miembro_id
           ) order by q.slot_ts), '[]'::jsonb)
      into v_slots
      from (
          select distinct on (g.slot_ts) g.slot_ts, b.miembro_id
            from (
                select p.miembro_id, p.user_id, p.rol, h.hora_inicio, h.hora_fin, h.es_legacy
                  from profesionales p
                  join horarios_fusionados h on h.miembro_id = p.miembro_id
            ) b
            cross join lateral generate_series(
                -- I151 · modo "casilla = inicio":
                -- En filas marcadas, cada casilla de 15 min es un inicio candidato,
                -- aunque el turno continúe después de la última casilla marcada.
                -- Se alinea al primer múltiplo de 15 dentro de la fila y se
                -- genera cada 15 min hasta hora_fin - 15 min.
                -- El fallback legacy 09-20 conserva la regla de rango anterior.
                (p_fecha + b.hora_inicio)::timestamp +
                    case when b.es_legacy then interval '0'
                         else make_interval(mins => (15 - (extract(minute from b.hora_inicio)::int % 15)) % 15)
                    end,
                (p_fecha + b.hora_fin)::timestamp -
                    case when b.es_legacy then make_interval(mins => v_duracion)
                         else interval '15 minutes'
                    end,
                interval '15 minutes'
            ) as g(slot_ts)
           where g.slot_ts > v_ahora
             -- I151 · el turno puede superar la última casilla marcada, pero
             -- no puede cruzar la medianoche.
             and g.slot_ts + make_interval(mins => v_duracion) < (p_fecha + 1)::timestamp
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
                    -- I153 · una seña vencida deja de bloquear el horario aunque
                    -- el barrido todavia no haya marcado la solicitud como rechazada.
                    and not (
                        coalesce(sr.requiere_sena, false)
                        and coalesce(sr.sena_estado, 'no_requiere') = 'pendiente'
                        and sr.sena_vence_en is not null
                        and sr.sena_vence_en <= now()
                    )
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

    -- I151 · no cruzar la medianoche (el turno puede superar la última
    -- casilla marcada, pero debe terminar el mismo día).
    if (s.fecha::timestamp + s.hora + make_interval(mins => v_duracion))::date <> s.fecha then
        raise exception 'duracion_invalida';
    end if;

    -- I151 · la hora debe ser una casilla de inicio válida: alineada a 15 min
    -- y dentro de una fila activa marcada. No se exige que toda la duración
    -- entre en la fila; los bloqueos y solapes se siguen validando abajo.
    select exists (
        select 1
          from public.profesional_horarios h
         where h.miembro_id = v_miembro
           and h.salon_id = s.salon_id
           and h.activo
           and h.dia_semana = extract(dow from s.fecha)::int
           and extract(second from s.hora) = 0
           and mod(extract(minute from s.hora)::int, 15) = 0
           and s.hora >= h.hora_inicio
           and s.hora <= h.hora_fin - interval '15 minutes'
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


create or replace function public.gadu_marcar_sena(
    p_solicitud_id bigint,
    p_estado text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_solicitud record;
    v_es_owner boolean;
begin
    select * into v_solicitud
      from public.solicitudes_reserva
     where id = p_solicitud_id
     for update;

    if not found then
        raise exception 'solicitud_no_existe';
    end if;
    -- I153 · no revivir una solicitud ya rechazada/aprobada (carrera con el barrido).
    if v_solicitud.estado <> 'pendiente' then
        raise exception 'solicitud_no_pendiente';
    end if;
    if p_estado not in ('pendiente', 'recibida', 'exenta', 'no_requiere') then
        raise exception 'estado_invalido';
    end if;

    v_es_owner := public.es_owner(v_solicitud.salon_id);

    if not v_es_owner then
        -- El staff solo puede confirmar que recibió la seña.
        -- Eximir, volver a pendiente o quitarla es exclusivo de la dueña.
        if p_estado <> 'recibida' then
            raise exception 'sin_permisos';
        end if;

        if not exists (
            select 1 from public.miembros_salon m
             where m.salon_id = v_solicitud.salon_id
               and m.id = v_solicitud.profesional_id
               and m.user_id = auth.uid()
               and m.activo
        ) then
            raise exception 'sin_permisos';
        end if;
    end if;

    update public.solicitudes_reserva
       set sena_estado = p_estado,
           actualizado_en = now()
     where id = p_solicitud_id;
end $$;

revoke all on function public.gadu_marcar_sena(bigint, text) from public;
grant execute on function public.gadu_marcar_sena(bigint, text) to authenticated;

-- ----------------------------------------------------------------------------
-- 1 · gadu_liberar_impago_core: transicion reutilizable sin chequeo de auth
--     La usan el wrapper manual (i150) y el barrido automatico (i153).
--     No inserta en profesional_bloqueos ni crea estados nuevos.
-- ----------------------------------------------------------------------------
create or replace function public.gadu_liberar_impago_core(
    p_turno_id bigint default null,
    p_solicitud_id bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_t record;
    v_s record;
begin
    if (p_turno_id is null) = (p_solicitud_id is null) then
        raise exception 'objetivo_invalido';
    end if;

    if p_turno_id is not null then
        select t.*
          into v_t
          from public.turnos t
         where t.id = p_turno_id
         for update;
        if not found then
            raise exception 'turno_no_existe';
        end if;
        if lower(coalesce(v_t.status, '')) not in
           ('pending', 'pendiente', 'confirmed', 'confirmado') then
            raise exception 'turno_cerrado';
        end if;

        update public.turnos
           set status = 'cancelled',
               liberado_en = now(),
               motivo_liberacion = 'falta_pago'
         where id = p_turno_id;

        return jsonb_build_object('ok', true, 'tipo', 'turno', 'id', p_turno_id);
    end if;

    select s.*
      into v_s
      from public.solicitudes_reserva s
     where s.id = p_solicitud_id
     for update;
    if not found then
        raise exception 'solicitud_no_existe';
    end if;
    if v_s.estado <> 'pendiente' then
        raise exception 'solicitud_no_pendiente';
    end if;
    if not (
        coalesce(v_s.requiere_sena, false)
        and coalesce(v_s.sena_estado, 'no_requiere') = 'pendiente'
    ) then
        raise exception 'sena_no_pendiente';
    end if;

    update public.solicitudes_reserva
       set estado = 'rechazada',
           liberado_en = now(),
           motivo_liberacion = 'falta_pago',
           actualizado_en = now()
     where id = p_solicitud_id;

    return jsonb_build_object('ok', true, 'tipo', 'solicitud', 'id', p_solicitud_id);
end $$;

comment on function public.gadu_liberar_impago_core(bigint, bigint) is
    'GADU Turnos I153: transicion de liberacion por falta de pago (turno cancelled / solicitud rechazada + motivo) sin auth ni bloqueos; uso interno.';

revoke all on function public.gadu_liberar_impago_core(bigint, bigint) from public, anon, authenticated;
grant execute on function public.gadu_liberar_impago_core(bigint, bigint) to service_role;

-- ----------------------------------------------------------------------------
-- 2 · gadu_liberar_por_falta_de_pago: mismo contrato manual de i150
--     Conserva auth.uid(), permisos de owner/staff y grants a authenticated.
-- ----------------------------------------------------------------------------
create or replace function public.gadu_liberar_por_falta_de_pago(
    p_turno_id     bigint default null,
    p_solicitud_id bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid      uuid := auth.uid();
    v_salon    uuid;
    v_es_owner boolean := false;
    v_t        record;
    v_s        record;
begin
    if v_uid is null then
        raise exception 'sin_sesion';
    end if;
    if (p_turno_id is null) = (p_solicitud_id is null) then
        raise exception 'objetivo_invalido';
    end if;

    if p_turno_id is not null then
        select t.*
          into v_t
          from public.turnos t
         where t.id = p_turno_id
         for update;
        if not found then
            raise exception 'turno_no_existe';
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

        return public.gadu_liberar_impago_core(p_turno_id, null);
    end if;

    select s.*
      into v_s
      from public.solicitudes_reserva s
     where s.id = p_solicitud_id
     for update;
    if not found then
        raise exception 'solicitud_no_existe';
    end if;

    v_salon := v_s.salon_id;
    v_es_owner := public.es_owner(v_salon);
    if not v_es_owner and not (
        (
            v_s.staff_user_id is not distinct from v_uid
            and exists (
                select 1 from public.miembros_salon m
                 where m.salon_id = v_salon
                   and m.user_id = v_uid
                   and m.activo is true
            )
        )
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

    return public.gadu_liberar_impago_core(null, p_solicitud_id);
end $$;

comment on function public.gadu_liberar_por_falta_de_pago(bigint, bigint) is
    'GADU Turnos I153: wrapper manual de i150; valida auth/permisos y delega la transicion en gadu_liberar_impago_core. Mismo contrato y resultado.';

revoke all on function public.gadu_liberar_por_falta_de_pago(bigint, bigint) from public, anon;
grant execute on function public.gadu_liberar_por_falta_de_pago(bigint, bigint) to authenticated;

-- ----------------------------------------------------------------------------
-- 3 · gadu_expirar_senas_vencidas: barrido para pg_cron/service_role
--     Solo solicitudes pendientes con seña pendiente y vencida. Reutiliza
--     gadu_liberar_impago_core; no inserta profesional_bloqueos.
-- ----------------------------------------------------------------------------
create or replace function public.gadu_expirar_senas_vencidas(
    p_limite integer default 200
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_reg       record;
    v_ids       bigint[] := '{}';
    v_liberadas integer := 0;
    v_fallidas  integer := 0;
    v_limite    integer := greatest(1, least(coalesce(p_limite, 200), 1000));
begin
    for v_reg in
        select sr.id
          from public.solicitudes_reserva sr
         where sr.estado = 'pendiente'
           and coalesce(sr.requiere_sena, false)
           and coalesce(sr.sena_estado, 'no_requiere') = 'pendiente'
           and sr.sena_vence_en is not null
           and sr.sena_vence_en <= now()
         order by sr.sena_vence_en asc, sr.id asc
         for update skip locked
         limit v_limite
    loop
        begin
            perform public.gadu_liberar_impago_core(null, v_reg.id);
            v_liberadas := v_liberadas + 1;
            v_ids := array_append(v_ids, v_reg.id);
        exception when others then
            v_fallidas := v_fallidas + 1;
        end;
    end loop;

    return jsonb_build_object(
        'ok', true,
        'liberadas', v_liberadas,
        'fallidas', v_fallidas,
        'ids', to_jsonb(v_ids)
    );
end $$;

comment on function public.gadu_expirar_senas_vencidas(integer) is
    'GADU Turnos I153: libera solicitudes pendientes con sena pendiente vencida (sena_vence_en <= now()) usando gadu_liberar_impago_core; solo service_role/postgres.';

revoke all on function public.gadu_expirar_senas_vencidas(integer) from public, anon, authenticated;
grant execute on function public.gadu_expirar_senas_vencidas(integer) to service_role;

-- ----------------------------------------------------------------------------
-- 4 · gadu_expirar_senas_vencidas_salon: red de seguridad acotada para la UI
--     Solo un miembro del salón puede invocarla; mismo núcleo y mismos estados.
-- ----------------------------------------------------------------------------
create or replace function public.gadu_expirar_senas_vencidas_salon(
    p_salon_id uuid,
    p_limite integer default 50
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_reg       record;
    v_ids       bigint[] := '{}';
    v_liberadas integer := 0;
    v_fallidas  integer := 0;
    v_limite    integer := greatest(1, least(coalesce(p_limite, 50), 200));
begin
    if p_salon_id is null then
        raise exception 'salon_invalido';
    end if;
    if not public.es_miembro(p_salon_id) then
        raise exception 'sin_permisos';
    end if;

    for v_reg in
        select sr.id
          from public.solicitudes_reserva sr
         where sr.salon_id = p_salon_id
           and sr.estado = 'pendiente'
           and coalesce(sr.requiere_sena, false)
           and coalesce(sr.sena_estado, 'no_requiere') = 'pendiente'
           and sr.sena_vence_en is not null
           and sr.sena_vence_en <= now()
         order by sr.sena_vence_en asc, sr.id asc
         for update skip locked
         limit v_limite
    loop
        begin
            perform public.gadu_liberar_impago_core(null, v_reg.id);
            v_liberadas := v_liberadas + 1;
            v_ids := array_append(v_ids, v_reg.id);
        exception when others then
            v_fallidas := v_fallidas + 1;
        end;
    end loop;

    return jsonb_build_object(
        'ok', true,
        'liberadas', v_liberadas,
        'fallidas', v_fallidas,
        'ids', to_jsonb(v_ids)
    );
end $$;

comment on function public.gadu_expirar_senas_vencidas_salon(uuid, integer) is
    'GADU Turnos I153: red de seguridad para la UI; un miembro del salon dispara el mismo barrido acotado a su salon (max 200, default 50).';

revoke all on function public.gadu_expirar_senas_vencidas_salon(uuid, integer) from public, anon;
grant execute on function public.gadu_expirar_senas_vencidas_salon(uuid, integer) to authenticated;

-- ----------------------------------------------------------------------------
-- GRANTS de las funciones redefinidas
-- ----------------------------------------------------------------------------
revoke all on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) from public;
grant execute on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) to anon, authenticated;

revoke all on function public.solicitud_aprobar(bigint) from public;
grant execute on function public.solicitud_aprobar(bigint) to authenticated;

revoke all on function public.gadu_marcar_sena(bigint, text) from public;
grant execute on function public.gadu_marcar_sena(bigint, text) to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- PROGRAMACIÓN (NO se ejecuta en esta migración; aplicar a mano en SQL Editor
-- si pg_cron está habilitado en el proyecto).
-- ============================================================================
-- Verificar la extensión:
--   select extname from pg_extension where extname = 'pg_cron';
-- Si está habilitada, programar cada 10 minutos:
--   select cron.schedule(
--       'gadu-expirar-senas',
--       '*/10 * * * *',
--       $$select public.gadu_expirar_senas_vencidas();$$
--   );
-- Desprogramar:
--   select cron.unschedule('gadu-expirar-senas');
--
-- El barrido es idempotente: solo toma estado='pendiente', sena_estado='pendiente'
-- y sena_vence_en <= now(). No hay backfill de solicitudes viejas: i152 dejó
-- sena_vence_en NULL para ellas.

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Funciones y grants:
-- select proname, pg_get_function_identity_arguments(oid) from pg_proc
--  where pronamespace='public'::regnamespace
--    and proname in ('gadu_liberar_impago_core','gadu_liberar_por_falta_de_pago',
--                    'gadu_expirar_senas_vencidas','gadu_marcar_sena','solicitud_aprobar');
-- 2) Prueba en transacción (rollback):
-- begin;
--   select public.gadu_expirar_senas_vencidas(200);
--   -- revisar que la solicitud quede estado='rechazada', motivo_liberacion='falta_pago'
--   -- y que no exista ningún bloqueo nuevo en profesional_bloqueos.
-- rollback;
-- 3) No debe existir ningún INSERT en profesional_bloqueos dentro de i153.
