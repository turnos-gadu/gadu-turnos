-- ============================================================================
-- GADU TURNOS · I125 · Portal de clienta: vinculación verificada + mis turnos
--
-- Objetivo:
--   · una clienta autenticada (OTP de teléfono o magic link de email) puede
--     reclamar sus fichas/turnos y consultarlos;
--   · puede cancelar o reprogramar un turno propio con reglas de negocio;
--   · nunca ve teléfonos, nombres ni IDs de otras clientas;
--   · no se reutiliza el user_id de la dueña/staff que aprobó.
--
-- Seguridad:
--   · vincular_mi_cuenta_verificada() solo usa auth.uid() y los claims
--     verificados (phone/email); no acepta un teléfono/email del cliente.
--   · mis_turnos(), cancelar_mi_turno() y reprogramar_mi_turno() son
--     security definer y filtran siempre por auth.uid().
--   · las RPC se otorgan solo a authenticated; anon no puede ejecutarlas.
--
-- Orden: aplicar después de i124. Requiere Supabase Auth con Phone/SMS o
-- Email magic link habilitado para que la clienta pueda autenticarse.
-- ============================================================================

begin;

-- Normaliza a los últimos 10 dígitos para comparar teléfonos argentinos
-- guardados con/sin +54 9, espacios o guiones. No se usa para autorizar por
-- sí sola: la autorización real es el OTP/email verificado de Auth.
create or replace function public.gadu_normalizar_telefono(p_texto text)
returns text
language sql
immutable
as $$
    with digitos as (
        select regexp_replace(coalesce(p_texto, ''), '\D', '', 'g') as n
    )
    select case when length(n) >= 10 then right(n, 10) else n end
      from digitos;
$$;

revoke all on function public.gadu_normalizar_telefono(text) from public;

-- Vincula las fichas de la clienta autenticada por teléfono verificado o por
-- email verificado. Solo reclama filas sin dueño, propias, o que quedaron con
-- el user_id de un miembro/staff del salón (bug histórico).
create or replace function public.vincular_mi_cuenta_verificada()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid      uuid := auth.uid();
    v_phone    text;
    v_email    text;
    v_cantidad integer := 0;
begin
    if v_uid is null then
        raise exception 'sin_sesion';
    end if;

    v_phone := public.gadu_normalizar_telefono(auth.jwt() ->> 'phone');
    v_email := lower(nullif(auth.jwt() ->> 'email', ''));

    -- Solo identidades confirmadas por Supabase Auth. Un email sin confirmar
    -- o un teléfono no verificado no alcanza para reclamar fichas.
    if coalesce(v_phone, '') <> '' and not exists (
        select 1 from auth.users u
         where u.id = v_uid and u.phone_confirmed_at is not null
    ) then
        v_phone := '';
    end if;
    if v_email is not null and not exists (
        select 1 from auth.users u
         where u.id = v_uid and u.email_confirmed_at is not null
    ) then
        v_email := null;
    end if;

    if coalesce(v_phone, '') = '' and v_email is null then
        raise exception 'sin_identidad_verificada';
    end if;

    update public.clientes c
       set user_id = v_uid,
           auth_user_id = v_uid
     where (
             (coalesce(v_phone, '') <> ''
              and public.gadu_normalizar_telefono(c.telefono) = v_phone)
             or (v_email is not null
                 and lower(coalesce(c.email, '')) = v_email)
           )
       and (c.auth_user_id is null or c.auth_user_id = v_uid)
       and (
             c.user_id is null
             or c.user_id = v_uid
             or exists (
                 select 1
                   from public.miembros_salon m
                  where m.salon_id = c.salon_id
                    and m.user_id = c.user_id
             )
           );

    get diagnostics v_cantidad = row_count;

    update public.turnos t
       set user_id = v_uid
     where t.cliente_id in (
             select c.id
               from public.clientes c
              where c.user_id = v_uid or c.auth_user_id = v_uid
           )
       and (
             t.user_id is null
             or t.user_id = v_uid
             or exists (
                 select 1
                   from public.miembros_salon m
                  where m.salon_id = t.salon_id
                    and m.user_id = t.user_id
             )
           );

    return v_cantidad;
end $$;

comment on function public.vincular_mi_cuenta_verificada() is
    'GADU Turnos I125: vincula fichas/turnos con la identidad verificada de Auth (phone/email). No acepta identidad desde el cliente.';

revoke all on function public.vincular_mi_cuenta_verificada() from public, anon;
grant execute on function public.vincular_mi_cuenta_verificada() to authenticated;

-- La versión vieja vinculaba por email sin exigir confirmación. El portal usa
-- la versión verificada; se cierra la puerta vieja para que no se pueda
-- reclamar una ficha con un email sin confirmar.
revoke all on function public.vincular_mi_cuenta() from public, anon, authenticated;

-- RLS de lectura: la clienta solo ve sus propias fichas y turnos.
drop policy if exists clientes_propia on public.clientes;
create policy clientes_propia on public.clientes
    for select to authenticated
    using (
        auth.uid() is not null
        and (user_id = auth.uid() or auth_user_id = auth.uid())
    );

drop policy if exists turnos_propia on public.turnos;
create policy turnos_propia on public.turnos
    for select to authenticated
    using (auth.uid() is not null and user_id = auth.uid());

-- Lista segura de turnos propios. No devuelve teléfono, email, user_id ni
-- datos de otras clientas.
create or replace function public.mis_turnos()
returns table (
    turno_id     bigint,
    salon_nombre text,
    salon_slug   text,
    servicio     text,
    fecha        date,
    hora         time,
    profesional  text,
    estado       text,
    sena         integer,
    creado_en    timestamptz
)
language sql
stable
security definer
set search_path = public
as $$
    select t.id,
           s.nombre,
           s.slug,
           coalesce(v.nombre, t.service_type, 'Servicio'),
           t.appointment_date,
           t.appointment_time,
           coalesce(m.nombre, 'Equipo'),
           t.status,
           coalesce(t.sena, 0),
           t.created_at
      from public.turnos t
      join public.salones s on s.id = t.salon_id
      left join public.servicios v on v.id = t.servicio_id
      left join public.miembros_salon m
        on m.salon_id = t.salon_id
       and m.user_id = t.staff_user_id
     where auth.uid() is not null
       and (
             t.user_id = auth.uid()
             or exists (
                 select 1
                   from public.clientes c
                  where c.id = t.cliente_id
                    and (c.user_id = auth.uid() or c.auth_user_id = auth.uid())
             )
           )
     order by t.appointment_date desc, t.appointment_time desc;
$$;

revoke all on function public.mis_turnos() from public, anon;
grant execute on function public.mis_turnos() to authenticated;

-- Cancelación: solo turnos propios, futuros y con al menos 24 h de antelación.
create or replace function public.cancelar_mi_turno(p_turno_id bigint)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_t record;
begin
    if auth.uid() is null then
        raise exception 'sin_sesion';
    end if;

    select t.id, t.status, t.appointment_date, t.appointment_time
      into v_t
      from public.turnos t
     where t.id = p_turno_id
       and (
             t.user_id = auth.uid()
             or exists (
                 select 1
                   from public.clientes c
                  where c.id = t.cliente_id
                    and (c.user_id = auth.uid() or c.auth_user_id = auth.uid())
             )
           )
     for update;

    if not found then
        raise exception 'turno_no_encontrado';
    end if;
    if lower(coalesce(v_t.status, '')) in ('cancelled', 'cancelado', 'completed', 'realizado') then
        raise exception 'turno_no_cancelable';
    end if;
    if (v_t.appointment_date + v_t.appointment_time)
       <= (now() at time zone 'America/Argentina/Buenos_Aires') + interval '24 hours' then
        raise exception 'cancelacion_tarde';
    end if;

    update public.turnos
       set status = 'cancelled'
     where id = v_t.id;

    return jsonb_build_object('ok', true, 'turno_id', v_t.id);
end $$;

revoke all on function public.cancelar_mi_turno(bigint) from public, anon;
grant execute on function public.cancelar_mi_turno(bigint) to authenticated;

-- Reprogramación: revalida el nuevo slot con la misma disponibilidad real y
-- mantiene el mismo profesional/servicio. No cambia precio ni estado.
create or replace function public.reprogramar_mi_turno(
    p_turno_id bigint,
    p_fecha    date,
    p_hora     time
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_t        record;
    v_miembro  uuid;
    v_disp     jsonb;
begin
    if auth.uid() is null then
        raise exception 'sin_sesion';
    end if;
    if p_fecha is null or p_hora is null then
        raise exception 'fecha_invalida';
    end if;

    select t.id, t.status, t.salon_id, t.servicio_id, t.staff_user_id,
           t.appointment_date, t.appointment_time
      into v_t
      from public.turnos t
     where t.id = p_turno_id
       and (
             t.user_id = auth.uid()
             or exists (
                 select 1
                   from public.clientes c
                  where c.id = t.cliente_id
                    and (c.user_id = auth.uid() or c.auth_user_id = auth.uid())
             )
           )
     for update;

    if not found then
        raise exception 'turno_no_encontrado';
    end if;
    if lower(coalesce(v_t.status, '')) in ('cancelled', 'cancelado', 'completed', 'realizado') then
        raise exception 'turno_no_reprogramable';
    end if;
    if (v_t.appointment_date + v_t.appointment_time)
       <= (now() at time zone 'America/Argentina/Buenos_Aires') + interval '24 hours' then
        raise exception 'reprogramacion_tarde';
    end if;
    if (p_fecha + p_hora) <= (now() at time zone 'America/Argentina/Buenos_Aires') then
        raise exception 'fecha_invalida';
    end if;
    if v_t.servicio_id is null then
        raise exception 'servicio_invalido';
    end if;

    select m.id
      into v_miembro
      from public.miembros_salon m
     where m.salon_id = v_t.salon_id
       and m.activo
       and (
             (v_t.staff_user_id is not null and m.user_id = v_t.staff_user_id)
             or (v_t.staff_user_id is null and m.rol = 'owner')
           )
     order by case when m.user_id = v_t.staff_user_id then 0 else 1 end
     limit 1;

    if v_miembro is null then
        raise exception 'profesional_no_disponible';
    end if;

    perform pg_advisory_xact_lock(
        hashtextextended(
            v_t.salon_id::text || ':' || coalesce(v_t.staff_user_id::text, 'owner') || ':' || p_fecha::text,
            0
        )
    );

    v_disp := public.gadu_reserva_disponibilidad(
        v_t.salon_id,
        v_miembro,
        v_t.servicio_id,
        p_fecha
    );

    if not exists (
        select 1
          from jsonb_array_elements(coalesce(v_disp -> 'slots', '[]'::jsonb)) s
         where s ->> 'hora' = to_char(p_hora, 'HH24:MI')
           and s ->> 'profesional_id' = v_miembro::text
    ) then
        raise exception 'horario_no_disponible';
    end if;

    update public.turnos
       set appointment_date = p_fecha,
           appointment_time = p_hora
     where id = v_t.id;

    return jsonb_build_object('ok', true, 'turno_id', v_t.id);
end $$;

revoke all on function public.reprogramar_mi_turno(bigint, date, time) from public, anon;
grant execute on function public.reprogramar_mi_turno(bigint, date, time) to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) RPCs creadas y con grants solo para authenticated:
-- select proname, pg_get_function_identity_arguments(oid) as args
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--  where n.nspname = 'public'
--    and proname in ('vincular_mi_cuenta_verificada','mis_turnos',
--                    'cancelar_mi_turno','reprogramar_mi_turno')
--  order by 1;
--
-- 2) Políticas:
-- select policyname, cmd, roles, qual
--   from pg_policies
--  where schemaname = 'public'
--    and tablename in ('clientes','turnos')
--    and policyname in ('clientes_propia','turnos_propia');
--
-- 3) Prueba funcional (con una cuenta de clienta de prueba):
--    · autenticarse con el teléfono/email de una reserva;
--    · ejecutar vincular_mi_cuenta_verificada();
--    · mis_turnos() debe devolver solo sus turnos;
--    · cancelar/reprogramar un turno propio debe funcionar;
--    · una cuenta ajena no debe ver ni modificar esos turnos.
--
-- 4) Requisito externo:
--    · Phone/SMS habilitado en Supabase Auth, o Email magic link habilitado
--      y redirect permitido hacia /portal.html.
-- ============================================================================
