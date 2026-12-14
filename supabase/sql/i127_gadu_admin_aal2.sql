-- ============================================================================
-- GADU TURNOS · I127 · P0 seguridad: AAL2 obligatorio para SuperAdmin
--
-- Problema:
--   `es_super_admin()` solo verificaba la fila en `super_admins`. Un token
--   AAL1 (email/contraseña, sin 2FA) podía llamar directo a las RPCs admin_*.
--
-- Cambio:
--   · crea `es_super_admin_aal2()` = superadmin + claim `aal = 'aal2'`;
--   · `es_super_admin()` pasa a delegar en esa función.
--
-- Efecto:
--   · todas las RPCs/políticas que usan `es_super_admin()` exigen AAL2;
--   · el panel sigue pudiendo leer la fila propia de `super_admins` para
--     mostrar el login y el desafío 2FA;
--   · no cambia roles ni datos; no toca `plan_id`, cobros ni GADU Control.
--
-- Orden: aplicar después de i126. Ejecutar completo en el SQL Editor.
-- ============================================================================

begin;

create or replace function public.es_super_admin_aal2()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select exists (
        select 1
          from public.super_admins sa
         where sa.user_id = auth.uid()
    )
    and lower(coalesce(auth.jwt() ->> 'aal', '')) = 'aal2';
$$;

comment on function public.es_super_admin_aal2() is
    'GADU Turnos I127: SuperAdmin con segundo factor verificado (AAL2). Fail-closed si falta el claim aal.';

revoke all on function public.es_super_admin_aal2() from public, anon;
grant execute on function public.es_super_admin_aal2() to authenticated;

create or replace function public.es_super_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
    select public.es_super_admin_aal2();
$$;

comment on function public.es_super_admin() is
    'GADU Turnos I48/I127: SuperAdmin con AAL2. Un token AAL1 ya no puede ejecutar RPCs admin.';

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Funciones:
-- select p.proname,
--        pg_get_function_result(p.oid) as retorno,
--        p.prosecdef as security_definer,
--        position('aal2' in p.prosrc) > 0 as exige_aal2
--   from pg_proc p
--   join pg_namespace n on n.oid = p.pronamespace
--  where n.nspname = 'public'
--    and p.proname in ('es_super_admin','es_super_admin_aal2')
--  order by p.proname;
-- esperado: boolean | true | true en ambas.
--
-- 2) Prueba con un token AAL1 de un superadmin:
--    · las RPCs admin_* deben devolver sin_permisos / conjunto vacío;
--    · las RLS de superadmin no deben exponer filas.
--
-- 3) Prueba con una sesión AAL2:
--    · el panel debe cargar y las RPCs admin_* deben funcionar como antes.
--
-- 4) Nota de provisioning:
--    · un nuevo SuperAdmin debe recibir su factor MFA por un canal
--      administrativo/out-of-band; el panel ya no enrola desde AAL1.
-- ============================================================================
