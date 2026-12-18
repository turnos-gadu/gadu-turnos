-- ============================================================================
-- GADU TURNOS · I146 · Plan efectivo con entitlement de GADU Control
--
-- PROBLEMA
--   `_saas_plan_efectivo()` (i55) resuelve el plan según suscripción local,
--   trial, gracia y vencimiento, PERO no contempla el Pro vigente otorgado
--   exclusivamente por GADU Control (cacheado en `entitlement_control` y
--   consultado via `public.gadu_es_pro()`).
--
--   Un salón que es Pro SOLO por Control (plan local = "gratis") aparecía como
--   "gratis" en `mi_plan_efectivo()`, `admin_salones_plan_efectivo()` y la UI,
--   con límite 1 y sin beneficios Pro, aunque `gadu_es_pro()` devolviera true.
--
-- SOLUCIÓN
--   En `_saas_plan_efectivo()`: tras resolver `v_plan` según reglas locales
--   (suscripción, trial, gracia, vencido), si `v_plan = 'gratis'` PERO
--   `public.gadu_es_pro(p_salon)` es true, entonces:
--     · `v_plan := 'pro'`
--     · `v_estado := 'active'` (o mantener 'active'/'trial' si corresponde)
--     · `v_motivo := 'control'`
--     · Buscar `precio` y `limite_empleadas` del plan 'pro' en `public.planes`.
--
-- No destructivo: no hay DROP TABLE, DROP COLUMN, DELETE ni TRUNCATE.
-- Solo se reemplaza `_saas_plan_efectivo()` y se re-emiten grants.
-- Idempotente: se puede correr varias veces.
-- ============================================================================

begin;

-- ============================================================================
-- 0 · PRE-CHECK
-- ============================================================================

do $$
begin
    if to_regprocedure('public.gadu_es_pro(uuid)') is null then
        raise exception 'Falta i115: no existe public.gadu_es_pro(uuid)';
    end if;
end $$;

-- ============================================================================
-- 1 · _saas_plan_efectivo (cuerpo completo, idempotente)
-- ============================================================================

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
    -- Si el plan resuelto es 'gratis' pero gadu_es_pro() dice true (Pro por Control),
    -- promovemos a 'pro' con los datos del plan Pro, sin tocar salones.plan_id.
    if v_plan = 'gratis' and public.gadu_es_pro(p_salon) then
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
    'GADU Turnos I146: plan efectivo por salÃ³n; incluye Pro vigente de GADU Control.';

-- Nadie de afuera puede invocarlo: solo las RPCs de abajo (mismo owner).
revoke all on function public._saas_plan_efectivo(uuid) from public, anon, authenticated;

-- ============================================================================
-- 2 · GRANTS (idempotentes, las RPCs pÃºblicas ya tienen sus grants)
-- ============================================================================

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÃ“N (solo lectura, ejecutar despuÃ©s del commit)
-- ============================================================================
-- 1) La funciÃ³n quedÃ³ con la promociÃ³n a Pro por Control:
-- select prosrc from pg_proc
--  where proname = '_saas_plan_efectivo'
--    and pronamespace = 'public'::regnamespace;
--    Debe contener `gadu_es_pro(p_salon)` y `v_motivo := 'control'`.
--    No debe contener `select s.plan_id` directo.
--
-- 2) Plan efectivo de un salÃ³n cualquiera:
-- select * from public.admin_saas_plan('PEGA-AQUI-EL-UUID-DEL-SALON');
--    Debe reflejar pro/active/control si el salÃ³n tiene Pro por Control.
--
-- 3) Prueba end-to-end:
--    a) SalÃ³n con plan_id = 'gratis' + entitlement_control (pro, valid_until futuro)
--    b) select * from public._saas_plan_efectivo('...')
--       â†’ plan_efectivo = 'pro', estado = 'active', motivo = 'control',
--         limite_empleadas = 3 (o el del plan Pro), precio = precio Pro.
--    c) select public.mi_plan_efectivo() (con sesiÃ³n de miembro del salÃ³n)
--       â†’ igual.
--    d) select * from public.admin_salones_plan_efectivo() (superadmin)
--       â†’ entitlement_plan = 'pro', plan_efectivo = 'pro', pro = true.
