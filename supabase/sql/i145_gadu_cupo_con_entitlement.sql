-- ============================================================================
-- GADU TURNOS · I145 · Cupo de staff con entitlement de GADU Control
--
-- PROBLEMA
--   El trigger `validar_plan_miembro()` (i56) resuelve el cupo con
--   `_saas_plan_efectivo()`, que NO contempla el Pro vigente otorgado
--   exclusivamente por GADU Control (cacheado en `entitlement_control`).
--   Un salón que es Pro SOLO por Control (plan local = "gratis") seguía
--   limitado a 1 persona y el alta de staff fallaba con `limite_plan:1`.
--
-- SOLUCIÓN
--   En `validar_plan_miembro()`: tras obtener `v_limite` de
--   `_saas_plan_efectivo(new.salon_id)`, si el plan efectivo es "gratis"
--   PERO `public.gadu_es_pro(new.salon_id)` devuelve true (Pro vigente por
--   Control), se busca el `limite_empleadas` del plan "pro" en `public.planes`
--   y se usa ese límite (o null = sin tope).
--
-- No destructivo: no hay DROP TABLE, DROP COLUMN, DELETE ni TRUNCATE.
-- Solo se reemplaza la función `validar_plan_miembro()`.
-- Mantiene firma, SECURITY DEFINER, SET search_path = public y grants.
-- Idempotente: se puede correr varias veces.
-- ============================================================================

begin;

-- ============================================================================
-- 0 · PRE-CHECK
-- ============================================================================

do $$
begin
    if to_regprocedure('public._saas_plan_efectivo(uuid)') is null then
        raise exception 'Falta i55_saas.sql: no existe public._saas_plan_efectivo(uuid)';
    end if;
    if to_regprocedure('public.gadu_es_pro(uuid)') is null then
        raise exception 'Falta i115: no existe public.gadu_es_pro(uuid)';
    end if;
end $$;

-- ============================================================================
-- 1 · FUNCIÓN validar_plan_miembro (cuerpo completo)
-- ============================================================================

create or replace function public.validar_plan_miembro()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
    v_limite  integer;
    v_activos integer;
    v_plan    text;
begin
    -- DELETE: no permitir quedarse sin dueña
    if tg_op = 'DELETE' then
        if auth.uid() is not null
           and not public.es_super_admin()
           and old.rol = 'owner'
           and not exists (
               select 1 from public.miembros_salon m
                where m.salon_id = old.salon_id and m.rol = 'owner'
                  and m.id is distinct from old.id
           ) then
            raise exception 'owner_requerido';
        end if;
        return old;
    end if;

    -- Service role / SQL editor / SuperAdmin: sin restricciones
    if auth.uid() is null or public.es_super_admin() then
        return new;
    end if;

    -- No mover un miembro de salón ni cambiarle el user_id.
    -- (OLD solo se toca dentro de un IF de UPDATE: en INSERT no está asignado.)
    if tg_op = 'UPDATE' then
        if new.salon_id is distinct from old.salon_id
           or new.user_id is distinct from old.user_id then
            raise exception 'miembro_inmutable';
        end if;
    end if;

    -- Solo la dueña del salón invita/edita (defensa en profundidad)
    if not exists (
        select 1 from public.miembros_salon m
         where m.salon_id = new.salon_id and m.user_id = auth.uid()
           and m.rol = 'owner' and m.activo
    ) then
        -- bootstrap: primer owner creado por crear_salon_inicial
        if not (
            tg_op = 'INSERT'
            and not exists (select 1 from public.miembros_salon m where m.salon_id = new.salon_id)
            and new.user_id = auth.uid()
            and new.rol = 'owner'
        ) then
            raise exception 'solo_owner';
        end if;
    end if;

    -- Sin co-dueñas
    if new.rol = 'owner' and exists (
        select 1 from public.miembros_salon m
         where m.salon_id = new.salon_id and m.rol = 'owner'
           and m.id is distinct from new.id
    ) then
        raise exception 'owner_unico';
    end if;

    -- No degradar a la última dueña
    if tg_op = 'UPDATE' then
        if old.rol = 'owner' and new.rol <> 'owner'
           and not exists (
               select 1 from public.miembros_salon m
                where m.salon_id = old.salon_id and m.rol = 'owner'
                  and m.id is distinct from old.id
           ) then
            raise exception 'owner_requerido';
        end if;
    end if;

    if new.activo is false then
        return new;
    end if;

    -- Si la fila ya estaba activa, el cupo no cambia: permitir editar
    -- email/rol sin bloquear a salones en gracia por downgrade.
    if tg_op = 'UPDATE' then
        if old.activo is true then
            return new;
        end if;
    end if;

    -- â”€â”€ I56/I145 · LÍMITE SEGÚN PLAN EFECTIVO (+ Pro de Control) â”€â”€â”€â”€â”€â”€
    -- 1) Obtener límite del plan efectivo local (incluye trial/gracia/vencido).
    select e.plan_efectivo, e.limite_empleadas
      into v_plan, v_limite
      from public._saas_plan_efectivo(new.salon_id) e;

    -- 2) Si el plan efectivo es Gratis pero hay Pro vigente por GADU Control,
    --    usar el límite del plan Pro (que puede ser null = sin tope).
    if coalesce(v_plan, 'gratis') = 'gratis'
       and public.gadu_es_pro(new.salon_id) then
        select p.limite_empleadas
          into v_limite
          from public.planes p
         where p.id = 'pro';
    end if;

    if v_limite is null then
        return new;
    end if;

    select count(*) into v_activos
      from public.miembros_salon m
     where m.salon_id = new.salon_id and m.activo
       and m.id is distinct from new.id;

    if v_activos >= v_limite then
        raise exception 'limite_plan:%', v_limite using errcode = 'P0002';
    end if;

    return new;
end $$;

comment on function public.validar_plan_miembro() is
    'GADU Turnos I145: cupo de miembros por plan efectivo; incluye Pro vigente de GADU Control.';

-- ============================================================================
-- 2 · EL TRIGGER (por si se perdió)
-- ============================================================================

drop trigger if exists trg_validar_plan_miembro on public.miembros_salon;
create trigger trg_validar_plan_miembro
before insert or update or delete on public.miembros_salon
for each row execute function public.validar_plan_miembro();

-- ============================================================================
-- 3 · GRANTS (idempotentes)
-- ============================================================================

revoke all on function public.validar_plan_miembro() from public, anon, authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, ejecutar después del commit)
-- ============================================================================
-- 1) La función quedó apuntando al plan efectivo + Control:
-- select prosrc from pg_proc
--  where proname = 'validar_plan_miembro'
--    and pronamespace = 'public'::regnamespace;
--    Debe contener `_saas_plan_efectivo` y `gadu_es_pro`.
--    No debe contener `select s.plan_id into v_plan`.
--
-- 2) Plan efectivo de un salón cualquiera:
-- select * from public.admin_saas_plan('PEGA-AQUI-EL-UUID-DEL-SALON');
--
-- 3) Prueba end-to-end (con un salón en trial Pro o Pro por Control):
--    a) el plan efectivo debe decir pro / limite 3
--    b) insertar 2 miembros staff: permitido
--    c) el tercero: ERROR 'limite_plan:3'
--
-- 4) Prueba del caso vencido + Control Pro:
--    a) salon con plan_id = 'gratis' + entitlement_control pro + valid_until futuro
--    b) select * from public._saas_plan_efectivo('...') → plan_efectivo gratis, limite 1
--    c) select public.gadu_es_pro('...') → true
--    d) insertar segundo staff: permitido (usa límite del plan pro)
--    e) IMPORTANTE: los miembros YA activos no se expulsan; solo se bloquean
--       altas nuevas.
