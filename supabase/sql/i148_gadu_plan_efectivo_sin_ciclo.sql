-- ============================================================================
-- GADU TURNOS · I148 · Romper recursión entre _saas_plan_efectivo y gadu_es_pro
--
-- PROBLEMA
--   i146 hizo que `_saas_plan_efectivo()` llamara a `public.gadu_es_pro`.
--   Pero `gadu_es_pro` (i115) llama a `_saas_plan_efectivo(p_salon)`.
--   Resultado: para cualquier salón cuyo plan local resuelva "gratis"
--   (Gratis real, trial vencido, vencido, suspendido), ambas funciones
--   entran en recursión infinita hasta `stack depth limit exceeded`.
--   Eso rompe `mi_plan_efectivo()`, `gadu_reserva_disponibilidad()`,
--   `gadu_reserva_salon()` y el trigger `validar_plan_miembro()`.
--
-- SOLUCIÓN
--   En `_saas_plan_efectivo()`, reemplazar la llamada a `gadu_es_pro` por
--   `public._gadu_entitlement_pro(p_salon)` — helper de i115 que solo lee
--   `entitlement_control` (y el flag) y NO vuelve a `_saas_plan_efectivo`.
--   `gadu_es_pro` sigue funcionando como wrapper (local o Control).
--
-- No destructivo; CREATE OR REPLACE de la misma firma/columnas/retorno.
-- No toca `salones.plan_id`, `gadu_es_pro`, ni las migraciones anteriores.
-- Idempotente: se puede correr varias veces.
-- ============================================================================

begin;

-- Pre-check: requiere i115.
do $$
begin
    if to_regprocedure('public._gadu_entitlement_pro(uuid)') is null then
        raise exception 'Falta i115: no existe public._gadu_entitlement_pro(uuid)';
    end if;
end $$;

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
    if v_plan = 'gratis' and public._gadu_entitlement_pro(p_salon) then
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
    'GADU Turnos I146/I148: plan efectivo por salón; incluye Pro vigente de GADU Control sin recursión con gadu_es_pro.';

-- Función interna: no invocable directo.
revoke all on function public._saas_plan_efectivo(uuid) from public, anon, authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) No debe existir ciclo:
-- select p.proname,
--        (p.prosrc ~* 'gadu_es_pro') as llama_gadu_es_pro
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--  where n.nspname = 'public' and p.proname in ('_saas_plan_efectivo','gadu_es_pro');
--    Esperado: `_saas_plan_efectivo` → false; `gadu_es_pro` → true (su wrapper).
--
-- 2) Plan efectivo de un salón en Gratis real (con i146 aplicada):
-- select * from public._saas_plan_efectivo('UUID-SALON');
--    Esperado: plan_efectivo = gratis (sin error de stack depth).
--
-- 3) Salón con entorno local Gratis y entitlement_control pro=true + flag encendido:
-- select * from public._saas_plan_efectivo('UUID-SALON');
--    Esperado: plan_efectivo = pro, motivo = control, limite_empleadas = del plan pro.
--    select public.gadu_es_pro('UUID-SALON'); → true.
--
-- 4) `gadu_reserva_disponibilidad(...)` y `mi_plan_efectivo()` ya no lanzan
--    stack depth exceeded para salones en plan Gratis.
