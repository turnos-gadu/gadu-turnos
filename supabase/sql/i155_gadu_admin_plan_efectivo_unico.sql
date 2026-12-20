-- ============================================================================
-- GADU TURNOS · I155 · SuperAdmin: un solo plan efectivo
--
-- P0-1: `admin_salones_plan_efectivo()` deja de resolver el plan por su
-- cuenta (i119) y delega en `_saas_plan_efectivo(s.id)`, la misma fuente que
-- usan `mi_plan_efectivo()`, `gadu_es_pro()` y la app.
--
-- Así el panel respeta:
--   · salones.activo = false (suspendido → freemium, pro=false);
--   · el kill-switch control_entitlement_habilitado;
--   · trial/gracia/suscripciones/fundador según la política vigente.
--
-- Conserva exactamente firma, columnas, orden de columnas, gate superadmin,
-- grants y solo lectura. No toca admin.html (su drawer queda para otro tramo).
-- No edita i119/i146/i148. Idempotente: CREATE OR REPLACE.
-- ============================================================================

begin;

-- Pre-check: requiere i148 (helper del plan) e i154 (helper de entitlement con activo).
do $$
begin
    if to_regprocedure('public._saas_plan_efectivo(uuid)') is null then
        raise exception 'Falta i148: no existe public._saas_plan_efectivo(uuid)';
    end if;
    if to_regprocedure('public._gadu_entitlement_pro(uuid)') is null then
        raise exception 'Falta i115: no existe public._gadu_entitlement_pro(uuid)';
    end if;
    if to_regprocedure('public.es_super_admin()') is null then
        raise exception 'Falta la función public.es_super_admin()';
    end if;
end $$;

create or replace function public.admin_salones_plan_efectivo()
returns table (
    salon_id uuid,
    plan_local text,
    es_fundador boolean,
    entitlement_plan text,
    entitlement_pro boolean,
    entitlement_valid_until timestamptz,
    entitlement_consultado_en timestamptz,
    source text,
    plan_efectivo text,
    pro boolean
)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
    if not public.es_super_admin() then
        return;
    end if;

    return query
    select s.id,
           s.plan_id,
           coalesce(s.es_fundador, false),
           e.plan,
           public._gadu_entitlement_pro(s.id),
           e.valid_until,
           e.consultado_en,
           case
               when pe.plan_efectivo = 'gratis' then 'freemium'
               when coalesce(s.es_fundador, false) then 'founder'
               when pe.motivo = 'control' then 'control'
               else 'paid'
           end,
           case
               when pe.plan_efectivo = 'gratis' then 'freemium'
               when coalesce(s.es_fundador, false) then 'founder'
               else 'pro'
           end,
           (pe.plan_efectivo <> 'gratis')
      from public.salones s
      cross join lateral public._saas_plan_efectivo(s.id) pe
      left join public.entitlement_control e on e.salon_id = s.id
     order by s.creado_en, s.id;
end;
$$;

comment on function public.admin_salones_plan_efectivo() is
    'GADU Turnos I119/I155: plan efectivo por salón derivado de _saas_plan_efectivo; solo lectura y solo superadmin.';

revoke all on function public.admin_salones_plan_efectivo() from public, anon;
grant execute on function public.admin_salones_plan_efectivo() to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- Como superadmin:
--   select * from public.admin_salones_plan_efectivo() limit 5;
-- Para un salón suspendido:
--   pro debe ser false, plan_efectivo 'freemium' y source 'freemium'.
-- Para un salón activo con Pro por Control:
--   pro true, plan_efectivo 'pro' y source 'control'.
-- Como cuenta sin rol superadmin: 0 filas.
-- ============================================================================
