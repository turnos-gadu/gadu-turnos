-- ============================================================================
-- GADU TURNOS · I130 · Soporte: sesión real de 15 minutos
--
-- Requiere i129 (solicitudes/códigos).
--
--   · support_sessions: sesión temporal ligada a una solicitud aprobada;
--   · token aleatorio de alta entropía, guardado SOLO como hash SHA-256;
--   · 15 minutos absolutos, validados en servidor en cada lectura/acción;
--   · scope read (por defecto) bloquea escrituras; write_acotado solo permite
--     perfil/horarios/reservas y NUNCA finanzas/planes/cobros;
--   · avisos al dueño al entrar/salir y auditoría en support_events +
--     auditoria_admin;
--   · el dueño puede listar y revocar sesiones activas.
--
-- Aplicar después de i129.
-- ============================================================================

begin;

create table if not exists public.support_sessions (
    id          uuid primary key default gen_random_uuid(),
    request_id  uuid not null references public.support_requests(id) on delete cascade,
    salon_id    uuid not null references public.salones(id) on delete cascade,
    admin_id    uuid not null references auth.users(id) on delete cascade,
    motivo      text not null,
    scope       text not null check (scope in ('read', 'write_acotado')),
    token_hash  text not null unique,
    started_at  timestamptz not null default now(),
    expires_at  timestamptz not null,
    closed_at   timestamptz,
    revoked_by  uuid references auth.users(id) on delete set null,
    revoked_at  timestamptz,
    created_at  timestamptz not null default now()
);

create index if not exists support_sessions_salon_activa_idx
    on public.support_sessions (salon_id, expires_at desc);
create index if not exists support_sessions_admin_idx
    on public.support_sessions (admin_id, started_at desc);

alter table public.support_sessions enable row level security;
revoke all on public.support_sessions from public, anon, authenticated;

-- Solo el Edge con service_role inicia/valida/cierra; las RPC de dueño
-- filtran por auth.uid() y es_owner.
create or replace function public.soporte_iniciar_sesion(
    p_admin_id   uuid,
    p_request_id uuid,
    p_token_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_r        record;
    v_id       uuid;
    v_expira   timestamptz := now() + interval '15 minutes';
    v_nombre   text;
begin
    if auth.role() <> 'service_role' then
        if not public.es_super_admin() or auth.uid() is distinct from p_admin_id then
            raise exception 'sin_permisos';
        end if;
    end if;
    if p_token_hash is null or char_length(p_token_hash) < 32 then
        raise exception 'token_invalido';
    end if;

    select r.*, s.nombre as salon_nombre
      into v_r
      from public.support_requests r
      join public.salones s on s.id = r.salon_id
     where r.id = p_request_id
       and r.estado = 'aprobada'
       and r.expires_at > now()
       and r.scope in ('read', 'write_acotado')
     for update;

    if not found then raise exception 'solicitud_no_vigente'; end if;

    -- Una sola sesión activa por solicitud.
    update public.support_sessions
       set closed_at = now()
     where request_id = p_request_id and closed_at is null;

    insert into public.support_sessions
        (request_id, salon_id, admin_id, motivo, scope, token_hash, expires_at)
    values
        (p_request_id, v_r.salon_id, p_admin_id, v_r.motivo, v_r.scope, p_token_hash, v_expira)
    returning id into v_id;

    insert into public.support_events
        (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
    values
        (v_r.salon_id, p_admin_id, 'superadmin', 'sesion_iniciada', p_request_id,
         jsonb_build_object('session_id', v_id, 'scope', v_r.scope, 'expira_en', v_expira));

    insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
    values (
        v_r.salon_id, null, 'Soporte ingresó al salón',
        left('Motivo: ' || v_r.motivo || ' · Alcance: ' ||
             case when v_r.scope = 'write_acotado' then 'cambios acotados' else 'solo lectura' end ||
             ' · Vence en 15 minutos. Sin acceso a balance.', 500)
    );

    insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
    values (p_admin_id, v_r.salon_id, 'soporte_sesion_iniciada',
            jsonb_build_object('session_id', v_id, 'request_id', p_request_id,
                               'scope', v_r.scope, 'expira_en', v_expira));

    return jsonb_build_object(
        'ok', true, 'session_id', v_id, 'salon_id', v_r.salon_id,
        'salon', v_r.salon_nombre, 'scope', v_r.scope,
        'motivo', v_r.motivo, 'expira_en', v_expira
    );
end $$;

revoke all on function public.soporte_iniciar_sesion(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.soporte_iniciar_sesion(uuid, uuid, text) to service_role;

-- ── Validación para Edge (service_role) ─────────────────────────────────────
create or replace function public.soporte_validar_sesion(p_token_hash text)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_s record;
begin
    if auth.role() <> 'service_role' then raise exception 'sin_permisos'; end if;
    if p_token_hash is null then raise exception 'token_invalido'; end if;

    select s.*, sa.nombre as salon_nombre
      into v_s
      from public.support_sessions s
      join public.salones sa on sa.id = s.salon_id
     where s.token_hash = p_token_hash
       and s.closed_at is null
       and s.revoked_at is null
       and s.expires_at > now()
     limit 1;

    if not found then raise exception 'sesion_invalida'; end if;

    return jsonb_build_object(
        'ok', true, 'session_id', v_s.id, 'salon_id', v_s.salon_id,
        'salon', v_s.salon_nombre, 'admin_id', v_s.admin_id,
        'scope', v_s.scope, 'motivo', v_s.motivo,
        'expira_en', v_s.expires_at
    );
end $$;

revoke all on function public.soporte_validar_sesion(text) from public, anon, authenticated;
grant execute on function public.soporte_validar_sesion(text) to service_role;

-- ── Acciones whitelisted (service_role) ─────────────────────────────────────
create or replace function public.soporte_registrar_accion(
    p_session_id uuid,
    p_token_hash text,
    p_accion     text,
    p_detalle    jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_s record;
    v_accion text := lower(btrim(coalesce(p_accion, '')));
begin
    if auth.role() <> 'service_role' then raise exception 'sin_permisos'; end if;
    if p_token_hash is null then raise exception 'token_invalido'; end if;

    select * into v_s
      from public.support_sessions
     where id = p_session_id
       and token_hash = p_token_hash
       and closed_at is null
       and revoked_at is null
       and expires_at > now()
     for update;

    if not found then raise exception 'sesion_invalida'; end if;
    if v_s.scope = 'read' then raise exception 'solo_lectura'; end if;
    if v_accion not in ('perfil', 'horarios', 'reservas') then
        raise exception 'accion_no_permitida';
    end if;

    insert into public.support_events
        (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
    values
        (v_s.salon_id, v_s.admin_id, 'superadmin', 'accion_' || v_accion, v_s.request_id,
         coalesce(p_detalle, '{}'::jsonb) || jsonb_build_object('session_id', v_s.id));

    insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
    values (v_s.admin_id, v_s.salon_id, 'soporte_accion_' || v_accion,
            coalesce(p_detalle, '{}'::jsonb) || jsonb_build_object('session_id', v_s.id));

    insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
    values (
        v_s.salon_id, null, 'Acción de soporte registrada',
        left('Soporte realizó una acción de ' || v_accion || ' en modo cambios acotados. Sin acceso a balance.', 500)
    );

    return jsonb_build_object('ok', true, 'accion', v_accion);
end $$;

revoke all on function public.soporte_registrar_accion(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.soporte_registrar_accion(uuid, text, text, jsonb) to service_role;

-- ── Cierre (service_role) ───────────────────────────────────────────────────
create or replace function public.soporte_cerrar_sesion(
    p_session_id uuid,
    p_token_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_s record;
    v_acciones integer;
begin
    if auth.role() <> 'service_role' then raise exception 'sin_permisos'; end if;

    select * into v_s
      from public.support_sessions
     where id = p_session_id
       and token_hash = p_token_hash
       and closed_at is null
     for update;

    if not found then raise exception 'sesion_invalida'; end if;

    update public.support_sessions
       set closed_at = now()
     where id = p_session_id;

    select count(*)::integer into v_acciones
      from public.support_events
     where salon_id = v_s.salon_id
       and detalle ->> 'session_id' = v_s.id::text
       and accion like 'accion_%';

    insert into public.support_events
        (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
    values
        (v_s.salon_id, v_s.admin_id, 'superadmin', 'sesion_cerrada', v_s.request_id,
         jsonb_build_object('session_id', v_s.id, 'acciones', v_acciones));

    insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
    values (
        v_s.salon_id, null, 'Soporte salió del salón',
        left('La sesión de 15 minutos terminó. Acciones registradas: ' || v_acciones || '. Sin acceso a balance.', 500)
    );

    insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
    values (v_s.admin_id, v_s.salon_id, 'soporte_sesion_cerrada',
            jsonb_build_object('session_id', v_s.id, 'acciones', v_acciones));

    return jsonb_build_object('ok', true, 'acciones', v_acciones);
end $$;

revoke all on function public.soporte_cerrar_sesion(uuid, text) from public, anon, authenticated;
grant execute on function public.soporte_cerrar_sesion(uuid, text) to service_role;

-- ── SuperAdmin: solicitudes aprobadas listas para abrir ───────────────────
create or replace function public.soporte_aprobadas()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
    if not public.es_super_admin() then raise exception 'sin_permisos'; end if;

    return jsonb_build_object('solicitudes', coalesce((
        select jsonb_agg(jsonb_build_object(
            'id', r.id, 'salon_id', r.salon_id, 'salon', s.nombre,
            'motivo', r.motivo, 'scope', r.scope,
            'creado_en', r.created_at, 'expira_en', r.expires_at
        ) order by r.responded_at desc)
          from public.support_requests r
          join public.salones s on s.id = r.salon_id
         where r.estado = 'aprobada' and r.expires_at > now()
           and not exists (
               select 1 from public.support_sessions ss
                where ss.request_id = r.id
                  and ss.closed_at is null
                  and ss.revoked_at is null
                  and ss.expires_at > now()
           )
    ), '[]'::jsonb));
end $$;

revoke all on function public.soporte_aprobadas() from public, anon;
grant execute on function public.soporte_aprobadas() to authenticated;

-- ── Dueño: sesiones activas / revocar ──────────────────────────────────────
create or replace function public.soporte_sesiones_activas(p_salon_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
    if auth.uid() is null then raise exception 'sin_sesion'; end if;
    if not public.es_owner(p_salon_id) then raise exception 'sin_permisos'; end if;

    return jsonb_build_object('sesiones', coalesce((
        select jsonb_agg(jsonb_build_object(
            'id', s.id, 'motivo', s.motivo, 'scope', s.scope,
            'inicio', s.started_at, 'expira_en', s.expires_at
        ) order by s.started_at desc)
          from public.support_sessions s
         where s.salon_id = p_salon_id
           and s.closed_at is null
           and s.revoked_at is null
           and s.expires_at > now()
    ), '[]'::jsonb));
end $$;

revoke all on function public.soporte_sesiones_activas(uuid) from public, anon;
grant execute on function public.soporte_sesiones_activas(uuid) to authenticated;

create or replace function public.soporte_revocar_sesion(p_session_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid uuid := auth.uid();
    v_s record;
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;

    select * into v_s
      from public.support_sessions
     where id = p_session_id
       and closed_at is null
       and revoked_at is null
     for update;

    if not found then raise exception 'sesion_invalida'; end if;
    if not public.es_owner(v_s.salon_id) then raise exception 'sin_permisos'; end if;

    update public.support_sessions
       set closed_at = now(), revoked_at = now(), revoked_by = v_uid
     where id = p_session_id;

    insert into public.support_events
        (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
    values
        (v_s.salon_id, v_uid, 'owner', 'sesion_revocada', v_s.request_id,
         jsonb_build_object('session_id', v_s.id));

    insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
    values (
        null, v_s.admin_id, 'Sesión de soporte revocada',
        left('La dueña revocó la sesión de soporte del salón. Motivo: ' || v_s.motivo, 500)
    );

    return jsonb_build_object('ok', true);
end $$;

revoke all on function public.soporte_revocar_sesion(uuid) from public, anon;
grant execute on function public.soporte_revocar_sesion(uuid) to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN
-- ============================================================================
-- · support_sessions.token_hash guarda SHA-256, nunca el token.
-- · expires_at = started_at + 15 min; validar exige expires_at > now().
-- · funciones service_role revocadas para anon/authenticated.
-- · soporte_sesiones_activas/revocar_sesion exigen es_owner.
-- · notificaciones y auditoría no contienen balance.
-- ============================================================================
