-- ============================================================================
-- GADU TURNOS · I121 · Disponibilidad por rango (10 días en 1 request)
--
-- Fase 1: reutiliza `gadu_reserva_disponibilidad(...)` (i117) día por día
-- dentro de una sola llamada. No reimplementa la lógica de horarios, bloqueos,
-- turnos ni solicitudes: si i117 cambia, el rango hereda el cambio.
--
-- Devuelve:
--   { "dias": [ { "fecha", "slots", "configurado", "cerrado", "ok" }, ... ] }
--
-- · `p_dias` acotado a 1..31 para evitar amplificación.
-- · Un día que falla (datos raros, error interno) no tumba a los demás:
--   se devuelve `ok:false` con slots vacíos y el cliente lo muestra como
--   "sin datos" (mismo comportamiento que el fallback por día).
-- · Solo lectura: no escribe ninguna tabla. Mismos grants que i117.
--
-- Idempotente: `create or replace`, sin DROP/DELETE/TRUNCATE.
-- Ejecutar a mano en el SQL Editor después de i118 (o i117 si i118 no está).
-- ============================================================================

begin;

create or replace function public.gadu_reserva_disponibilidad_rango(
    p_salon_id       uuid,
    p_profesional_id uuid,
    p_servicio_id    bigint,
    p_desde          date,
    p_dias           integer default 10
)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
    v_dias   integer;
    v_fecha  date;
    v_dia    jsonb;
    v_salida jsonb := '[]'::jsonb;
    v_i      integer;
begin
    if p_desde is null then
        raise exception 'fecha_invalida';
    end if;
    if p_servicio_id is null then
        raise exception 'servicio_invalido';
    end if;
    if p_salon_id is null then
        raise exception 'salon_no_disponible';
    end if;

    v_dias := coalesce(p_dias, 10);
    if v_dias < 1 or v_dias > 31 then
        raise exception 'dias_invalidos';
    end if;

    for v_i in 0 .. v_dias - 1 loop
        v_fecha := p_desde + v_i;
        begin
            v_dia := public.gadu_reserva_disponibilidad(
                p_salon_id,
                p_profesional_id,
                p_servicio_id,
                v_fecha
            );
            v_salida := v_salida || jsonb_build_array(
                jsonb_build_object('fecha', v_fecha, 'ok', true) || v_dia
            );
        exception when others then
            -- Aislamiento por día: un error no invalida los otros 9.
            v_salida := v_salida || jsonb_build_array(
                jsonb_build_object(
                    'fecha', v_fecha,
                    'slots', '[]'::jsonb,
                    'configurado', false,
                    'cerrado', false,
                    'ok', false
                )
            );
        end;
    end loop;

    return jsonb_build_object('dias', v_salida);
end $$;

comment on function public.gadu_reserva_disponibilidad_rango(uuid, uuid, bigint, date, integer) is
    'GADU Turnos I121: disponibilidad de 1..31 días en una sola llamada. Reutiliza gadu_reserva_disponibilidad (i117); solo lectura.';

revoke all on function public.gadu_reserva_disponibilidad_rango(uuid, uuid, bigint, date, integer)
    from public;
grant execute on function public.gadu_reserva_disponibilidad_rango(uuid, uuid, bigint, date, integer)
    to anon, authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Firma y grants:
-- select p.proname, p.prosecdef, p.provolatile,
--        coalesce(array_to_string(p.proacl, ' | '), '(default)')
--   from pg_proc p
--  where p.pronamespace = 'public'::regnamespace
--    and p.proname = 'gadu_reserva_disponibilidad_rango';
-- esperado: security_definer = true, stable, authenticated/anon con EXECUTE.
--
-- 2) Mismo resultado que 10 llamadas individuales (comparar el día 0):
-- select public.gadu_reserva_disponibilidad_rango(
--          '<salon>', '<profesional>', <servicio>, current_date, 10
--        ) -> 'dias' -> 0;
-- select public.gadu_reserva_disponibilidad(
--          '<salon>', '<profesional>', <servicio>, current_date
--        );
-- esperado: mismos slots/configurado/cerrado.
--
-- 3) Límites:
-- select public.gadu_reserva_disponibilidad_rango(
--          '<salon>', '<profesional>', <servicio>, current_date, 32);
-- esperado: error `dias_invalidos`.
--
-- 4) Cualquier día pasado devuelve slots vacíos (igual que la función simple).
-- ============================================================================

-- ============================================================================
-- ROLLBACK (opcional, descomentar solo si hay que revertir la migración)
-- ============================================================================
-- begin;
-- drop function if exists public.gadu_reserva_disponibilidad_rango(uuid, uuid, bigint, date, integer);
-- notify pgrst, 'reload schema';
-- commit;
-- ============================================================================
