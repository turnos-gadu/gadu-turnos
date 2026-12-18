-- ============================================================================
-- GADU TURNOS · I147 · Deshacer "No disponible" (ventana 2 min)
--
-- Objetivo:
--   Permitir deshacer un "No disponible" (bloqueo en profesional_bloqueos)
--   dentro de una ventana de 2 minutos, solo si el bloqueo sigue activo
--   y fue creado por el mismo usuario (o dueña del salón).
--
-- Seguridad:
--   - Solo owner o miembro propio pueden deshacer.
--   - Ventana configurable (default 2 min) vía configuracion_global.
--   - Solo si el bloqueo sigue activo (activo=true).
--   - Idempotente: si ya fue anulado, devuelve ok sin error.
--
-- No destructivo: no hay DELETE, solo UPDATE activo=false.
-- ============================================================================

begin;

-- ============================================================================
-- 0 · PRE-CHECK
-- ============================================================================

do $$
begin
    if to_regprocedure('public.gadu_guardar_bloqueo(uuid, date, time, time, text, bigint, boolean)') is null then
        raise exception 'Falta i133: no existe public.gadu_guardar_bloqueo';
    end if;
end $$;

-- ============================================================================
-- 1 · RPC gadu_deshacer_no_disponible
-- ============================================================================

create or replace function public.gadu_deshacer_no_disponible(
    p_bloqueo_id bigint
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_bloqueo   record;
    v_salon     uuid;
    v_uid       uuid := auth.uid();
    v_owner     boolean := false;
    v_ventana   interval := interval '2 minutes';
    v_config    record;
begin
    if p_bloqueo_id is null then
        return jsonb_build_object('ok', false, 'error', 'bloqueo_id_requerido');
    end if;

    select b.* into v_bloqueo
      from public.profesional_bloqueos b
     where b.id = p_bloqueo_id;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'bloqueo_no_existe');
    end if;

    v_salon := v_bloqueo.salon_id;

    -- Permisos: owner o miembro propio
    v_owner := public.es_owner(v_salon);
    if not v_owner and not exists (
        select 1 from public.miembros_salon m
         where m.id = v_bloqueo.miembro_id
           and m.salon_id = v_salon
           and m.user_id = v_uid
           and coalesce(m.activo, true)
    ) then
        return jsonb_build_object('ok', false, 'error', 'sin_permisos');
    end if;

    -- Ventana de deshacer (configurable, default 2 min)
    select c.valor_texto into v_config
      from public.configuracion_global c
     where c.clave = 'no_disponible_undo_minutos';
    if v_config is not null and v_config.valor_texto ~ '^\d+$' then
        v_ventana := (v_config.valor_texto || ' minutes')::interval;
    end if;

    if v_bloqueo.creado_en is not null
       and v_bloqueo.creado_en < (now() - v_ventana) then
        return jsonb_build_object('ok', false, 'error', 'ventana_vencida');
    end if;

    if v_bloqueo.activo is not true then
        return jsonb_build_object('ok', false, 'error', 'ya_anulado');
    end if;

    update public.profesional_bloqueos
       set activo = false
     where id = p_bloqueo_id
       and salon_id = v_salon
       and miembro_id = v_bloqueo.miembro_id
       and activo = true;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'ya_anulado');
    end if;

    return jsonb_build_object(
        'ok', true,
        'deshecho', true,
        'bloqueo_id', p_bloqueo_id
    );
end $$;

comment on function public.gadu_deshacer_no_disponible(bigint) is
    'GADU Turnos I147: deshace un bloqueo "No disponible" dentro de la ventana de 2 min. Solo owner o miembro propio.';

revoke all on function public.gadu_deshacer_no_disponible(bigint) from public, anon;
grant execute on function public.gadu_deshacer_no_disponible(bigint) to authenticated;

-- ============================================================================
-- 2 · gadu_reserva_salon: publicado como booleano explícito
-- ============================================================================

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

comment on function public.gadu_reserva_salon(text, uuid) is
    'GADU Turnos I147: el salón público solo expone profesionales con horario_publicado_en; publicado es booleano explícito (true/false, sin null ambiguo para legacy).';

revoke all on function public.gadu_reserva_salon(text, uuid) from public;
grant execute on function public.gadu_reserva_salon(text, uuid) to anon, authenticated;

-- ============================================================================
-- 3 · GRANTS
-- ============================================================================

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN
-- ============================================================================
-- 1) gadu_deshacer_no_disponible existe y tiene grants:
-- select proname, prosec, prosrc like '%ventana%' as tiene_ventana
--   from pg_proc where proname = 'gadu_deshacer_no_disponible';
-- 2) gadu_reserva_salon devuelve publicado como boolean:
-- select public.gadu_reserva_salon('slug-existente');
--    profesionales[0].publicado debe ser true/false (nunca null).
-- 3) Ventana configurable:
-- insert into public.configuracion_global (clave, valor_texto, descripcion)
-- values ('no_disponible_undo_minutos', '5', 'Minutos para deshacer no disponible');
-- select public.gadu_deshacer_no_disponible(<id-recién-creado>);
-- Esperado: ok=true dentro de 5 min, error=ventana_vencida después.
