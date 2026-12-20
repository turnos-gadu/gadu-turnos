-- ============================================================================
-- I158: Lock profesional normalizado para evitar doble reserva en turnos legacy
-- ============================================================================
-- Helper: devuelve clave unificada para todas las rutas (legacy y con profesional).
-- Clave: salon:<profesional_uuid_o_owner>:fecha
-- ============================================================================

create or replace function public._gadu_lock_profesional_key(
    p_salon_id uuid,
    p_staff_user_id uuid,
    p_fecha date
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
    v_owner_user uuid;
    v_key        text;
begin
    if p_staff_user_id is null then
        select m.user_id
          into v_owner_user
          from public.miembros_salon m
         where m.salon_id = p_salon_id
           and m.rol = 'owner'
           and m.activo
           and m.user_id is not null
         order by m.creado_en asc
         limit 1;

        if v_owner_user is null then
            raise exception 'profesional_no_disponible';
        end if;

        return p_salon_id::text || ':' || v_owner_user::text || ':' || p_fecha::text;
    end if;

    return p_salon_id::text || ':' || p_staff_user_id::text || ':' || p_fecha::text;
end $$;

-- Sin grants a public / anon / authenticated: solo invocable desde funciones
-- que ya corren con service_role / authenticated.

-- ============================================================================
-- i158 redefine las 4 funciones (conservando firmas y grants vigentes):
-- ============================================================================

-- i151: gadu_validar_turno_guard — trigger, retorna trigger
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

    -- Resolver staff_user_id NULL antes del lock (todas las rutas).
    if new.staff_user_id is null then
        select m.user_id
          into v_owner_user
          from public.miembros_salon m
         where m.salon_id = new.salon_id
           and m.rol = 'owner'
           and m.activo
           and m.user_id is not null
         order by m.creado_en asc
         limit 1;
        if v_owner_user is null then
            raise exception 'profesional_no_disponible';
        end if;
    end if;

    -- Tomar lock profesional normalizado (misma clave que todas las otras rutas).
    perform pg_advisory_xact_lock(
        hashtextextended(
            (public._gadu_lock_profesional_key(new.salon_id,
                                              new.staff_user_id,
                                              new.appointment_date)::text)::bytea,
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

    -- DuraciÃ³n real del servicio; fallback 60 si no hay servicio o es 0.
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
           and (t.appointment_date::timestamp + t.appointment_time) < v_fin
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
-- i125: reprogramar_mi_turno — jsonb, params (p_turno_id bigint, p_fecha date, p_hora time)
-- ============================================================================

create or replace function public.reprogramar_mi_turno(
    p_turno_id bigint,
    p_fecha    date,
    p_hora     time
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_t        record;
    v_miembro  uuid;
    v_disp     jsonb;
begin
    if auth.uid() is null then
        raise exception 'sin_sesion';
    end if;
    if p_fecha is null or p_hora is null then
        raise exception 'fecha_invalida';
    end if;

    select t.id, t.status, t.salon_id, t.servicio_id, t.staff_user_id,
           t.appointment_date, t.appointment_time
      into v_t
      from public.turnos t
     where t.id = p_turno_id
       and (
             t.user_id = auth.uid()
             or exists (
                 select 1
                   from public.clientes c
                  where c.id = t.cliente_id
                    and (c.user_id = auth.uid() or c.auth_user_id = auth.uid())
             )
           )
     for update;

    if not found then
        raise exception 'turno_no_encontrado';
    end if;
    if lower(coalesce(v_t.status, '')) in ('cancelled', 'cancelado', 'completed', 'realizado') then
        raise exception 'turno_no_reprogramable';
    end if;
    if (v_t.appointment_date + v_t.appointment_time) <= (now() at time zone 'America/Argentina/Buenos_Aires') + interval '24 hours' then
        raise exception 'reprogramacion_tarde';
    end if;
    if (p_fecha + p_hora) <= (now() at time zone 'America/Argentina/Buenos_Aires') then
        raise exception 'fecha_invalida';
    end if;
    if v_t.servicio_id is null then
        raise exception 'servicio_invalido';
    end if;

    select m.id
      into v_miembro
      from public.miembros_salon m
     where m.salon_id = v_t.salon_id
       and m.activo
       and (
             (v_t.staff_user_id is not null and m.user_id = v_t.staff_user_id)
             or (v_t.staff_user_id is null and m.rol = 'owner')
           )
     order by case when m.user_id = v_t.staff_user_id then 0 else 1 end
     limit 1;

    if v_miembro is null then
        raise exception 'profesional_no_disponible';
    end if;

    -- Tomar lock profesional normalizado (misma clave que todas las otras rutas).
    perform pg_advisory_xact_lock(
        hashtextextended(
            (public._gadu_lock_profesional_key(v_t.salon_id,
                                               v_t.staff_user_id,
                                               p_fecha)::text)::bytea,
            0
        )
    );

    v_disp := public.gadu_reserva_disponibilidad(
        v_t.salon_id,
        v_miembro,
        v_t.servicio_id,
        p_fecha
    );

    if not exists (
        select 1
          from jsonb_array_elements(coalesce(v_disp -> 'slots', '[]'::jsonb)) s
         where s ->> 'hora' = to_char(p_hora, 'HH24:MI')
           and s ->> 'profesional_id' = v_miembro::text
    ) then
        raise exception 'horario_no_disponible';
    end if;

    update public.turnos
       set appointment_date = p_fecha,
           appointment_time = p_hora
     where id = v_t.id;

    return jsonb_build_object('ok', true, 'turno_id', v_t.id);
end $$;

revoke all on function public.reprogramar_mi_turno(bigint, date, time) from public, anon;
grant execute on function public.reprogramar_mi_turno(bigint, date, time) to authenticated;

-- ============================================================================
-- i152: gadu_reserva_solicitud_v2 — jsonb, params (uuid, uuid, text, text, date, time, bigint)
-- ============================================================================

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
    v_sena_vence_en timestamptz := null;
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

    -- Tomar lock profesional normalizado (misma clave que todas las otras rutas).
    perform pg_advisory_xact_lock(
        hashtextextended(
            (public._gadu_lock_profesional_key(p_salon_id,
                                               v_prof.user_id,
                                               p_fecha)::text)::bytea,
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

    -- I152: Seña efectiva: porcentaje redondeado al peso con tope en el
    -- precio del servicio, o monto fijo de fallback.
    v_sena_monto := public.gadu_sena_efectiva(p_salon_id, v_servicio.precio_base);
    v_requiere_sena := coalesce(v_salon.sena_online_activa, false) and v_sena_monto > 0;
    if not v_requiere_sena then
        v_sena_monto := 0;
    end if;
    v_sena_estado := case when v_requiere_sena then 'pendiente' else 'no_requiere' end;
    v_sena_vence_en := case
        when v_requiere_sena and coalesce(v_salon.sena_online_horas, 0) > 0
        then now() + make_interval(hours => v_salon.sena_online_horas)
        else null
    end;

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

    if v_cantidad >= 3 then
        raise exception 'demasiadas_solicitudes';
    end if;

    insert into public.solicitudes_reserva
        (salon_id, profesional_id, staff_user_id,
         cliente_nombre, cliente_telefono, fecha, hora,
         servicio_id, servicio_nombre, servicio_precio, servicio_duracion,
         requiere_sena, sena_monto, sena_estado, sena_vence_en, estado)
    values
        (p_salon_id, v_prof.id, v_prof.user_id,
         v_nombre, v_tel, p_fecha, p_hora,
         v_servicio.id, v_servicio.nombre, v_servicio.precio_base, v_servicio.duracion_minutos,
         v_requiere_sena, v_sena_monto, v_sena_estado, v_sena_vence_en, 'pendiente')
    returning id into v_id;

    return jsonb_build_object(
        'id', v_id,
        'estado', 'pendiente',
        'profesional_id', v_prof.id,
        'requiere_sena', v_requiere_sena,
        'sena_monto', v_sena_monto,
        'sena_estado', v_sena_estado,
        'sena_vence_en', v_sena_vence_en
    );
end $$;

comment on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) is
    'GADU Turnos I152: calcula sena_monto con gadu_sena_efectiva (porcentaje o monto fijo), guarda sena_vence_en y conserva el resto del contrato de I141.';

revoke all on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) from public, anon;
grant execute on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) to anon, authenticated;

-- ============================================================================
-- i153: solicitud_aprobar — bigint, params (p_id bigint)
-- ============================================================================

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
    v_turno_conflict bigint;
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

    -- Tomar lock profesional normalizado (misma clave que todas las otras rutas).
    perform pg_advisory_xact_lock(
        hashtextextended(
            (public._gadu_lock_profesional_key(s.salon_id,
                                               v_staff,
                                               s.fecha)::text)::bytea,
            0
        )
    );

    -- Revalidar despuÃ©s del lock: la solicitud pudo cambiar.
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

    -- I151: no cruzar la medianoche (el turno puede superar la
    -- Ãºltima casilla marcada, pero debe terminar el mismo dÃ­a).
    if (s.fecha::timestamp + s.hora + make_interval(mins => v_duracion))::date <> s.fecha then
        raise exception 'duracion_invalida';
    end if;

    -- I151: la hora debe ser una casilla de inicio vÃ¡lida: alineada a 15 min
    -- y dentro de una fila activa marcada. No se exige que toda la duraciÃ³n
    -- entre en la fila; los bloqueos y solapes se satisfacen ademÃ¡s abajo.
    if exists (
        select 1
          from public.horarios_filas hf
         where hf.salon_id = s.salon_id
           and hf.dia_semana = extract(dow from s.fecha)::int
           and hf.hora_inicio <= extract(minute from s.hora)::int
           and mod(extract(minute from s.hora)::int, 15) = 0
           and s.hora >= hf.hora_inicio
           and s.hora < hf.hora_fin
    ) then
        -- VÃ¡lida; continuar.
    else
        -- Legado sin filas activas: 09â€“20 conservado si horarios_legacy.
        if exists (
            select 1
              from public.miembros_salon m
             where m.id = v_miembro
               and m.horarios_legacy
        )
        and not exists (
            select 1
              from public.profesional_horarios h
             where h.miembro_id = v_miembro
               and h.salon_id = s.salon_id
        )
        and s.hora >= time '09:00'
        and (s.hora::time + make_interval(mins => v_duracion))::time <= time '20:00' then
            -- legado ok.
        else
            raise exception 'turno_fuera_horario';
        end if;
    end if;

    -- Insertar nuevo turno confirmado.
    insert into public.turnos
        (salon_id, user_id, cliente_id, servicio_id, staff_user_id,
         appointment_date, appointment_time, price, precio_lista, precio_tipo,
         descuento_puntos, sena, notes, status, staff_user_id)
    values
        (s.salon_id, v_cliente_user, v_cliente, s.servicio_id, v_cliente,
         s.fecha, s.hora,
         coalesce(s.servicio_precio, 0), coalesce(s.servicio_precio, 0), 'lista',
         0, v_sena,
         'Solicitud online Â· ' || s.cliente_telefono, 'confirmed', v_staff)
    returning id into v_turno;

    update public.solicitudes_reserva
       set estado = 'aprobada',
           turno_id = v_turno,
           staff_user_id = v_staff,
           actualizado_en = now()
     where id = p_id;

    return v_turno;
end $$;

notify pgrst, 'reload schema';

commit;