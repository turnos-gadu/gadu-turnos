-- ============================================================================
-- P1-2: control_negocio_id protegido y vinculacion coherente
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1 · Redefinir protector_salones() para incluir control_negocio_id
--    (mismos triggers i50_seguridad.sql y i103_plan_fundador.sql)
-- ----------------------------------------------------------------------------

-- i50_seguridad.sql línea 286-305: agregar control_negocio_id al bloqueo
create or replace function public.proteger_salones()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
    if auth.uid() is null or public.es_super_admin() then
        return new;
    end if;
    if new.plan_id is distinct from old.plan_id
       or new.estado_suscripcion is distinct from old.estado_suscripcion
       or new.trial_hasta is distinct from old.trial_hasta
       or new.suscripcion_desde is distinct from old.suscripcion_desde
       or new.activo is distinct from old.activo
       or new.dueno_user_id is distinct from old.dueno_user_id
       or new.es_fundador is distinct from old.es_fundador
       or new.fundador_desde is distinct from old.fundador_desde
       or new.fundador_nota is distinct from old.fundador_nota
       or new.control_negocio_id is distinct from old.control_negocio_id then -- I160 · bloqueo nuevo
        raise exception 'solo_admin';
    end if;
    return new;
end $$;

-- i103_plan_fundador.sql línea 83-109: igual
create or replace function public.proteger_salones()
returns trigger
language plpgsql
security definer
set search_path = public
as $i103_proteger$
begin
    if auth.uid() is null or public.es_super_admin() then
        return new;
    end if;

    if new.plan_id is distinct from old.plan_id
       or new.estado_suscripcion is distinct from old.estado_suscripcion
       or new.trial_hasta is distinct from old.trial_hasta
       or new.suscripcion_desde is distinct from old.suscripcion_desde
       or new.activo is distinct from old.activo
       or new.dueno_user_id is distinct from old.dueno_user_id
       or new.es_fundador is distinct from old.es_fundador
       or new.fundador_desde is distinct from old.fundador_desde
       or new.fundador_nota is distinct from old.fundador_nota
       or new.control_negocio_id is distinct from old.control_negocio_id then -- I160
        raise exception 'solo_admin';
    end if;

    return new;
end
$i103_proteger$;

-- ----------------------------------------------------------------------------
-- 2 · Reglas de Control: exigir vinculacion = 'ok' en _gadu_entitlement_pro
--    y gadu_es_pro, sin romper planes locales ni suspensiones (i154/i155).
-- ----------------------------------------------------------------------------

-- _gadu_entitlement_pro: ahora exige vinculacion = 'ok' para devolver true.
-- Si la cache tiene pro=true pero vinculacion <> 'ok', devuelve false.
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
          where ec.salon_id = p_salon
            and ec.pro
            and ec.vinculacion = 'ok'            -- I160 · vinculacion obligatoria
            and (ec.valid_until is null or ec.valid_until > now())
            and public._gadu_control_habilitado()
    ), false);
$$;

-- ----------------------------------------------------------------------------
-- 3 · gadu_es_pro: preservar comportamiento local + Control con vinculacion
-- ----------------------------------------------------------------------------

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

    -- Control: solo si la cache tiene vinculacion = 'ok'.
    return public._gadu_entitlement_pro(p_salon);
end;
$$;

-- ----------------------------------------------------------------------------
-- 4 · mi_entitlement_control: JSON con vinculacion expuesto y stale coherente
-- ----------------------------------------------------------------------------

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

    -- I160 · vinculacion expuesta; pro_efectivo exige vinculacion = 'ok'.
    v_vigente := coalesce(v_activo, false)
        and coalesce(v_fila.pro, false)
        and v_fila.vinculacion = 'ok'      -- I160 · vinculacion obligatoria para pro_efectivo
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
        'pro', coalesce(v_fila.pro, false) AND v_fila.vinculacion = 'ok', -- I160 · consistencia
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
        -- I160 · stale coherente: stale si la consulta tiene más de 10 minutos.
        -- No hay condición de "gracia de 5 min" redundante; 10 min es la TTL.
        'stale', v_fila.consultado_en < (now() - interval '10 minutes'),
        'ttl_segundos', 600
    );
end;
$$;

-- ----------------------------------------------------------------------------
-- 5 · Cierre transaccional
-- ----------------------------------------------------------------------------

notify pgrst, 'reload schema';

commit;

