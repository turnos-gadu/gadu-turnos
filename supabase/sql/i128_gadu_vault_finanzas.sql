-- ============================================================================
-- GADU TURNOS · I128 · Bóveda de Finanzas con PIN de 4 dígitos
--
-- Objetivo:
--   · step-up local para abrir Finanzas (owner del salón);
--   · PIN de 4 dígitos hasheado en servidor (nunca texto plano);
--   · 5 intentos fallidos / bloqueo 15 min;
--   · sesión de bóveda atada a la sesión de Supabase y con vencimiento;
--   · RLS de gastos/deudas/pagos_deudas exige bóveda activa.
--
-- Seguridad:
--   · tablas sin SELECT directo para authenticated; solo RPC security definer;
--   · helper vault_finanzas_activa(p_salon_id) filtra auth.uid() + owner + sesión;
--   · no hay PIN, hash ni token en localStorage;
--   · el PIN no cifra los datos: es un control de acceso (step-up).
--
-- Orden: aplicar después de i127. Requiere pgcrypto en extensions.
-- ============================================================================

begin;

create table if not exists public.vault_finanzas_config (
    user_id          uuid not null references auth.users(id) on delete cascade,
    salon_id         uuid not null references public.salones(id) on delete cascade,
    pin_hash         text not null,
    failed_attempts  integer not null default 0,
    locked_until     timestamptz,
    created_at       timestamptz not null default now(),
    updated_at       timestamptz not null default now(),
    primary key (user_id, salon_id)
);

create table if not exists public.vault_finanzas_sessions (
    id               uuid primary key default gen_random_uuid(),
    user_id          uuid not null references auth.users(id) on delete cascade,
    salon_id         uuid not null references public.salones(id) on delete cascade,
    auth_session_id  text not null,
    expires_at       timestamptz not null,
    created_at       timestamptz not null default now(),
    unique (user_id, salon_id, auth_session_id)
);

create index if not exists vault_finanzas_sessions_expira_idx
    on public.vault_finanzas_sessions (expires_at);

alter table public.vault_finanzas_config enable row level security;
alter table public.vault_finanzas_sessions enable row level security;

-- Sin acceso directo: todo pasa por RPC security definer.
revoke all on public.vault_finanzas_config from public, anon, authenticated;
revoke all on public.vault_finanzas_sessions from public, anon, authenticated;

-- ── Estado ──────────────────────────────────────────────────────────────────
create or replace function public.vault_estado(p_salon_id uuid)
returns table (
    configurada boolean,
    activa      boolean,
    expira_en   timestamptz,
    bloqueada   boolean
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_uid     uuid := auth.uid();
    v_session text := nullif(auth.jwt() ->> 'session_id', '');
begin
    if v_uid is null then
        raise exception 'sin_sesion';
    end if;
    if not public.es_owner(p_salon_id) then
        raise exception 'sin_permisos';
    end if;

    return query
    select
        exists (
            select 1 from public.vault_finanzas_config c
             where c.user_id = v_uid and c.salon_id = p_salon_id
        ),
        coalesce((
            select s.expires_at > now()
              from public.vault_finanzas_sessions s
             where s.user_id = v_uid
               and s.salon_id = p_salon_id
               and s.auth_session_id = v_session
               and s.expires_at > now()
             limit 1
        ), false),
        (
            select s.expires_at
              from public.vault_finanzas_sessions s
             where s.user_id = v_uid
               and s.salon_id = p_salon_id
               and s.auth_session_id = v_session
               and s.expires_at > now()
             limit 1
        ),
        coalesce((
            select c.locked_until > now()
              from public.vault_finanzas_config c
             where c.user_id = v_uid and c.salon_id = p_salon_id
             limit 1
        ), false);
end $$;

comment on function public.vault_estado(uuid) is
    'GADU Turnos I128: estado de la bóveda de finanzas sin exponer PIN/hash.';

revoke all on function public.vault_estado(uuid) from public, anon;
grant execute on function public.vault_estado(uuid) to authenticated;

-- ── Configurar / cambiar PIN ────────────────────────────────────────────────
create or replace function public.vault_configurar_pin(
    p_salon_id uuid,
    p_pin      text,
    p_pin_actual text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid     uuid := auth.uid();
    v_session text := nullif(auth.jwt() ->> 'session_id', '');
    v_cfg     record;
begin
    if v_uid is null or v_session is null then
        raise exception 'sin_sesion';
    end if;
    if not public.es_owner(p_salon_id) then
        raise exception 'sin_permisos';
    end if;
    if p_pin is null or p_pin !~ '^[0-9]{4}$' then
        raise exception 'pin_invalido_formato';
    end if;

    select * into v_cfg
      from public.vault_finanzas_config c
     where c.user_id = v_uid and c.salon_id = p_salon_id
     for update;

    if found then
        if v_cfg.locked_until is not null and v_cfg.locked_until > now() then
            raise exception 'vault_bloqueada';
        end if;
        -- Cambiar el PIN exige una bóveda ya desbloqueada. Así no se puede
        -- usar esta RPC para saltarse el lockout de vault_desbloquear_pin.
        if not public.vault_finanzas_activa(p_salon_id) then
            raise exception 'vault_bloqueada';
        end if;
        if p_pin_actual is null
           or extensions.crypt(p_pin_actual, v_cfg.pin_hash) <> v_cfg.pin_hash then
            raise exception 'pin_actual_invalido';
        end if;
        update public.vault_finanzas_config
           set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf', 12)),
               failed_attempts = 0,
               locked_until = null,
               updated_at = now()
         where user_id = v_uid and salon_id = p_salon_id;
    else
        insert into public.vault_finanzas_config
            (user_id, salon_id, pin_hash)
        values
            (v_uid, p_salon_id, extensions.crypt(p_pin, extensions.gen_salt('bf', 12)));
    end if;

    -- Cambiar/crear PIN cierra cualquier bóveda abierta.
    delete from public.vault_finanzas_sessions
     where user_id = v_uid and salon_id = p_salon_id;

    return jsonb_build_object('ok', true);
end $$;

comment on function public.vault_configurar_pin(uuid, text, text) is
    'GADU Turnos I128: crea/cambia PIN de 4 dígitos con bcrypt; requiere PIN actual si ya existe.';

revoke all on function public.vault_configurar_pin(uuid, text, text) from public, anon;
grant execute on function public.vault_configurar_pin(uuid, text, text) to authenticated;

-- ── Desbloquear PIN ─────────────────────────────────────────────────────────
create or replace function public.vault_desbloquear_pin(p_salon_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid      uuid := auth.uid();
    v_session  text := nullif(auth.jwt() ->> 'session_id', '');
    v_cfg      record;
    v_intentos integer;
    v_expira   timestamptz;
begin
    if v_uid is null or v_session is null then
        raise exception 'sin_sesion';
    end if;
    if not public.es_owner(p_salon_id) then
        raise exception 'sin_permisos';
    end if;
    if p_pin is null or p_pin !~ '^[0-9]{4}$' then
        raise exception 'pin_invalido';
    end if;

    select * into v_cfg
      from public.vault_finanzas_config c
     where c.user_id = v_uid and c.salon_id = p_salon_id
     for update;

    if not found then
        raise exception 'vault_no_configurada';
    end if;
    if v_cfg.locked_until is not null and v_cfg.locked_until > now() then
        raise exception 'vault_bloqueada';
    end if;

    if extensions.crypt(p_pin, v_cfg.pin_hash) <> v_cfg.pin_hash then
        v_intentos := coalesce(v_cfg.failed_attempts, 0) + 1;
        if v_intentos >= 5 then
            update public.vault_finanzas_config
               set failed_attempts = 0,
                   locked_until = now() + interval '15 minutes',
                   updated_at = now()
             where user_id = v_uid and salon_id = p_salon_id;
            raise exception 'vault_bloqueada';
        else
            update public.vault_finanzas_config
               set failed_attempts = v_intentos,
                   updated_at = now()
             where user_id = v_uid and salon_id = p_salon_id;
            raise exception 'pin_invalido';
        end if;
    end if;

    update public.vault_finanzas_config
       set failed_attempts = 0,
           locked_until = null,
           updated_at = now()
     where user_id = v_uid and salon_id = p_salon_id;

    v_expira := now() + interval '5 minutes';

    insert into public.vault_finanzas_sessions
        (user_id, salon_id, auth_session_id, expires_at)
    values
        (v_uid, p_salon_id, v_session, v_expira)
    on conflict (user_id, salon_id, auth_session_id)
    do update set expires_at = excluded.expires_at;

    return jsonb_build_object('ok', true, 'expira_en', v_expira);
end $$;

comment on function public.vault_desbloquear_pin(uuid, text) is
    'GADU Turnos I128: valida PIN; 5 intentos fallidos bloquean 15 min. Sesión de bóveda 5 min atada al session_id.';

revoke all on function public.vault_desbloquear_pin(uuid, text) from public, anon;
grant execute on function public.vault_desbloquear_pin(uuid, text) to authenticated;

-- ── Bloquear ────────────────────────────────────────────────────────────────
create or replace function public.vault_bloquear(p_salon_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid     uuid := auth.uid();
    v_session text := nullif(auth.jwt() ->> 'session_id', '');
begin
    if v_uid is null then
        raise exception 'sin_sesion';
    end if;
    delete from public.vault_finanzas_sessions
     where user_id = v_uid
       and salon_id = p_salon_id
       and auth_session_id = v_session;
end $$;

revoke all on function public.vault_bloquear(uuid) from public, anon;
grant execute on function public.vault_bloquear(uuid) to authenticated;

-- ── Helper de RLS ───────────────────────────────────────────────────────────
create or replace function public.vault_finanzas_activa(p_salon_id uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select coalesce((
        select s.expires_at > now()
          from public.vault_finanzas_sessions s
         where s.user_id = auth.uid()
           and s.salon_id = p_salon_id
           and s.auth_session_id = nullif(auth.jwt() ->> 'session_id', '')
           and s.expires_at > now()
         limit 1
    ), false)
    and public.es_owner(p_salon_id);
$$;

revoke all on function public.vault_finanzas_activa(uuid) from public, anon;
grant execute on function public.vault_finanzas_activa(uuid) to authenticated;

-- ── RLS de finanzas ─────────────────────────────────────────────────────────
drop policy if exists gastos_salon on public.gastos;
create policy gastos_salon on public.gastos
    for all to authenticated
    using (public.es_owner(salon_id) and public.vault_finanzas_activa(salon_id))
    with check (public.es_owner(salon_id) and public.vault_finanzas_activa(salon_id));

drop policy if exists deudas_salon on public.deudas;
create policy deudas_salon on public.deudas
    for all to authenticated
    using (public.es_owner(salon_id) and public.vault_finanzas_activa(salon_id))
    with check (public.es_owner(salon_id) and public.vault_finanzas_activa(salon_id));

drop policy if exists pagos_salon on public.pagos_deudas;
create policy pagos_salon on public.pagos_deudas
    for all to authenticated
    using (public.es_owner(salon_id) and public.vault_finanzas_activa(salon_id))
    with check (public.es_owner(salon_id) and public.vault_finanzas_activa(salon_id));

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Estructuras:
-- select table_name from information_schema.tables
--  where table_schema = 'public'
--    and table_name in ('vault_finanzas_config','vault_finanzas_sessions');
--
-- 2) Funciones:
-- select proname, pg_get_function_identity_arguments(oid) as args
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--  where n.nspname = 'public'
--    and proname in ('vault_estado','vault_configurar_pin','vault_desbloquear_pin',
--                    'vault_bloquear','vault_finanzas_activa')
--  order by 1;
--
-- 3) Policies:
-- select policyname, qual from pg_policies
--  where schemaname = 'public'
--    and tablename in ('gastos','deudas','pagos_deudas')
--    and policyname in ('gastos_salon','deudas_salon','pagos_salon');
-- esperado: qual incluye vault_finanzas_activa.
--
-- 4) Prueba funcional (entorno de prueba):
--    · owner sin PIN → vault_estado.configurada=false;
--    · configurar PIN de 4 dígitos → no se guarda texto plano;
--    · 5 PIN incorrectos → vault_bloqueada;
--    · PIN correcto → sesión 5 min;
--    · gastos/deudas/pagos sin bóveda → RLS vacía/denegada;
--    · tras bloquear → RLS vuelve a denegar.
-- ============================================================================
