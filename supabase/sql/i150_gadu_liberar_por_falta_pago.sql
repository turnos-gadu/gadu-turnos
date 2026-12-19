-- ============================================================================
-- GADU TURNOS · I150 · Liberar por falta de pago
--
-- Objetivo:
--   · Registrar en el turno (o en la solicitud pendiente con seña pendiente)
--     que fue liberado por falta de pago, sin agregar un estado nuevo al CHECK
--     de `turnos.status` (se mantiene `cancelled`).
--   · Devolver el horario a la disponibilidad pública: i149 deja de contar
--     turnos con status cancelled/cancelado y solicitudes cuyo estado ya no es
--     'pendiente'. Esta RPC NO inserta `profesional_bloqueos` (a diferencia de
--     gadu_marcar_no_disponible, que bloquea el horario a propósito).
--
-- No destructivo: ADD COLUMN IF NOT EXISTS + CREATE OR REPLACE.
-- Idempotente. Ejecutar a mano en SQL Editor cuando se apruebe el despliegue.
-- ============================================================================

begin;

alter table public.turnos
    add column if not exists liberado_en timestamptz,
    add column if not exists motivo_liberacion text;

alter table public.solicitudes_reserva
    add column if not exists liberado_en timestamptz,
    add column if not exists motivo_liberacion text;

comment on column public.turnos.liberado_en is
    'GADU Turnos I150: cuándo se liberó el turno por falta de pago (NULL = no liberado).';
comment on column public.turnos.motivo_liberacion is
    'GADU Turnos I150: motivo/estado derivado de la liberación; p.ej. falta_pago. El status subyacente sigue siendo cancelled.';
comment on column public.solicitudes_reserva.liberado_en is
    'GADU Turnos I150: cuándo se liberó la solicitud pendiente por falta de pago.';
comment on column public.solicitudes_reserva.motivo_liberacion is
    'GADU Turnos I150: motivo de liberación; p.ej. falta_pago.';

create or replace function public.gadu_liberar_por_falta_pago(
    p_turno_id     bigint default null,
    p_solicitud_id bigint default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid      uuid := auth.uid();
    v_salon    uuid;
    v_es_owner boolean := false;
    v_t        record;
    v_s        record;
begin
    if v_uid is null then
        raise exception 'sin_sesion';
    end if;
    if (p_turno_id is null) = (p_solicitud_id is null) then
        raise exception 'objetivo_invalido';
    end if;

    if p_turno_id is not null then
        select t.*
          into v_t
          from public.turnos t
         where t.id = p_turno_id
         for update;
        if not found then
            raise exception 'turno_no_existe';
        end if;

        v_salon := v_t.salon_id;
        v_es_owner := public.es_owner(v_salon);
        if not v_es_owner and not (
            v_t.staff_user_id is not distinct from v_uid
            and exists (
                select 1 from public.miembros_salon m
                 where m.salon_id = v_salon
                   and m.user_id = v_uid
                   and m.activo is true
            )
        ) then
            raise exception 'sin_permisos';
        end if;

        if lower(coalesce(v_t.status, '')) not in
           ('pending', 'pendiente', 'confirmed', 'confirmado') then
            raise exception 'turno_cerrado';
        end if;

        update public.turnos
           set status = 'cancelled',
               liberado_en = now(),
               motivo_liberacion = 'falta_pago'
         where id = p_turno_id;

        return jsonb_build_object('ok', true, 'tipo', 'turno', 'id', p_turno_id);
    end if;

    select s.*
      into v_s
      from public.solicitudes_reserva s
     where s.id = p_solicitud_id
     for update;
    if not found then
        raise exception 'solicitud_no_existe';
    end if;

    v_salon := v_s.salon_id;
    v_es_owner := public.es_owner(v_salon);
    if not v_es_owner and not (
        (
            v_s.staff_user_id is not distinct from v_uid
            and exists (
                select 1 from public.miembros_salon m
                 where m.salon_id = v_salon
                   and m.user_id = v_uid
                   and m.activo is true
            )
        )
        or exists (
            select 1 from public.miembros_salon m
             where m.id = v_s.profesional_id
               and m.salon_id = v_salon
               and m.user_id = v_uid
               and m.activo is true
        )
    ) then
        raise exception 'sin_permisos';
    end if;

    if v_s.estado <> 'pendiente' then
        raise exception 'solicitud_no_pendiente';
    end if;
    if not (
        coalesce(v_s.requiere_sena, false)
        and coalesce(v_s.sena_estado, 'no_requiere') = 'pendiente'
    ) then
        raise exception 'sena_no_pendiente';
    end if;

    update public.solicitudes_reserva
       set estado = 'rechazada',
           liberado_en = now(),
           motivo_liberacion = 'falta_pago',
           actualizado_en = now()
     where id = p_solicitud_id;

    return jsonb_build_object('ok', true, 'tipo', 'solicitud', 'id', p_solicitud_id);
end $$;

comment on function public.gadu_liberar_por_falta_pago(bigint, bigint) is
    'GADU Turnos I150: libera un turno (status cancelled + motivo falta_pago) o una solicitud pendiente con seña pendiente (estado rechazada + motivo), devolviendo el horario a la disponibilidad pública sin insertar bloqueos.';

revoke all on function public.gadu_liberar_por_falta_pago(bigint, bigint) from public, anon;
grant execute on function public.gadu_liberar_por_falta_pago(bigint, bigint) to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Columnas y RPC:
-- select column_name, data_type from information_schema.columns
--  where table_schema='public' and table_name in ('turnos','solicitudes_reserva')
--    and column_name in ('liberado_en','motivo_liberacion');
-- select proname, pg_get_function_identity_arguments(oid) from pg_proc
--  where pronamespace='public'::regnamespace and proname='gadu_liberar_por_falta_pago';
--
-- 2) Prueba de liberación de turno:
-- begin;
--   select public.gadu_liberar_por_falta_pago(<turno_id>, null);
--   -- debe quedar turnos.status='cancelled', liberado_en no null, motivo_liberacion='falta_pago'
--   -- y gadu_reserva_disponibilidad(fecha) debe volver a ofrecer el horario
--   -- (si no hay otro turno/solicitud/bloqueo que lo impida).
-- rollback;
--
-- 3) Prueba de liberación de solicitud con seña pendiente:
-- begin;
--   select public.gadu_liberar_por_falta_pago(null, <solicitud_id>);
--   -- debe quedar estado='rechazada', liberado_en no null, motivo_liberacion='falta_pago'.
-- rollback;
--
-- 4) No debe existir un bloqueo nuevo en profesional_bloqueos creado por esta RPC.
