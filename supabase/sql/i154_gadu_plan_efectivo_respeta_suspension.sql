-- ============================================================================
-- GADU TURNOS · I154 · Plan efectivo vs. SUSPENSIÓN del salón
--
-- P0-1: un salón suspendido por SuperAdmin (salones.activo = false) no puede
-- recuperar Pro por la caché de entitlement de GADU Control.
--
-- Cambios (mismas firmas y grants; sin tocar salones.plan_id ni cobros):
--   1) _saas_plan_efectivo: la promoción a pro/control exige v_fila.activo.
--   2) _gadu_entitlement_pro: exige salones.activo (join con salones).
--   3) gadu_es_pro: guarda explícita para salones suspendidos.
--   4) mi_entitlement_control: pro_efectivo/trial requieren salón activo
--      (la UI deja de ver Pro por una caché de Control de un suspendido).
--
-- No cambia vinculacion, TTL/consultado_en ni valid_until (van en P1-2).
-- No edita migraciones anteriores. Idempotente: CREATE OR REPLACE.
-- ============================================================================

begin;

-- Pre-check: requiere i115/i148 aplicadas.
do $$
begin
    if to_regprocedure('public._saas_plan_efectivo(uuid)') is null then
        raise exception 'Falta i148: no existe public._saas_plan_efectivo(uuid)';
    end if;
    if to_regprocedure('public._gadu_entitlement_pro(uuid)') is null then
        raise exception 'Falta i115: no existe public._gadu_entitlement_pro(uuid)';
    end if;
    if to_regprocedure('public.gadu_es_pro(uuid)') is null then
        raise exception 'Falta i115: no existe public.gadu_es_pro(uuid)';
    end if;
    if to_regprocedure('public.mi_entitlement_control()') is null then
        raise exception 'Falta i115: no existe public.mi_entitlement_control()';
    end if;
end $$;

-- 1) Plan efectivo: un suspendido no se promueve por Control.
create or replace function public._saas_plan_efectivo(p_salon uuid)
returns table (
    salon_id          uuid,
    plan_efectivo     text,
    estado            text,
    motivo            text,
    dias_restantes    integer,
    trial_hasta       timestamptz,
    vence_en          date,
    precio            numeric,
    limite_empleadas  integer
)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    -- Margen de cortesÃ­a tras un pago vencido o un trial que expirÃ³.
    c_gracia constant integer := 3;

    v_fila      public.salones%rowtype;
    v_su        public.suscripciones%rowtype;
    v_hay_su    boolean := false;
    v_su_anulada boolean := false;
    v_plan      text := 'gratis';
    v_plan_base text := 'gratis';
    v_estado    text := 'sin_datos';
    v_motivo    text := 'sin_datos';
    v_dias      integer := null;
    v_trial     timestamptz := null;
    v_vence     date := null;
    v_precio    numeric := 0;
    v_limite    integer := null;
begin
    select * into v_fila from public.salones s where s.id = p_salon;
    if not found then
        raise exception 'salon_no_existe';
    end if;

    select * into v_su from public.suscripciones su where su.salon_id = p_salon;
    v_hay_su := found;
    if v_hay_su then
        v_vence := v_su.vence_en;
        -- 'activa' es el Ãºnico estado que habilita el acceso en esa tabla.
        v_su_anulada := lower(coalesce(v_su.estado, 'activa')) <> 'activa';
    end if;
    v_trial := v_fila.trial_hasta;

    -- Â¿De dÃ³nde sale el plan guardado?
    -- admin_set_suscripcion() (I48) escribe el plan en la tabla suscripciones,
    -- mientras que el resto de la app lee salones.plan_id. Para que cambiar el
    -- plan en el panel de admin tenga efecto de verdad, manda suscripciones
    -- cuando define un plan real. 'basico' es el default legacy de I48 y no
    -- significa nada: en ese caso se usa salones.plan_id.
    if v_hay_su and lower(btrim(coalesce(v_su.plan, ''))) in ('pro', 'premium', 'gratis', 'free') then
        v_plan_base := public.saas_normalizar_plan(v_su.plan);
    else
        v_plan_base := public.saas_normalizar_plan(v_fila.plan_id);
    end if;

    if coalesce(v_fila.activo, true) = false then
        -- SalÃ³n suspendido por el super admin: sin acceso, sin importar el plan.
        v_plan := 'gratis';
        v_estado := 'suspendido';
        v_motivo := 'salon_suspendido';

    elsif v_fila.estado_suscripcion = 'active' then
        if not v_su_anulada and (v_vence is null or v_vence >= current_date) then
            v_plan := v_plan_base;
            v_estado := 'active';
            v_motivo := 'pago_vigente';
            if v_vence is not null then v_dias := v_vence - current_date; end if;
        elsif not v_su_anulada and v_vence is not null and current_date <= v_vence + c_gracia then
            v_plan := v_plan_base;
            v_estado := 'gracia';
            v_motivo := 'pago_vencido_gracia';
            v_dias := (v_vence + c_gracia) - current_date;
        else
            v_plan := 'gratis';
            v_estado := 'vencido';
            v_motivo := 'pago_vencido';
        end if;

    elsif v_fila.estado_suscripcion = 'past_due' then
        if not v_su_anulada and v_vence is not null and current_date <= v_vence + c_gracia then
            v_plan := v_plan_base;
            v_estado := 'gracia';
            v_motivo := 'pago_pendiente';
            v_dias := (v_vence + c_gracia) - current_date;
        else
            v_plan := 'gratis';
            v_estado := 'vencido';
            v_motivo := 'pago_pendiente_vencido';
        end if;

    else
        -- 'trial' (o cualquier valor inesperado: se trata como trial).
        if v_trial is not null and v_trial > now() then
            v_plan := v_plan_base;
            v_estado := 'trial';
            v_motivo := 'trial_vigente';
            v_dias := ceil(extract(epoch from (v_trial - now())) / 86400.0)::integer;
            if v_dias < 0 then v_dias := 0; end if;
        else
            v_plan := 'gratis';
            v_estado := 'trial_vencido';
            v_motivo := 'trial_vencido';
            v_dias := 0;
        end if;
    end if;

    -- â”€â”€ I146 · Pro vigente por GADU Control (entitlement_control) â”€â”€â”€â”€â”€
    -- Si el plan resuelto es 'gratis' pero gadu_es_pro dice true (Pro por Control),
    -- promovemos a 'pro' con los datos del plan Pro, sin tocar salones.plan_id.
    -- I154 · Pro por GADU Control solo si el salón está activo.
    -- Un salón suspendido nunca recupera Pro desde la caché de Control.
    if coalesce(v_fila.activo, true)
       and v_plan = 'gratis'
       and public._gadu_entitlement_pro(p_salon) then
        v_plan := 'pro';
        v_estado := 'active';
        v_motivo := 'control';
    end if;

    -- Datos comerciales del plan efectivo (precio y tope de empleadas).
    select p.precio, p.limite_empleadas
      into v_precio, v_limite
      from public.planes p
     where p.id = v_plan;

    if not found then
        -- El plan no existe en la tabla planes: se degrada a gratis.
        v_plan := 'gratis';
        select p.precio, p.limite_empleadas
          into v_precio, v_limite
          from public.planes p
         where p.id = 'gratis';
    end if;

    return query
        select p_salon, v_plan, v_estado, v_motivo, v_dias, v_trial, v_vence,
               coalesce(v_precio, 0), v_limite;
end;
$$;

comment on function public._saas_plan_efectivo(uuid) is
    'GADU Turnos I148/I154: plan efectivo por salón; el Pro de GADU Control no rescata salones suspendidos.';

-- Función interna: no invocable directo.
revoke all on function public._saas_plan_efectivo(uuid) from public, anon, authenticated;

-- 2) Helper de entitlement: exige salón activo además de flag/validez.
create or replace function public._gadu_entitlement_pro(p_salon uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select coalesce((
        select true
          from public.entitlement_control ec
          join public.salones s on s.id = ec.salon_id
         where ec.salon_id = p_salon
           and coalesce(s.activo, true)
           and ec.pro
           and (ec.valid_until is null or ec.valid_until > now())
           and public._gadu_control_habilitado()
    ), false);
$$;

comment on function public._gadu_entitlement_pro(uuid) is
    'GADU Turnos I115/I154: Pro vigente según la caché de Control; exige salón activo y flag encendido.';

revoke all on function public._gadu_entitlement_pro(uuid) from public, anon, authenticated;

-- 3) gadu_es_pro: guarda explícita de salón activo antes de evaluar fuentes.
create or replace function public.gadu_es_pro(p_salon uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_local boolean := false;
begin
    -- I154 · salón suspendido: nunca Pro, ni local ni por Control.
    if exists (
        select 1
          from public.salones s
         where s.id = p_salon
           and s.activo is false
    ) then
        return false;
    end if;

    select coalesce(e.plan_efectivo <> 'gratis', false)
      into v_local
      from public._saas_plan_efectivo(p_salon) e;

    if coalesce(v_local, false) then
        return true;
    end if;

    return public._gadu_entitlement_pro(p_salon);
end;
$$;

comment on function public.gadu_es_pro(uuid) is
    'GADU Turnos I113/I115/I154: Pro del plan efectivo local o del entitlement de Control; suspendido nunca es Pro.';

revoke all on function public.gadu_es_pro(uuid) from public, anon, authenticated;

-- 4) RPC de lectura del entitlement para la app (mismo jsonb).
create or replace function public.mi_entitlement_control()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_salon      uuid;
    v_activo     boolean := false;
    v_habilitado boolean;
    v_fila       public.entitlement_control%rowtype;
    v_vigente    boolean := false;
    v_dias       integer;
begin
    if auth.uid() is null then
        return jsonb_build_object('ok', false, 'motivo', 'sin_sesion');
    end if;

    -- Misma prioridad que mi_plan_efectivo(): owner activa primero.
    select m.salon_id
      into v_salon
      from public.miembros_salon m
     where m.user_id = auth.uid()
       and coalesce(m.activo, true)
     order by (m.rol = 'owner') desc, m.creado_en asc
     limit 1;

    if v_salon is null then
        return jsonb_build_object('ok', false, 'motivo', 'sin_salon');
    end if;

    -- I154 · si el salón está suspendido no hay Pro efectivo de Control.
    select coalesce(s.activo, true)
      into v_activo
      from public.salones s
     where s.id = v_salon;

    v_habilitado := public._gadu_control_habilitado();

    select * into v_fila
      from public.entitlement_control ec
     where ec.salon_id = v_salon;

    if not found then
        return jsonb_build_object(
            'ok', true,
            'habilitado', v_habilitado,
            'vinculado', false,
            'pro', false,
            'pro_efectivo', false,
            'plan', null,
            'trial', false,
            'source', null,
            'valid_until', null,
            'trial_hasta', null,
            'dias_restantes', null,
            'vinculacion', 'sin_datos',
            'error', null,
            'consultado_en', null,
            'stale', true,
            'ttl_segundos', 600
        );
    end if;

    v_vigente := coalesce(v_activo, false)
        and coalesce(v_fila.pro, false)
        and (v_fila.valid_until is null or v_fila.valid_until > now())
        and v_habilitado;

    if v_fila.valid_until is null then
        v_dias := null;
    else
        v_dias := greatest(
            0,
            ceil(extract(epoch from (v_fila.valid_until - now())) / 86400.0)::integer
        );
    end if;

    return jsonb_build_object(
        'ok', true,
        'habilitado', v_habilitado,
        'vinculado', v_fila.vinculacion = 'ok',
        'pro', coalesce(v_fila.pro, false),
        'pro_efectivo', v_vigente,
        'plan', v_fila.plan,
        'trial', (coalesce(v_fila.trial, false) and v_vigente),
        'source', v_fila.source,
        'valid_until', v_fila.valid_until,
        'trial_hasta', v_fila.trial_hasta,
        'dias_restantes', v_dias,
        'vinculacion', v_fila.vinculacion,
        'error', v_fila.error,
        'consultado_en', v_fila.consultado_en,
        'stale', v_fila.consultado_en < (now() - interval '10 minutes'),
        'ttl_segundos', 600
    );
end;
$$;

comment on function public.mi_entitlement_control() is
    'GADU Turnos I115/I154: entitlement de Control cacheado para el salón del que llama; pro_efectivo exige salón activo.';

revoke all on function public.mi_entitlement_control() from public, anon;
grant execute on function public.mi_entitlement_control() to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- Con un salón suspendido que tenga entitlement_control.pro = true vigente:
--   select * from public._saas_plan_efectivo('<uuid>');  -- gratis / suspendido
--   select public._gadu_entitlement_pro('<uuid>');       -- false
--   select public.gadu_es_pro('<uuid>');                  -- false
--   select * from public.mi_entitlement_control();        -- pro_efectivo = false (sesión de la dueña)
-- ============================================================================
