-- ============================================================================
-- GADU TURNOS · I137 · T-03 · Guard de servidor para turnos manuales
--
-- Objetivo:
--   · impedir dobles turnos aunque la escritura no pase por la UI;
--   · respetar profesional, fecha, duración del servicio, bloqueos y horario;
--   · serializar con el mismo lock que `solicitud_aprobar` y
--     `gadu_marcar_no_disponible`;
--   · validar también los bloqueos manuales de `gadu_guardar_bloqueo`.
--
-- No modifica `gadu_marcar_no_disponible` (i134) ni agrega triggers sobre
-- `profesional_bloqueos`: i134 inserta el bloqueo antes de cancelar el turno.
--
-- Orden: aplicar después de i133–i136.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- PREFLIGHT DE LECTURA (ejecutar a mano ANTES de aplicar; no forma parte del
-- cuerpo transaccional). Busca datos ya inconsistentes para revisarlos.
-- ----------------------------------------------------------------------------
-- 1) Turnos activos solapados del mismo salón/profesional/fecha:
--
-- with turnos_intervalo as (
--   select t.id, t.salon_id, t.staff_user_id, t.appointment_date,
--          (t.appointment_date::timestamp + t.appointment_time) as inicio,
--          (t.appointment_date::timestamp + t.appointment_time)
--            + make_interval(mins => greatest(coalesce(nullif(s.duracion_minutos, 0), 60), 1)) as fin
--     from public.turnos t
--     left join public.servicios s
--       on s.id = t.servicio_id and s.salon_id = t.salon_id
--    where lower(coalesce(t.status, '')) not in ('cancelled', 'cancelado')
-- )
-- select a.id as turno_a, b.id as turno_b, a.salon_id, a.staff_user_id,
--        a.appointment_date, a.inicio, a.fin, b.inicio as inicio_b, b.fin as fin_b
--   from turnos_intervalo a
--   join turnos_intervalo b
--     on a.salon_id = b.salon_id
--    and a.appointment_date = b.appointment_date
--    and coalesce(a.staff_user_id::text, 'owner') = coalesce(b.staff_user_id::text, 'owner')
--    and a.id < b.id
--    and a.inicio < b.fin
--    and b.inicio < a.fin
--  order by a.salon_id, a.appointment_date, a.inicio;
--
-- 2) Turnos activos solapados con bloqueos activos:
--
-- select t.id, t.salon_id, t.staff_user_id, t.appointment_date, t.appointment_time,
--        b.id as bloqueo_id, b.miembro_id, b.hora_inicio, b.hora_fin
--   from public.turnos t
--   left join public.servicios s
--     on s.id = t.servicio_id and s.salon_id = t.salon_id
--   join public.profesional_bloqueos b
--     on b.salon_id = t.salon_id
--    and b.fecha = t.appointment_date
--    and b.activo
--   join public.miembros_salon m
--     on m.id = b.miembro_id
--    and m.salon_id = t.salon_id
--    and m.user_id = t.staff_user_id
--  where lower(coalesce(t.status, '')) not in ('cancelled', 'cancelado')
--    and (t.appointment_date::timestamp + t.appointment_time) < (b.fecha::timestamp + b.hora_fin)
--    and (b.fecha::timestamp + b.hora_inicio) <
--        (t.appointment_date::timestamp + t.appointment_time +
--         make_interval(mins => greatest(coalesce(nullif(s.duracion_minutos, 0), 60), 1)));
--
-- 3) Turnos activos fuera de horario:
--
-- select t.id, t.salon_id, t.staff_user_id, t.appointment_date, t.appointment_time
--   from public.turnos t
--   join public.miembros_salon m
--     on m.salon_id = t.salon_id and m.user_id = t.staff_user_id
--  where lower(coalesce(t.status, '')) not in ('cancelled', 'cancelado')
--    and not exists (
--      select 1 from public.profesional_horarios h
--       where h.miembro_id = m.id
--         and h.salon_id = t.salon_id
--         and h.activo
--         and h.dia_semana = extract(dow from t.appointment_date)::int
--         and t.appointment_time >= h.hora_inicio
--    );
-- ============================================================================

begin;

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
    select exists (
        select 1
          from public.profesional_horarios h
         where h.miembro_id = v_miembro
           and h.salon_id = new.salon_id
           and h.activo
           and h.dia_semana = extract(dow from new.appointment_date)::int
           and new.appointment_time >= h.hora_inicio
           and v_fin::time <= h.hora_fin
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

comment on function public.gadu_validar_turno_guard() is
    'GADU Turnos I137: trigger de servidor para turnos manuales (solapamiento, bloqueo, horario, duración y lock).';

revoke all on function public.gadu_validar_turno_guard() from public, anon, authenticated;
grant execute on function public.gadu_validar_turno_guard() to service_role;

drop trigger if exists trg_turnos_guard on public.turnos;
create trigger trg_turnos_guard
before insert or update of appointment_date, appointment_time, staff_user_id, servicio_id, status
on public.turnos
for each row
execute function public.gadu_validar_turno_guard();

-- ----------------------------------------------------------------------------
-- Bloqueo manual: rechazar bloques que pisen turnos activos.
-- No cambia el flujo de `gadu_marcar_no_disponible` (i134), que inserta el
-- bloqueo antes de cancelar el turno.
-- ----------------------------------------------------------------------------
create or replace function public.gadu_guardar_bloqueo(
    p_miembro_id uuid,
    p_fecha date,
    p_inicio time,
    p_fin time,
    p_motivo text,
    p_id bigint default null,
    p_activo boolean default true
)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare
    v_salon      uuid;
    v_id         bigint;
    v_uid        uuid := auth.uid();
    v_staff_user uuid;
    v_owner_user uuid;
    v_inicio     timestamp;
    v_fin        timestamp;
    v_activo     boolean := coalesce(p_activo, true);
begin
    select m.salon_id, m.user_id
      into v_salon, v_staff_user
      from public.miembros_salon m
     where m.id = p_miembro_id;

    if v_salon is null then
        raise exception 'miembro_invalido';
    end if;
    if not (public.es_owner(v_salon) or exists (
        select 1 from public.miembros_salon m
         where m.id = p_miembro_id
           and m.salon_id = v_salon
           and m.user_id = v_uid
           and coalesce(m.activo, true)
    )) then
        raise exception 'sin_permisos';
    end if;
    if p_fecha is null or p_inicio is null or p_fin is null or p_fin <= p_inicio then
        raise exception 'bloqueo_invalido';
    end if;

    select m.user_id
      into v_owner_user
      from public.miembros_salon m
     where m.salon_id = v_salon
       and m.rol = 'owner'
       and m.activo
       and m.user_id is not null
     order by m.creado_en asc
     limit 1;

    v_inicio := p_fecha::timestamp + p_inicio;
    v_fin := p_fecha::timestamp + p_fin;

    -- Un bloqueo activo no puede pisar turnos activos del mismo profesional.
    if v_activo then
        perform pg_advisory_xact_lock(
            hashtextextended(
                v_salon::text || ':' ||
                coalesce(v_staff_user::text, 'owner') || ':' ||
                p_fecha::text,
                0
            )
        );

        if exists (
            select 1
              from public.turnos t
              left join public.servicios s
                on s.id = t.servicio_id
               and s.salon_id = t.salon_id
             where t.salon_id = v_salon
               and t.appointment_date = p_fecha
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
    end if;

    if p_id is not null then
        update public.profesional_bloqueos
           set fecha = p_fecha,
               hora_inicio = p_inicio,
               hora_fin = p_fin,
               motivo = nullif(btrim(coalesce(p_motivo, '')), ''),
               activo = v_activo
         where id = p_id
           and salon_id = v_salon
           and miembro_id = p_miembro_id
        returning id into v_id;
    else
        insert into public.profesional_bloqueos
            (salon_id, miembro_id, fecha, hora_inicio, hora_fin, motivo, activo)
        values
            (v_salon, p_miembro_id, p_fecha, p_inicio, p_fin,
             nullif(btrim(coalesce(p_motivo, '')), ''), v_activo)
        returning id into v_id;
    end if;

    return v_id;
end $$;

revoke all on function public.gadu_guardar_bloqueo(uuid, date, time, time, text, bigint, boolean) from public, anon;
grant execute on function public.gadu_guardar_bloqueo(uuid, date, time, time, text, bigint, boolean) to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura)
-- ============================================================================
-- 1) Trigger y función:
-- select tgname, pg_get_triggerdef(oid)
--   from pg_trigger
--  where tgrelid = 'public.turnos'::regclass
--    and tgname = 'trg_turnos_guard';
-- select proname, prosecdef, position('search_path' in prosrc) > 0 as tiene_search_path,
--        position('pg_advisory_xact_lock' in prosrc) > 0 as usa_lock
--   from pg_proc where proname = 'gadu_validar_turno_guard';
--
-- 2) No debe existir trigger sobre profesional_bloqueos:
-- select tgname from pg_trigger
--  where tgrelid = 'public.profesional_bloqueos'::regclass
--    and not tgisinternal;
--
-- 3) Guardar bloqueo manual sobre un turno activo debe fallar turno_solapado.
-- 4) "No disponible" (i134) debe seguir cancelando y creando el bloqueo.
-- ============================================================================
