-- ============================================================================
-- GADU TURNOS · I133 · Calendario semanal: permisos y publicación
--
-- · El owner conserva el control total.
-- · Un miembro/staff activo puede editar SOLO su propio horario y bloqueos.
-- · `gadu_publicar_horario_semanal` publica la semana y deja
--   `horarios_legacy = false` (el fallback 09–20 queda solo para legados
--   explícitos que no publicaron una semana).
-- · `gadu_reserva_salon` informa `publicado` por profesional para que la
--   vista pública oculte o marque a quienes no tienen horario publicado.
-- ============================================================================

begin;

create or replace function public.gadu_guardar_horarios(
    p_miembro_id uuid,
    p_horarios jsonb
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_salon uuid;
    v_uid   uuid := auth.uid();
    v_owner boolean := false;
begin
    select m.salon_id into v_salon
      from public.miembros_salon m
     where m.id = p_miembro_id;

    if v_salon is null then
        raise exception 'miembro_invalido';
    end if;

    v_owner := public.es_owner(v_salon);
    if not v_owner and not exists (
        select 1
          from public.miembros_salon m
         where m.id = p_miembro_id
           and m.salon_id = v_salon
           and m.user_id = v_uid
           and coalesce(m.activo, true)
    ) then
        raise exception 'sin_permisos';
    end if;

    if exists (
        select 1
          from jsonb_to_recordset(coalesce(p_horarios, '[]'::jsonb))
               as a(dia_semana int, hora_inicio time, hora_fin time, activo boolean)
         where coalesce(a.activo, true)
           and a.dia_semana between 0 and 6
           and (a.hora_inicio is null or a.hora_fin is null or a.hora_fin <= a.hora_inicio)
    ) then
        raise exception 'horario_invalido';
    end if;

    if exists (
        select 1
          from jsonb_to_recordset(coalesce(p_horarios, '[]'::jsonb))
               as a(dia_semana int, hora_inicio time, hora_fin time, activo boolean)
          join jsonb_to_recordset(coalesce(p_horarios, '[]'::jsonb))
               as b(dia_semana int, hora_inicio time, hora_fin time, activo boolean)
            on a.dia_semana = b.dia_semana
         where coalesce(a.activo, true)
           and coalesce(b.activo, true)
           and a.hora_inicio < b.hora_fin
           and b.hora_inicio < a.hora_fin
           and (a.hora_inicio <> b.hora_inicio or a.hora_fin <> b.hora_fin)
    ) then
        raise exception 'horario_solapado';
    end if;

    update public.profesional_horarios
       set activo = false
     where salon_id = v_salon
       and miembro_id = p_miembro_id;

    insert into public.profesional_horarios
        (salon_id, miembro_id, dia_semana, hora_inicio, hora_fin, activo)
    select v_salon, p_miembro_id, x.dia_semana, x.hora_inicio, x.hora_fin, coalesce(x.activo, true)
      from jsonb_to_recordset(coalesce(p_horarios, '[]'::jsonb))
           as x(dia_semana int, hora_inicio time, hora_fin time, activo boolean)
     where x.dia_semana between 0 and 6
       and x.hora_fin > x.hora_inicio
    on conflict (salon_id, miembro_id, dia_semana, hora_inicio, hora_fin)
    do update set activo = excluded.activo;
end $$;

revoke all on function public.gadu_guardar_horarios(uuid, jsonb) from public, anon;
grant execute on function public.gadu_guardar_horarios(uuid, jsonb) to authenticated;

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
       set horarios_legacy = false
     where id = p_miembro_id;
end $$;

revoke all on function public.gadu_publicar_horario_semanal(uuid, jsonb) from public, anon;
grant execute on function public.gadu_publicar_horario_semanal(uuid, jsonb) to authenticated;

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
    v_salon uuid;
    v_id    bigint;
    v_uid   uuid := auth.uid();
begin
    select m.salon_id into v_salon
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

    if p_id is not null then
        update public.profesional_bloqueos
           set fecha = p_fecha,
               hora_inicio = p_inicio,
               hora_fin = p_fin,
               motivo = nullif(btrim(coalesce(p_motivo, '')), ''),
               activo = coalesce(p_activo, true)
         where id = p_id
           and salon_id = v_salon
           and miembro_id = p_miembro_id
        returning id into v_id;
    else
        insert into public.profesional_bloqueos
            (salon_id, miembro_id, fecha, hora_inicio, hora_fin, motivo, activo)
        values
            (v_salon, p_miembro_id, p_fecha, p_inicio, p_fin,
             nullif(btrim(coalesce(p_motivo, '')), ''), coalesce(p_activo, true))
        returning id into v_id;
    end if;

    return v_id;
end $$;

revoke all on function public.gadu_guardar_bloqueo(uuid, date, time, time, text, bigint, boolean) from public, anon;
grant execute on function public.gadu_guardar_bloqueo(uuid, date, time, time, text, bigint, boolean) to authenticated;

create or replace function public.gadu_anular_bloqueo(p_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_salon uuid;
    v_miembro uuid;
begin
    select b.salon_id, b.miembro_id into v_salon, v_miembro
      from public.profesional_bloqueos b
     where b.id = p_id;

    if v_salon is null then
        raise exception 'bloqueo_no_existe';
    end if;
    if not (public.es_owner(v_salon) or exists (
        select 1 from public.miembros_salon m
         where m.id = v_miembro
           and m.salon_id = v_salon
           and m.user_id = auth.uid()
           and coalesce(m.activo, true)
    )) then
        raise exception 'sin_permisos';
    end if;

    update public.profesional_bloqueos
       set activo = false
     where id = p_id
       and salon_id = v_salon;
end $$;

revoke all on function public.gadu_anular_bloqueo(bigint) from public, anon;
grant execute on function public.gadu_anular_bloqueo(bigint) to authenticated;

-- `gadu_reserva_salon` con marca `publicado` por profesional.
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
                       'publicado', (
                           exists (
                               select 1 from public.profesional_horarios h
                                where h.miembro_id = m.id
                                  and h.salon_id = s.id
                                  and h.activo
                           )
                           or (
                               coalesce(m.horarios_legacy, false)
                               and not exists (
                                   select 1 from public.profesional_horarios h2
                                    where h2.miembro_id = m.id
                                      and h2.salon_id = s.id
                               )
                           )
                       ),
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

revoke all on function public.gadu_reserva_salon(text, uuid) from public;
grant execute on function public.gadu_reserva_salon(text, uuid) to anon, authenticated;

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
    perform public.gadu_guardar_horarios(
        p_miembro_id, p_horarios
    );
    -- I133: el guardado del dueño es una publicación explícita de la semana.
    update public.miembros_salon
       set horarios_legacy = false
     where id = p_miembro_id;
    perform public.gadu_guardar_servicios_profesional(
        p_miembro_id, p_servicios
    );
end $$;

revoke all on function public.gadu_guardar_profesional_completo(uuid, text, text, boolean, text, jsonb, bigint[]) from public, anon;
grant execute on function public.gadu_guardar_profesional_completo(uuid, text, text, boolean, text, jsonb, bigint[]) to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN
-- ============================================================================
-- · staff: p_miembro_id debe ser su propio miembro activo; owner: cualquiera.
-- · gadu_publicar_horario_semanal deja horarios_legacy=false.
-- · gadu_guardar_bloqueo/anular_bloqueo permiten owner o miembro propio.
-- · gadu_reserva_salon expone `publicado` por profesional.
-- ============================================================================
