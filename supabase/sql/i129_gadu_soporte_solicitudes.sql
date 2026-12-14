-- ============================================================================
-- GADU TURNOS · I129 · Soporte: solicitudes, códigos y avisos
--
-- Objetivo:
--   · el dueño puede pedir soporte, generar un código de un solo uso o revocar;
--   · el SuperAdmin (AAL2 vía es_super_admin) aprueba/rechaza o valida códigos;
--   · motivo obligatorio (10–200 chars) y alcance read/write_acotado;
--   · avisos al dueño y a los superadmins en `notificaciones`;
--   · auditoría del ciclo en `support_events` + `auditoria_admin`;
--   · SIN exponer balance, hashes ni códigos en claro.
--
-- Esta migración NO abre una sesión de soporte: deja la solicitud aprobada
-- lista para que el Tramo 2 cree la ventana real de 15 minutos.
--
-- Orden: aplicar después de i128.
-- ============================================================================

begin;

create table if not exists public.support_codes (
    id          uuid primary key default gen_random_uuid(),
    salon_id    uuid not null references public.salones(id) on delete cascade,
    owner_id    uuid not null references auth.users(id) on delete cascade,
    motivo      text not null,
    scope       text not null default 'read' check (scope in ('read', 'write_acotado')),
    code_hash   text not null,
    expires_at  timestamptz not null,
    used_at     timestamptz,
    used_by     uuid references auth.users(id) on delete set null,
    revoked_at  timestamptz,
    created_at  timestamptz not null default now()
);

create table if not exists public.support_requests (
    id            uuid primary key default gen_random_uuid(),
    salon_id      uuid not null references public.salones(id) on delete cascade,
    requested_by  uuid not null references auth.users(id) on delete cascade,
    motivo        text not null,
    scope         text not null default 'read' check (scope in ('read', 'write_acotado')),
    estado        text not null default 'pendiente' check (estado in ('pendiente', 'aprobada', 'rechazada', 'revocada', 'expirada')),
    admin_id      uuid references auth.users(id) on delete set null,
    admin_motivo  text,
    created_at    timestamptz not null default now(),
    expires_at    timestamptz not null,
    responded_at  timestamptz,
    revoked_at    timestamptz
);

create table if not exists public.support_events (
    id                uuid primary key default gen_random_uuid(),
    salon_id          uuid not null references public.salones(id) on delete cascade,
    actor_id          uuid references auth.users(id) on delete set null,
    actor_rol         text not null,
    accion            text not null,
    support_request_id uuid references public.support_requests(id) on delete set null,
    support_code_id   uuid references public.support_codes(id) on delete set null,
    detalle           jsonb not null default '{}'::jsonb,
    creado_en         timestamptz not null default now()
);

create index if not exists support_requests_salon_estado_idx
    on public.support_requests (salon_id, estado, created_at desc);
create index if not exists support_codes_salon_expira_idx
    on public.support_codes (salon_id, expires_at desc);
create index if not exists support_events_salon_idx
    on public.support_events (salon_id, creado_en desc);

alter table public.support_codes enable row level security;
alter table public.support_requests enable row level security;
alter table public.support_events enable row level security;

revoke all on public.support_codes from public, anon, authenticated;
revoke all on public.support_requests from public, anon, authenticated;
revoke all on public.support_events from public, anon, authenticated;

-- ── helper interno ──────────────────────────────────────────────────────────
create or replace function public.soporte_motivo_valido(p_motivo text)
returns boolean
language sql
immutable
as $$
    select char_length(btrim(coalesce(p_motivo, ''))) between 10 and 200;
$$;

revoke all on function public.soporte_motivo_valido(text) from public;

-- ── dueño: solicitar ────────────────────────────────────────────────────────
create or replace function public.soporte_solicitar(
    p_salon_id uuid,
    p_motivo   text,
    p_scope    text default 'read'
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid    uuid := auth.uid();
    v_scope  text := coalesce(nullif(btrim(p_scope), ''), 'read');
    v_id     uuid;
    v_nombre text;
    v_expira timestamptz := now() + interval '15 minutes';
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;
    if not public.es_owner(p_salon_id) then raise exception 'sin_permisos'; end if;
    if not public.soporte_motivo_valido(p_motivo) then raise exception 'motivo_invalido'; end if;
    if v_scope not in ('read', 'write_acotado') then raise exception 'scope_invalido'; end if;

    select nombre into v_nombre from public.salones where id = p_salon_id;

    update public.support_requests
       set estado = 'revocada', revoked_at = now()
     where salon_id = p_salon_id and estado = 'pendiente';

    insert into public.support_requests
        (salon_id, requested_by, motivo, scope, expires_at)
    values
        (p_salon_id, v_uid, btrim(p_motivo), v_scope, v_expira)
    returning id into v_id;

    insert into public.support_events
        (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
    values
        (p_salon_id, v_uid, 'owner', 'solicitud_creada', v_id,
         jsonb_build_object('motivo', btrim(p_motivo), 'scope', v_scope));

    insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
    values (
        null, null,
        'Nueva solicitud de soporte',
        left('Salón: ' || coalesce(v_nombre, 'Salón') || ' · Motivo: ' || btrim(p_motivo) || ' · Alcance: ' || v_scope, 500)
    );

    return jsonb_build_object('ok', true, 'id', v_id, 'expira_en', v_expira);
end $$;

revoke all on function public.soporte_solicitar(uuid, text, text) from public, anon;
grant execute on function public.soporte_solicitar(uuid, text, text) to authenticated;

-- ── dueño: generar código de un uso ─────────────────────────────────────────
create or replace function public.soporte_generar_codigo(
    p_salon_id uuid,
    p_motivo   text,
    p_scope    text default 'read'
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid    uuid := auth.uid();
    v_scope  text := coalesce(nullif(btrim(p_scope), ''), 'read');
    v_code   text;
    v_bytes  bytea;
    v_id     uuid;
    v_expira timestamptz := now() + interval '15 minutes';
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;
    if not public.es_owner(p_salon_id) then raise exception 'sin_permisos'; end if;
    if not public.soporte_motivo_valido(p_motivo) then raise exception 'motivo_invalido'; end if;
    if v_scope not in ('read', 'write_acotado') then raise exception 'scope_invalido'; end if;

    v_bytes := extensions.gen_random_bytes(4);
    v_code := lpad((
        (
            (get_byte(v_bytes, 0)::bigint * 16777216)
            + (get_byte(v_bytes, 1)::bigint * 65536)
            + (get_byte(v_bytes, 2)::bigint * 256)
            + get_byte(v_bytes, 3)::bigint
        ) % 1000000
    )::text, 6, '0');

    update public.support_codes
       set revoked_at = now()
     where salon_id = p_salon_id and used_at is null and revoked_at is null;

    insert into public.support_codes
        (salon_id, owner_id, motivo, scope, code_hash, expires_at)
    values
        (p_salon_id, v_uid, btrim(p_motivo), v_scope,
         extensions.crypt(v_code, extensions.gen_salt('bf', 10)), v_expira)
    returning id into v_id;

    insert into public.support_events
        (salon_id, actor_id, actor_rol, accion, support_code_id, detalle)
    values
        (p_salon_id, v_uid, 'owner', 'codigo_generado', v_id,
         jsonb_build_object('scope', v_scope, 'expira_en', v_expira));

    return jsonb_build_object('ok', true, 'id', v_id, 'codigo', v_code, 'expira_en', v_expira);
end $$;

revoke all on function public.soporte_generar_codigo(uuid, text, text) from public, anon;
grant execute on function public.soporte_generar_codigo(uuid, text, text) to authenticated;

-- ── dueño: listar / revocar ────────────────────────────────────────────────
create or replace function public.soporte_mis_solicitudes(p_salon_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_uid uuid := auth.uid();
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;
    if not public.es_owner(p_salon_id) then raise exception 'sin_permisos'; end if;

    return jsonb_build_object(
        'solicitudes', coalesce((
            select jsonb_agg(jsonb_build_object(
                'id', r.id, 'motivo', r.motivo, 'scope', r.scope,
                'estado', r.estado, 'creado_en', r.created_at,
                'expira_en', r.expires_at, 'admin_motivo', r.admin_motivo
            ) order by r.created_at desc)
              from public.support_requests r
             where r.salon_id = p_salon_id
        ), '[]'::jsonb),
        'codigos', coalesce((
            select jsonb_agg(jsonb_build_object(
                'id', c.id, 'motivo', c.motivo, 'scope', c.scope,
                'creado_en', c.created_at, 'expira_en', c.expires_at,
                'usado', c.used_at is not null, 'revocado', c.revoked_at is not null
            ) order by c.created_at desc)
              from public.support_codes c
             where c.salon_id = p_salon_id
        ), '[]'::jsonb)
    );
end $$;

revoke all on function public.soporte_mis_solicitudes(uuid) from public, anon;
grant execute on function public.soporte_mis_solicitudes(uuid) to authenticated;

create or replace function public.soporte_revocar(
    p_solicitud_id uuid default null,
    p_codigo_id    uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid uuid := auth.uid();
    v_salon uuid;
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;
    if p_solicitud_id is null and p_codigo_id is null then raise exception 'sin_recurso'; end if;

    if p_solicitud_id is not null then
        select salon_id into v_salon from public.support_requests
         where id = p_solicitud_id and requested_by = v_uid;
        if v_salon is null or not public.es_owner(v_salon) then raise exception 'sin_permisos'; end if;
        update public.support_requests
           set estado = 'revocada', revoked_at = now()
         where id = p_solicitud_id and estado in ('pendiente', 'aprobada');
        insert into public.support_events (salon_id, actor_id, actor_rol, accion, support_request_id)
        values (v_salon, v_uid, 'owner', 'solicitud_revocada', p_solicitud_id);
    end if;

    if p_codigo_id is not null then
        select salon_id into v_salon from public.support_codes
         where id = p_codigo_id and owner_id = v_uid;
        if v_salon is null or not public.es_owner(v_salon) then raise exception 'sin_permisos'; end if;
        update public.support_codes
           set revoked_at = now()
         where id = p_codigo_id and used_at is null and revoked_at is null;
        insert into public.support_events (salon_id, actor_id, actor_rol, accion, support_code_id)
        values (v_salon, v_uid, 'owner', 'codigo_revocado', p_codigo_id);
    end if;

    return jsonb_build_object('ok', true);
end $$;

revoke all on function public.soporte_revocar(uuid, uuid) from public, anon;
grant execute on function public.soporte_revocar(uuid, uuid) to authenticated;

-- ── SuperAdmin: bandeja ─────────────────────────────────────────────────────
create or replace function public.soporte_pendientes()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
begin
    if not public.es_super_admin() then raise exception 'sin_permisos'; end if;

    return jsonb_build_object(
        'solicitudes', coalesce((
            select jsonb_agg(jsonb_build_object(
                'id', r.id, 'salon_id', r.salon_id, 'salon', s.nombre,
                'motivo', r.motivo, 'scope', r.scope,
                'creado_en', r.created_at, 'expira_en', r.expires_at
            ) order by r.created_at desc)
              from public.support_requests r
              join public.salones s on s.id = r.salon_id
             where r.estado = 'pendiente' and r.expires_at > now()
        ), '[]'::jsonb),
        'codigos', coalesce((
            select jsonb_agg(jsonb_build_object(
                'id', c.id, 'salon_id', c.salon_id, 'salon', s.nombre,
                'motivo', c.motivo, 'scope', c.scope,
                'creado_en', c.created_at, 'expira_en', c.expires_at
            ) order by c.created_at desc)
              from public.support_codes c
              join public.salones s on s.id = c.salon_id
             where c.used_at is null and c.revoked_at is null and c.expires_at > now()
        ), '[]'::jsonb)
    );
end $$;

revoke all on function public.soporte_pendientes() from public, anon;
grant execute on function public.soporte_pendientes() to authenticated;

-- ── SuperAdmin: aprobar/rechazar ───────────────────────────────────────────
create or replace function public.soporte_responder(
    p_solicitud_id uuid,
    p_accion       text,
    p_motivo_admin text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid    uuid := auth.uid();
    v_r      record;
    v_accion text := lower(btrim(coalesce(p_accion, '')));
    v_estado text;
    v_titulo text;
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;
    if not public.es_super_admin() then raise exception 'sin_permisos'; end if;
    if not public.soporte_motivo_valido(p_motivo_admin) then raise exception 'motivo_invalido'; end if;
    if v_accion not in ('aprobar', 'rechazar') then raise exception 'accion_invalida'; end if;

    select r.*, s.nombre as salon_nombre
      into v_r
      from public.support_requests r
      join public.salones s on s.id = r.salon_id
     where r.id = p_solicitud_id
     for update;

    if not found then raise exception 'solicitud_no_existe'; end if;
    if v_r.estado <> 'pendiente' or v_r.expires_at <= now() then
        raise exception 'solicitud_no_vigente';
    end if;

    v_estado := case when v_accion = 'aprobar' then 'aprobada' else 'rechazada' end;
    v_titulo := case when v_accion = 'aprobar' then 'Acceso de soporte aprobado' else 'Solicitud de soporte rechazada' end;

    update public.support_requests
       set estado = v_estado,
           admin_id = v_uid,
           admin_motivo = btrim(p_motivo_admin),
           responded_at = now()
     where id = v_r.id;

    insert into public.support_events
        (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
    values
        (v_r.salon_id, v_uid, 'superadmin', 'solicitud_' || v_estado, v_r.id,
         jsonb_build_object('motivo_admin', btrim(p_motivo_admin)));

    insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
    values (v_uid, v_r.salon_id, 'soporte_' || v_estado,
            jsonb_build_object('solicitud_id', v_r.id, 'motivo_admin', btrim(p_motivo_admin)));

    insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
    values (
        v_r.salon_id, null, v_titulo,
        left('Motivo del salón: ' || v_r.motivo || ' · Respuesta de soporte: ' || btrim(p_motivo_admin), 500)
    );

    return jsonb_build_object('ok', true, 'estado', v_estado);
end $$;

revoke all on function public.soporte_responder(uuid, text, text) from public, anon;
grant execute on function public.soporte_responder(uuid, text, text) to authenticated;

-- ── SuperAdmin: validar código ─────────────────────────────────────────────
create or replace function public.soporte_redimir_codigo(
    p_codigo       text,
    p_motivo_admin text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid    uuid := auth.uid();
    v_c      record;
    v_id     uuid;
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;
    if not public.es_super_admin() then raise exception 'sin_permisos'; end if;
    if not public.soporte_motivo_valido(p_motivo_admin) then raise exception 'motivo_invalido'; end if;
    if p_codigo is null or p_codigo !~ '^[0-9]{6}$' then raise exception 'codigo_invalido'; end if;

    for v_c in
        select c.*, s.nombre as salon_nombre
          from public.support_codes c
          join public.salones s on s.id = c.salon_id
         where c.used_at is null
           and c.revoked_at is null
           and c.expires_at > now()
         for update
    loop
        if extensions.crypt(p_codigo, v_c.code_hash) = v_c.code_hash then
            update public.support_codes
               set used_at = now(), used_by = v_uid
             where id = v_c.id;

            insert into public.support_requests
                (salon_id, requested_by, motivo, scope, estado, admin_id, admin_motivo, expires_at, responded_at)
            values
                (v_c.salon_id, v_c.owner_id, v_c.motivo, v_c.scope, 'aprobada', v_uid,
                 btrim(p_motivo_admin), now() + interval '15 minutes', now())
            returning id into v_id;

            insert into public.support_events
                (salon_id, actor_id, actor_rol, accion, support_code_id, support_request_id, detalle)
            values
                (v_c.salon_id, v_uid, 'superadmin', 'codigo_redimido', v_c.id, v_id,
                 jsonb_build_object('motivo_admin', btrim(p_motivo_admin)));

            insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
            values (v_uid, v_c.salon_id, 'soporte_codigo_redimido',
                    jsonb_build_object('codigo_id', v_c.id, 'solicitud_id', v_id,
                                       'motivo_admin', btrim(p_motivo_admin)));

            insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
            values (
                v_c.salon_id, null, 'Código de soporte utilizado',
                left('Se validó el código de soporte. Motivo: ' || v_c.motivo || ' · Respuesta: ' || btrim(p_motivo_admin), 500)
            );

            return jsonb_build_object('ok', true, 'solicitud_id', v_id, 'expira_en', now() + interval '15 minutes');
        end if;
    end loop;

    raise exception 'codigo_invalido';
end $$;

revoke all on function public.soporte_redimir_codigo(text, text) from public, anon;
grant execute on function public.soporte_redimir_codigo(text, text) to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Tablas:
-- select table_name from information_schema.tables
--  where table_schema = 'public'
--    and table_name in ('support_requests','support_codes','support_events');
--
-- 2) RPCs:
-- select proname from pg_proc p join pg_namespace n on n.oid=p.pronamespace
--  where n.nspname='public'
--    and proname like 'soporte_%'
--  order by 1;
--
-- 3) RLS/ACL: support_* sin SELECT directo para authenticated.
--
-- 4) Prueba:
--    · dueño sin motivo o con <10 chars → motivo_invalido;
--    · dueño genera código → código de 6 dígitos una sola vez;
--    · admin sin AAL2 → sin_permisos;
--    · admin con AAL2 + motivo → aprueba/rechaza o redime;
--    · dueño recibe notificación; soporte no ve balance.
-- ============================================================================
