-- ============================================================================
-- GADU TURNOS · I123 · P0: disponibilidad sin slots fantasma
--
-- Problema:
--   i117/i118 mantenían el fallback 09:00–20:00 para cualquier profesional
--   sin filas en profesional_horarios. Un profesional nuevo, guardado sin
--   tramos, aparecía con 19 slots libres todos los días.
--
-- Cambio:
--   · agrega miembros_salon.horarios_legacy (boolean, default false);
--   · el fallback 09–20 solo aplica si ESE profesional tiene el flag en true
--     y no tiene ninguna fila de horarios;
--   · un profesional sin horarios y sin flag = cerrado (sin slots).
--
-- No destructivo: ADD COLUMN IF NOT EXISTS + CREATE OR REPLACE de la misma
-- función, misma firma y grants. Sin DELETE/TRUNCATE/DROP.
--
-- Orden: aplicar después de i118 (o i117 si i118 no está), antes de i124.
-- ============================================================================

begin;

alter table public.miembros_salon
    add column if not exists horarios_legacy boolean not null default false;

comment on column public.miembros_salon.horarios_legacy is
    'GADU Turnos I123: solo true para profesionales legados que deban conservar el fallback 09:00-20:00 cuando no tengan horarios cargados.';

-- PREFLIGHT DE LEGADO (revisar ANTES de aplicar en producción):
-- 1) Profesionales sin ninguna fila de horarios:
-- select m.salon_id, m.id, m.nombre, m.rol, m.horarios_legacy
--   from public.miembros_salon m
--  where m.activo
--    and m.user_id is not null
--    and not exists (
--        select 1 from public.profesional_horarios h
--         where h.miembro_id = m.id and h.salon_id = m.salon_id
--    )
--  order by m.salon_id, m.nombre;
--
-- 2) Si alguno debe conservar 09:00-20:00, marcarlo explícitamente:
-- update public.miembros_salon
--    set horarios_legacy = true
--  where id in ('<miembro-legado-1>', '<miembro-legado-2>');
--  (No marcar en bloque: un profesional nuevo sin horarios debe quedar cerrado.)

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

    if p_fecha < v_hoy then
        return jsonb_build_object(
            'slots', '[]'::jsonb,
            'configurado', false,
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

    -- I117 · ¿alguien cargó horarios? (cualquier fila, activa o no)
    select exists (
        select 1
          from public.profesional_horarios h
          join public.miembros_salon m on m.id = h.miembro_id
         where h.salon_id = p_salon_id
           and m.salon_id = p_salon_id
           and m.activo
           and (p_profesional_id is null or h.miembro_id = p_profesional_id)
    ) into v_configurado;

    with profesionales as (
        select m.id as miembro_id, m.user_id, m.rol, m.horarios_legacy
          from public.miembros_salon m
          join public.salones s on s.id = m.salon_id
         where m.salon_id = p_salon_id
           and m.activo
           and m.user_id is not null
           and (p_profesional_id is null or m.id = p_profesional_id)
           and (public.gadu_es_pro(s.id) or m.rol = 'owner')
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
    v_cerrado := v_configurado and not exists (
        select 1
          from public.profesional_horarios h
          join public.miembros_salon m on m.id = h.miembro_id
         where h.salon_id = p_salon_id
           and m.activo
           and m.salon_id = p_salon_id
           and h.activo
           and h.dia_semana = extract(dow from p_fecha)::int
           and (p_profesional_id is null or h.miembro_id = p_profesional_id)
    );

    return jsonb_build_object(
        'slots', coalesce(v_slots, '[]'::jsonb),
        'configurado', v_configurado,
        'cerrado', v_cerrado
    );
end $$;

comment on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) is
    'GADU Turnos I113/I117/I118/I123: slots reales. Fallback 09-20 solo para un profesional sin filas y con miembros_salon.horarios_legacy=true.';

revoke all on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) from public;
grant execute on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) to anon, authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Columna nueva:
-- select column_name, data_type, column_default, is_nullable
--   from information_schema.columns
--  where table_schema = 'public'
--    and table_name = 'miembros_salon'
--    and column_name = 'horarios_legacy';
-- esperado: boolean | false | NO
--
-- 2) Fallback condicionado (no debe existir un fallback sin horarios_legacy):
-- select position('p.horarios_legacy' in prosrc) > 0 as fallback_explicito,
--        position('where not exists' in prosrc) > 0 as conserva_chequeo
--   from pg_proc
--  where pronamespace = 'public'::regnamespace
--    and proname = 'gadu_reserva_disponibilidad';
-- esperado: true | true
--
-- 3) Profesional sin filas y sin flag: debe devolver slots vacío, configurado=false.
-- select public.gadu_reserva_disponibilidad('<salon>', '<miembro>', <servicio>, '<fecha>');
--
-- 4) Para un legado explícito:
-- update public.miembros_salon
--    set horarios_legacy = true
--  where id = '<miembro-legado>' and salon_id = '<salon>';
-- (Solo tras revisar que ese profesional dependa del fallback 09–20.)
-- ============================================================================
