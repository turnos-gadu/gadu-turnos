-- ============================================================================
-- GADU TURNOS · I151 · Modo global "casilla = inicio de turno"
--
-- DECISIÓN APROBADA
--   · Cada casilla de 15 min marcada en `profesional_horarios` es un POSIBLE
--     INICIO de turno. No hace falta marcar 8 casillas seguidas para 120 min.
--   · El turno puede terminar después de la última casilla marcada.
--   · No puede cruzar la medianoche.
--   · Se mantienen las exclusiones por bloqueos, turnos y solicitudes
--     pendientes con la duración completa del servicio.
--   · Un profesional sigue sin poder tener dos turnos superpuestos: inicios
--     cercanos son alternativas, no cupos simultáneos.
--   · El fallback legacy 09-20 conserva la regla de rango anterior.
--   · `gadu_reserva_disponibilidad_rango` NO se toca (hereda esta función).
--
-- CAMBIOS EN ESTA MIGRACIÓN
--   1) gadu_reserva_disponibilidad: candidatos en cada casilla de 15 min de
--      las filas activas; sin exigir `hora_fin - duracion`; tope medianoche.
--      Legacy 09-20 sigue con generate_series hasta fin - duracion.
--   2) solicitud_aprobar: la hora debe ser una casilla de inicio válida
--      (alineada a 15 min, dentro de fila activa); mantiene locks, ownership,
--      sena, bloqueos, solapes y demás validaciones.
--   3) gadu_validar_turno_guard: misma regla de inicio para turnos
--      manuales/editados; mantiene solapes, bloqueos, duración y permisos.
--
-- Idempotente: CREATE OR REPLACE + grants. No modifica archivos viejos.
-- No se ejecuta automáticamente: aplicar a mano cuando se apruebe el despliegue.
-- ============================================================================

begin;

-- Pre-checks: la migración parte de i137/i144/i149 vigentes.
do $$
begin
    if to_regprocedure('public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date)') is null then
        raise exception 'Falta la función gadu_reserva_disponibilidad';
    end if;
    if to_regprocedure('public.solicitud_aprobar(bigint)') is null then
        raise exception 'Falta la función solicitud_aprobar';
    end if;
    if to_regprocedure('public.gadu_validar_turno_guard()') is null then
        raise exception 'Falta la función gadu_validar_turno_guard';
    end if;
end $$;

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


create or replace function public.gadu_validar_turno_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_status       text := lower(coalesce(new.status, ''));
    v_duracion     integer;
    v_inicio       timestamp;
    v_fin          timestamp;
    v_owner_user   uuid;
    v_staff_user   uuid;
    v_miembro      uuid;
    v_horario_ok   boolean := false;
begin
    -- Un turno cancelado no ocupa la agenda. Un update que solo cambia
    -- precio/notas/estado (sin tocar agenda/servicio/profesional) no revalida.
    if v_status in ('cancelled', 'cancelado') then
        return new;
    end if;

    if tg_op = 'UPDATE'
       and old.appointment_date is not distinct from new.appointment_date
       and old.appointment_time is not distinct from new.appointment_time
       and old.staff_user_id is not distinct from new.staff_user_id
       and old.servicio_id is not distinct from new.servicio_id
       and lower(coalesce(old.status, '')) in ('pending', 'pendiente', 'confirmed', 'confirmado') then
        return new;
    end if;

    -- Lock por salón/profesional/fecha. Misma clave que la aprobación y
    -- "No disponible"; el trigger se ejecuta dentro de la misma transacción.
    perform pg_advisory_xact_lock(
        hashtextextended(
            new.salon_id::text || ':' ||
            coalesce(new.staff_user_id::text, 'owner') || ':' ||
            new.appointment_date::text,
            0
        )
    );

    select m.user_id
      into v_owner_user
      from public.miembros_salon m
     where m.salon_id = new.salon_id
       and m.rol = 'owner'
       and m.activo
       and m.user_id is not null
     order by m.creado_en asc
     limit 1;

    if new.staff_user_id is null then
        v_staff_user := v_owner_user;
    else
        v_staff_user := new.staff_user_id;
    end if;

    if v_staff_user is null then
        raise exception 'profesional_no_disponible';
    end if;

    select m.id
      into v_miembro
      from public.miembros_salon m
     where m.salon_id = new.salon_id
       and m.user_id = v_staff_user
       and m.activo
     limit 1;

    if v_miembro is null then
        raise exception 'profesional_no_disponible';
    end if;

    -- Duración real del servicio; fallback 60 si no hay servicio o es 0.
    select coalesce(nullif(s.duracion_minutos, 0), 60)
      into v_duracion
      from public.servicios s
     where s.id = new.servicio_id
       and s.salon_id = new.salon_id;

    if v_duracion is null then
        v_duracion := 60;
    end if;
    if v_duracion < 1 then
        raise exception 'duracion_invalida';
    end if;

    v_inicio := new.appointment_date::timestamp + new.appointment_time;
    v_fin := v_inicio + make_interval(mins => v_duracion);

    if v_fin::date <> new.appointment_date then
        raise exception 'duracion_invalida';
    end if;

    -- Solapamiento con turnos activos del mismo profesional. Se excluye el
    -- propio NEW.id y se normaliza staff_user_id NULL como owner.
    if exists (
        select 1
          from public.turnos t
          left join public.servicios s
            on s.id = t.servicio_id
           and s.salon_id = t.salon_id
         where t.salon_id = new.salon_id
           and t.id is distinct from new.id
           and t.appointment_date = new.appointment_date
           and lower(coalesce(t.status, '')) not in ('cancelled', 'cancelado')
           and coalesce(t.staff_user_id, v_owner_user) = coalesce(v_staff_user, v_owner_user)
           and v_inicio < (
                 t.appointment_date::timestamp + t.appointment_time +
                 make_interval(mins => greatest(coalesce(nullif(s.duracion_minutos, 0), 60), 1))
               )
           and (
                 t.appointment_date::timestamp + t.appointment_time
               ) < v_fin
    ) then
        raise exception 'turno_solapado';
    end if;

    -- Bloqueos activos del miembro.
    if exists (
        select 1
          from public.profesional_bloqueos bl
         where bl.salon_id = new.salon_id
           and bl.miembro_id = v_miembro
           and bl.fecha = new.appointment_date
           and bl.activo
           and v_inicio::time < bl.hora_fin
           and bl.hora_inicio < v_fin::time
    ) then
        raise exception 'turno_bloqueado';
    end if;

    -- Cobertura de horario publicado. Un legado sin filas conserva 09–20
    -- únicamente cuando horarios_legacy=true, igual que i123.
    -- I151 · la hora debe ser una casilla de inicio válida: alineada a 15 min
    -- y dentro de una fila activa marcada. El turno puede superar la última
    -- casilla marcada; el cruce de medianoche ya se validó arriba.
    select exists (
        select 1
          from public.profesional_horarios h
         where h.miembro_id = v_miembro
           and h.salon_id = new.salon_id
           and h.activo
           and h.dia_semana = extract(dow from new.appointment_date)::int
           and extract(second from new.appointment_time) = 0
           and mod(extract(minute from new.appointment_time)::int, 15) = 0
           and new.appointment_time >= h.hora_inicio
           and new.appointment_time <= h.hora_fin - interval '15 minutes'
    ) into v_horario_ok;

    if not v_horario_ok
       and exists (
           select 1
             from public.miembros_salon m
            where m.id = v_miembro
              and m.horarios_legacy
       )
       and not exists (
           select 1
             from public.profesional_horarios h2
            where h2.miembro_id = v_miembro
              and h2.salon_id = new.salon_id
       )
       and new.appointment_time >= time '09:00'
       and v_fin::time <= time '20:00' then
        v_horario_ok := true;
    end if;

    if not v_horario_ok then
        raise exception 'turno_fuera_horario';
    end if;

    return new;
end $$;


-- ============================================================================
-- GRANTS (idempotentes; se conservan los permisos vigentes)
-- ============================================================================
revoke all on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) from public;
grant execute on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) to anon, authenticated;

revoke all on function public.solicitud_aprobar(bigint) from public;
grant execute on function public.solicitud_aprobar(bigint) to authenticated;

revoke all on function public.gadu_validar_turno_guard() from public, anon, authenticated;
grant execute on function public.gadu_validar_turno_guard() to service_role;

-- Mantener el trigger apuntando a la función redefinida (idempotente).
drop trigger if exists trg_turnos_guard on public.turnos;
create trigger trg_turnos_guard
before insert or update of appointment_date, appointment_time, staff_user_id, servicio_id, status
on public.turnos
for each row
execute function public.gadu_validar_turno_guard();

comment on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) is
    'GADU Turnos I151: modo casilla = inicio; slots en cada casilla de 15 min de filas activas, sin exigir continuidad de duracion; legacy 09-20 conserva regla de rango; tope medianoche.';
comment on function public.solicitud_aprobar(bigint) is
    'GADU Turnos I151: aprueba solicitudes; la hora debe ser casilla de inicio valida y no cruzar medianoche; conserva ownership, sena, locks, bloqueos y solapes.';
comment on function public.gadu_validar_turno_guard() is
    'GADU Turnos I137/I151: trigger de turnos manuales; hora = casilla de inicio valida, sin exigir duracion dentro de la fila; conserva solapes, bloqueos, duracion y permisos.';

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después de aplicar)
-- ============================================================================
-- 1) Funciones redefinidas y grants:
-- select p.proname, pg_get_function_identity_arguments(p.oid)
--   from pg_proc p join pg_namespace n on n.oid=p.pronamespace
--  where n.nspname='public' and p.proname in
--        ('gadu_reserva_disponibilidad','solicitud_aprobar','gadu_validar_turno_guard');
--
-- 2) Casillas aisladas: 09:00, 14:00 y 16:00 (cada una de 15 min) con un
--    servicio de 120 min deben devolver slots 09:00, 14:00 y 16:00 si no hay
--    bloqueos, turnos ni solicitudes que se solapen.
--    select public.gadu_reserva_disponibilidad('<salon>', '<profesional>', <servicio_120>, '<fecha>');
--
-- 3) Cuatro casillas contiguas 09:00-09:45 (un solo rango fusionado) deben
--    devolver cuatro inicios: 09:00, 09:15, 09:30 y 09:45. Al crear una
--    solicitud/turno a las 09:00, los otros tres desaparecen por solapamiento.
--
-- 4) Las casillas 09:00 y 11:00 para 120 min no se solapan: ambas quedan.
--    Las casillas 09:00 y 10:00 para 120 min si se solapan.
--
-- 5) Un bloqueo, turno o solicitud pendiente que cruce el intervalo completo
--    [inicio, inicio + duracion) debe excluir el inicio candidato.
--
-- 6) Un inicio a las 23:45 con 120 min no debe ofrecerse (cruza medianoche).
--    Un inicio a las 22:00 con 120 min no se ofrece: termina justo en el
--    cambio de día y la validación existente de turnos lo considera cruce.
--
-- 7) Legacy: un profesional sin filas con horarios_legacy=true conserva la
--    regla anterior (120 min: ultimo inicio 18:00 dentro de 09-20).
--
-- 8) Aprobación y trigger: aprobar una solicitud pendiente sobre una casilla
--    aislada (p. ej. 09:00) y crear/editar un turno manual ahi debe funcionar;
--    con hora no alineada o fuera de una fila activa debe fallar.
