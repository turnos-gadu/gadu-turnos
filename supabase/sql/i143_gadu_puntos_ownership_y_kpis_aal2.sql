-- ============================================================================
-- GADU TURNOS · I143 · P1-D (F-09 + F-13)
--
-- F-09:
--   · cliente_saldo_puntos_turno y cliente_canjear_puntos exigen que
--     v_turno.cliente_id coincida con el cliente autenticado vinculado del
--     salón (v_cliente_id).
--   · Se aplica antes de consultar el estado/la billetera y antes del
--     SELECT ... FOR UPDATE de la billetera en el canje. Un turno de
--     tercero ya no filtra precio/tope/estado ni permite intentar canje.
--   · Se conservan firmas, SECURITY DEFINER, search_path, lógica de topes y
--     grants de i101.
--
-- F-13:
--   · admin_kpis_saas deja de consultar directo public.super_admins;
--     ahora exige public.es_super_admin() (que delega en
--     es_super_admin_aal2() de i127).
--   · Se conserva firma/retorno, SECURITY DEFINER, search_path y sus grants
--     vigentes (no se re-emiten revokes/grants para esta función).
--
-- Idempotente: CREATE OR REPLACE. No edita i101, i127 ni otras migraciones.
-- ============================================================================

begin;

create or replace function public.cliente_saldo_puntos_turno(p_turno_id bigint)
returns table (
    saldo_disponible numeric,
    tope_maximo      numeric,
    precio_original  numeric,
    salon_id         uuid,
    salon_nombre     text,
    turno_estado     text
)
language plpgsql
security definer
set search_path = public
as $i101_saldo_cli$
declare
    v_turno      public.turnos%rowtype;
    v_cliente_id bigint;
    v_billetera  uuid;
    v_saldo      numeric;
    v_base       numeric;
    v_tope       numeric;
begin
    select * into v_turno from public.turnos t where t.id = p_turno_id;
    if not found then
        return;
    end if;

    select c.id into v_cliente_id
      from public.clientes c
     where c.salon_id = v_turno.salon_id
       and c.auth_user_id = auth.uid()
     limit 1;

    if v_cliente_id is null then
        select c.id into v_cliente_id
          from public.clientes c
          join auth.users u on u.id = auth.uid()
         where c.salon_id = v_turno.salon_id
           and lower(c.email) = lower(u.email)
         limit 1;
    end if;

    if v_cliente_id is null
       or v_turno.cliente_id is distinct from v_cliente_id then
        return;
    end if;

    if lower(coalesce(v_turno.status, '')) = any (
           array['completed', 'realizado', 'cancelled', 'cancelado']) then
        return;
    end if;

    select b.id into v_billetera
      from public.billeteras_puntos b
     where b.cliente_id = v_cliente_id
       and b.salon_id   = v_turno.salon_id;

    if v_billetera is null then
        return;
    end if;

    select b.saldo_actual into v_saldo
      from public.billeteras_puntos b
     where b.id = v_billetera;

    -- I101 · misma base que canjear_puntos_turno (I73)
    v_base := coalesce(v_turno.price, 0) + coalesce(v_turno.descuento_puntos, 0);
    v_tope := floor(v_base * 0.30);

    return query
        select coalesce(v_saldo, 0),
               v_tope,
               v_base,
               v_turno.salon_id,
               s.nombre,
               v_turno.status
          from public.salones s
         where s.id = v_turno.salon_id;
end
$i101_saldo_cli$;

create or replace function public.cliente_canjear_puntos(
    p_turno_id bigint,
    p_puntos   numeric
)
returns table (
    ok     boolean,
    puntos numeric,
    saldo  numeric,
    tope   numeric,
    motivo text
)
language plpgsql
security definer
set search_path = public
as $i101_canje_cli$
declare
    c_tope constant numeric := 0.30;

    v_turno      public.turnos%rowtype;
    v_cliente_id bigint;
    v_billetera  uuid;
    v_saldo      numeric;
    v_base       numeric;
    v_tope_calc  numeric;
    v_ya         numeric;
begin
    p_puntos := floor(coalesce(p_puntos, 0));

    if p_puntos <= 0 then
        return query select false, 0::numeric, 0::numeric, 0::numeric, 'puntos_invalidos'::text;
        return;
    end if;

    select * into v_turno from public.turnos t where t.id = p_turno_id;
    if not found then
        return query select false, 0::numeric, 0::numeric, 0::numeric, 'turno_no_existe'::text;
        return;
    end if;

    select c.id into v_cliente_id
      from public.clientes c
     where c.salon_id = v_turno.salon_id
       and c.auth_user_id = auth.uid()
     limit 1;

    if v_cliente_id is null then
        select c.id into v_cliente_id
          from public.clientes c
          join auth.users u on u.id = auth.uid()
         where c.salon_id = v_turno.salon_id
           and lower(c.email) = lower(u.email)
         limit 1;
    end if;

    if v_cliente_id is null
       or v_turno.cliente_id is distinct from v_cliente_id then
        return query select false, 0::numeric, 0::numeric, 0::numeric,
                            'turno_no_pertenece_cliente'::text;
        return;
    end if;

    if lower(coalesce(v_turno.status, '')) = any (
           array['completed', 'realizado', 'cancelled', 'cancelado']) then
        return query select false, 0::numeric, 0::numeric, 0::numeric, 'turno_cerrado'::text;
        return;
    end if;

    select b.id into v_billetera
      from public.billeteras_puntos b
     where b.cliente_id = v_cliente_id
       and b.salon_id   = v_turno.salon_id
      for update;

    if v_billetera is null then
        return query select false, 0::numeric, 0::numeric, 0::numeric, 'sin_billetera'::text;
        return;
    end if;

    select b.saldo_actual into v_saldo
      from public.billeteras_puntos b
     where b.id = v_billetera;

    -- I101 · misma base que I73
    v_base := coalesce(v_turno.price, 0) + coalesce(v_turno.descuento_puntos, 0);
    v_tope_calc := floor(v_base * c_tope);

    if coalesce(v_saldo, 0) < p_puntos then
        return query select false, 0::numeric, coalesce(v_saldo, 0),
                            v_tope_calc, 'saldo_insuficiente'::text;
        return;
    end if;

    if p_puntos > v_tope_calc then
        return query select false, v_tope_calc, coalesce(v_saldo, 0),
                            v_tope_calc, 'supera_tope'::text;
        return;
    end if;

    select coalesce(sum(abs(m.monto)), 0) into v_ya
      from public.movimientos_puntos m
     where m.turno_id = p_turno_id
       and m.tipo     = 'canjeado';

    if v_ya > 0 then
        return query select false, v_ya, coalesce(v_saldo, 0),
                            v_tope_calc, 'ya_canjeado'::text;
        return;
    end if;

    insert into public.movimientos_puntos (billetera_id, tipo, monto, motivo, turno_id)
    values (v_billetera, 'canjeado', -p_puntos,
            'Canje en turno #' || p_turno_id || ' (portal cliente)', p_turno_id);

    -- I101 · contrato I73: valor EXACTO, no acumulativo
    update public.turnos t
       set descuento_puntos = p_puntos
     where t.id = p_turno_id;

    perform public.recalcular_saldo_puntos(v_billetera);

    return query select true, p_puntos, coalesce(v_saldo, 0) - p_puntos,
                        v_tope_calc, 'canjeado'::text;
end
$i101_canje_cli$;

create or replace function public.admin_kpis_saas() RETURNS TABLE(mrr_estimado bigint, salones_trial bigint, salones_active bigint, salones_past_due bigint, salones_gratis bigint)
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
    AS $$

begin

    if not public.es_super_admin() then

        raise exception 'no_autorizado' using errcode = '42501';

    end if;

    return query

        select 

            coalesce(sum(case when plan_id = 'pro' then 9900 when plan_id = 'premium' then 19900 else 0 end) filter (where estado_suscripcion = 'active'), 0)::bigint,

            count(*) filter (where estado_suscripcion = 'trial'),

            count(*) filter (where estado_suscripcion = 'active'),

            count(*) filter (where estado_suscripcion = 'past_due'),

            count(*) filter (where estado_suscripcion = 'gratis' or estado_suscripcion is null)

        from public.salones;

end $$;


-- F-09 · grants vigentes de i101.
revoke all on function public.cliente_saldo_puntos_turno(bigint) from public, anon;
grant execute on function public.cliente_saldo_puntos_turno(bigint) to authenticated;

revoke all on function public.cliente_canjear_puntos(bigint, numeric) from public, anon;
grant execute on function public.cliente_canjear_puntos(bigint, numeric) to authenticated;

comment on function public.cliente_saldo_puntos_turno(bigint) is
    'GADU Turnos I101/I143: saldo y tope solo para el turno del cliente autenticado del salón; un turno ajeno no devuelve datos.';

comment on function public.cliente_canjear_puntos(bigint, numeric) is
    'GADU Turnos I101/I143: canje solo sobre un turno cuyo cliente_id coincide con el cliente autenticado vinculado del salón.';

comment on function public.admin_kpis_saas() is
    'GADU Turnos I143: KPIs SaaS solo con public.es_super_admin() (SuperAdmin AAL2 de i127).';

notify pgrst, 'reload schema';

commit;
