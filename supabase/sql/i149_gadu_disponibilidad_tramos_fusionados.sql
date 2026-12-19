-- ============================================================================
-- GADU TURNOS · I149 · Disponibilidad: tramos fusionados y granularidad 15 min
--
-- PROBLEMA (disponibilidad pública con servicios largos, p.ej. 120 min)
--   i141/i138/i123 generaban slots con un `generate_series` por cada FILA
--   de `profesional_horarios`, con paso de 30 min. Consecuencias:
--     · dos filas contiguas (09:00-10:00 + 10:00-12:00) que la grilla del
--       admin pinta como una sola franja verde no daban ningún slot de
--       120 min: el SQL buscaba 120 min dentro de una sola fila;
--     · la grilla permite bordes cada 15 min, pero el SQL sólo generaba
--       inicios cada 30 min (se perdían slots válidos, p.ej. 09:15);
--     · un servicio de 120 min podía quedar sin cupo aunque la agenda
--       mostrara horas cargadas.
--
-- SOLUCIÓN
--   1) Fusionar los tramos activos del mismo profesional/día que sean
--      adyacentes o solapados (CTEs horarios_ordenados → horarios_saltos →
--      horarios_grupos → horarios_fusionados), antes de generar slots.
--      El fallback legacy 09-20 se mantiene igual que i123/i138/i141.
--   2) Generar slots cada 15 min (igual que SEMANA_PASO = 15 de index.html).
--   3) Mantener intactos filtros de publicación, servicio, bloqueos, turnos,
--      solicitudes, `v_cerrado`, firma, SECURITY DEFINER, search_path y grants.
--
-- No destructivo: CREATE OR REPLACE de la misma firma. No modifica
-- i141/i147 ni `gadu_reserva_solicitud_v2` (que valida contra esta función).
-- Idempotente: se puede correr varias veces.
-- ============================================================================

begin;

-- Pre-check: requiere migraciones previas (i138/i141).
do $$
begin
    if to_regprocedure('public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date)') is null then
        raise exception 'Falta i141: no existe gadu_reserva_disponibilidad';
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
    ),
    -- T2/I149: unir tramos activos adyacentes o solapados del mismo
    -- profesional/día antes de generar slots. Sin esto, un servicio de
    -- 120 min no entra en dos filas contiguas de 60 min (aunque la grilla
    -- del admin las muestre como una sola franja verde).
    horarios_ordenados as (
        select h.miembro_id, h.hora_inicio, h.hora_fin,
               max(h.hora_fin) over (
                   partition by h.miembro_id
                   order by h.hora_inicio, h.hora_fin
                   rows between unbounded preceding and current row
               ) as max_fin_hasta
          from horarios h
    ),
    horarios_saltos as (
        select o.miembro_id, o.hora_inicio, o.hora_fin,
               case
                   when lag(o.max_fin_hasta) over (
                            partition by o.miembro_id
                            order by o.hora_inicio, o.hora_fin
                        ) is null
                        or o.hora_inicio > lag(o.max_fin_hasta) over (
                            partition by o.miembro_id
                            order by o.hora_inicio, o.hora_fin
                        )
                   then 1 else 0 end as nuevo_grupo
          from horarios_ordenados o
    ),
    horarios_grupos as (
        select s.miembro_id, s.hora_inicio, s.hora_fin,
               sum(s.nuevo_grupo) over (
                   partition by s.miembro_id
                   order by s.hora_inicio, s.hora_fin
                   rows between unbounded preceding and current row
               ) as grupo
          from horarios_saltos s
    ),
    horarios_fusionados as (
        select g.miembro_id,
               min(g.hora_inicio) as hora_inicio,
               max(g.hora_fin) as hora_fin
          from horarios_grupos g
         group by g.miembro_id, g.grupo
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
                  join horarios_fusionados h on h.miembro_id = p.miembro_id
            ) b
            cross join lateral generate_series(
                (p_fecha + b.hora_inicio)::timestamp,
                (p_fecha + b.hora_fin)::timestamp - make_interval(mins => v_duracion),
                -- T2/I149: la grilla semanal del admin trabaja en pasos de 15 min.
                -- El SQL debe ofrecer las mismas granularidades (antes 30).
                interval '15 minutes'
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


revoke all on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) from public;
grant execute on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) to anon, authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) La función vigente no contiene el paso 30 min ni el join por fila:
-- select prosrc from pg_proc
--  where proname = 'gadu_reserva_disponibilidad'
--    and pronamespace = 'public'::regnamespace;
--    Debe contener `horarios_fusionados` e `interval '15 minutes'`.
--
-- 2) Caso: dos filas contiguas de 60 min = 120 min → debe haber slots:
--    insertar (temporalmente, en QA) 09:00-10:00 y 10:00-12:00;
--    con servicio de 120 min la RPC debe devolver slots (09:00, 09:15, 09:30...).
--
-- 3) Caso: dos filas separadas (09:00-10:00 y 11:00-12:00) con servicio de
--    120 min → 0 slots (no hay cobertura continua suficiente).
--
-- 4) Un tramo 09:00-11:15 con servicio 120 min → debe ofrecer 09:00 y 09:15
--    (antes, con paso 30 min, sólo ofrecía 09:00).
--
-- 5) Mismos slots que antes para tramos ya existentes de 120+ min:
--    la fusión no debe eliminar disponibilidad ni cambiar permisos.
