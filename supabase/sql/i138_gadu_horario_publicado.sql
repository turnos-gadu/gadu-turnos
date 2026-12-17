-- ============================================================================
-- GADU TURNOS · I138 · Horario publicado explícito
--
-- Objetivo:
--   · distinguir "nunca configurado" de "semana publicada, incluso vacía";
--   · conservar el fallback legado 09–20 solo con horarios_legacy=true y cero filas;
--   · no apagar horarios_legacy al editar solo el perfil/servicios.
--
-- Compatibilidad:
--   · el frontend nuevo envía p_horarios = NULL a
--     gadu_guardar_profesional_completo cuando solo guarda perfil/servicios;
--   · si p_horarios viene presente (incluso []), es una publicación explícita.
--   · no se modifican gadu_guardar_horarios, i123 ni i133.
--   · no cambian los permisos/RLS: mismas firmas y mismos grants.
--
-- Idempotente: ADD COLUMN IF NOT EXISTS + CREATE OR REPLACE + UPDATE solo de nulos.
-- ============================================================================

begin;

alter table public.miembros_salon
    add column if not exists horario_publicado_en timestamptz;

comment on column public.miembros_salon.horario_publicado_en is
    'GADU Turnos I138: cuándo se publicó explícitamente la agenda. NULL = nunca publicado. Non-NULL = publicado, incluso si la semana quedó vacía/cerrada.';

-- Backfill seguro, solo miembros con horario publicado o legado:
-- filas activas, filas todas inactivas (cerrado), o legacy sin filas.
update public.miembros_salon m
   set horario_publicado_en = now()
 where m.horario_publicado_en is null
   and (
       coalesce(m.horarios_legacy, false)
       or exists (
           select 1
             from public.profesional_horarios h
            where h.miembro_id = m.id
              and h.salon_id = m.salon_id
       )
   );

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

create or replace function public.gadu_publicar_horario_semanal(
    p_miembro_id uuid,
    p_horarios   jsonb
)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
    -- La RPC interna valida owner o miembro propio y los tramos.
    perform public.gadu_guardar_horarios(p_miembro_id, p_horarios);
    -- Una publicación explícita (incluso una semana vacía = cerrada) sale
    -- del fallback legado. No se toca `horarios_legacy` al editar perfil.
    update public.miembros_salon
       set horarios_legacy = false,
           horario_publicado_en = now()
     where id = p_miembro_id;
end $$;

create or replace function public.gadu_reserva_salon(
    p_slug     text default null,
    p_salon_id uuid default null
)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
    select jsonb_build_object(
        'salon_id',       s.id,
        'slug',           s.slug,
        'nombre',         s.nombre,
        'rubro',          s.rubro,
        'bio',            coalesce(s.bio, s.descripcion, ''),
        'logo_url',       s.logo_url,
        'foto_portada_url', s.foto_portada_url,
        'instagram',      s.instagram,
        'direccion',      s.direccion,
        'telefono',       s.telefono_contacto,
        'tema',           case when public.gadu_es_pro(s.id)
                                then coalesce(nullif(s.landing_tema, ''), 'libreta')
                                else 'libreta'
                           end,
        'modo',           coalesce(nullif(s.landing_modo, ''), 'dia'),
        'multi_staff',    public.gadu_es_pro(s.id),
        'requiere_sena',  coalesce(s.sena_online_activa, false) and coalesce(s.sena_online_monto, 0) > 0,
        'sena_monto',     coalesce(s.sena_online_monto, 0),
        'sena_instrucciones',
            case when coalesce(s.sena_online_activa, false) and coalesce(s.sena_online_monto, 0) > 0
                 then nullif(btrim(coalesce(s.sena_online_instrucciones, '')), '')
                 else null
            end,
        'reservas_habilitadas',
            coalesce((pl.caracteristicas ->> 'reservas_link')::boolean, false),
        'profesionales', coalesce((
            select jsonb_agg(jsonb_build_object(
                       'id', m.id,
                       'nombre', coalesce(nullif(m.nombre, ''), 'Profesional'),
                       'color', m.color_agenda,
                       'telefono', case when m.telefono_publico_visible then m.telefono_publico else null end,
                       'publicado', (m.horario_publicado_en is not null),
                       'servicios', coalesce((
                           select jsonb_agg(sp.servicio_id)
                             from public.servicio_profesionales sp
                            where sp.miembro_id = m.id
                              and sp.salon_id = s.id
                              and sp.activo
                       ), '[]'::jsonb)
                   ) order by case when m.rol = 'owner' then 0 else 1 end, m.creado_en)
              from public.miembros_salon m
             where m.salon_id = s.id
               and m.activo
               and m.user_id is not null
               and (public.gadu_es_pro(s.id) or m.rol = 'owner')
        ), '[]'::jsonb),
        'servicios', coalesce((
            select jsonb_agg(jsonb_build_object(
                       'id', v.id,
                       'nombre', v.nombre,
                       'precio', v.precio_base,
                       'duracion', v.duracion_minutos
                   ) order by v.nombre)
              from public.servicios v
             where v.salon_id = s.id
        ), '[]'::jsonb)
    )
    from public.salones s
    left join public.planes pl on pl.id = s.plan_id
    where s.activo is true
      and (
          (p_salon_id is not null and s.id = p_salon_id)
          or (p_slug is not null and s.slug = lower(btrim(p_slug)))
      )
    limit 1;
$$;

create or replace function public.gadu_guardar_profesional_completo(
    p_miembro_id uuid,
    p_nombre     text,
    p_telefono   text,
    p_visible    boolean,
    p_color      text,
    p_horarios   jsonb,
    p_servicios  bigint[]
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_salon uuid;
begin
    -- Verificación temprana (las RPCs internas la repiten por seguridad).
    select m.salon_id
      into v_salon
      from public.miembros_salon m
     where m.id = p_miembro_id;

    if v_salon is null or not public.es_owner(v_salon) then
        raise exception 'sin_permisos';
    end if;

    -- Misma transacción del statement: cualquier excepción revierte todo.
    perform public.gadu_guardar_profesional(
        p_miembro_id, p_nombre, p_telefono, p_visible, p_color
    );
    -- I138 · p_horarios NULL = solo perfil/servicios. No se toca la agenda,
    -- ni horarios_legacy, ni la marca de publicación.
    if p_horarios is not null then
        perform public.gadu_guardar_horarios(
            p_miembro_id, p_horarios
        );
        update public.miembros_salon
           set horarios_legacy = false,
               horario_publicado_en = now()
         where id = p_miembro_id;
    end if;
    perform public.gadu_guardar_servicios_profesional(
        p_miembro_id, p_servicios
    );
end $$;


-- ============================================================================
-- Permisos: mismas firmas y roles que i123/i133. Solo authenticated/public
-- segun cada RPC; ninguna RPC de escritura queda disponible para anon.
-- ============================================================================
revoke all on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) from public;
grant execute on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) to anon, authenticated;

revoke all on function public.gadu_publicar_horario_semanal(uuid, jsonb) from public, anon;
grant execute on function public.gadu_publicar_horario_semanal(uuid, jsonb) to authenticated;

revoke all on function public.gadu_reserva_salon(text, uuid) from public;
grant execute on function public.gadu_reserva_salon(text, uuid) to anon, authenticated;

revoke all on function public.gadu_guardar_profesional_completo(uuid, text, text, boolean, text, jsonb, bigint[]) from public, anon;
grant execute on function public.gadu_guardar_profesional_completo(uuid, text, text, boolean, text, jsonb, bigint[]) to authenticated;

comment on function public.gadu_reserva_disponibilidad(uuid, uuid, bigint, date) is
    'GADU Turnos I123/I138: slots reales. configurado se lee de miembros_salon.horario_publicado_en; fallback 09-20 solo para legacy sin filas.';

comment on function public.gadu_reserva_salon(text, uuid) is
    'GADU Turnos I133/I138: el salón público solo expone profesionales con horario_publicado_en; los cerrados siguen listados para mostrar el estado.';

comment on function public.gadu_guardar_profesional_completo(uuid, text, text, boolean, text, jsonb, bigint[]) is
    'GADU Turnos I122/I138: perfil + servicios + (si p_horarios no es NULL) publicación explícita de agenda. NULL no toca horarios_legacy ni la marca de publicación.';

comment on function public.gadu_publicar_horario_semanal(uuid, jsonb) is
    'GADU Turnos I133/I138: publica la semana (incluida vacía), marca horario_publicado_en y deja horarios_legacy=false.';

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Columna y backfill:
-- select column_name, data_type, is_nullable from information_schema.columns
--  where table_schema='public' and table_name='miembros_salon'
--    and column_name='horario_publicado_en';
-- select id,nombre,horarios_legacy,horario_publicado_en
--   from public.miembros_salon order by nombre;
-- 2) Firma/grants: las mismas de i123/i133.
-- 3) Semana vacía publicada: horario_publicado_en no es null, horarios_legacy=false,
--    gadu_reserva_salon.publicado=true, disponibilidad.configurado=true y cerrado=true.
-- 4) Solo perfil en legado: horarios_legacy sigue true y horario_publicado_en no cambia.
-- 5) Staff: gadu_publicar_horario_semanal continúa aceptando solo miembro propio;
--    owner: gadu_guardar_profesional_completo sigue siendo owner-only.
-- ============================================================================
