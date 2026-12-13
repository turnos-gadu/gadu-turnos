-- ============================================================================
-- GADU TURNOS · I126 · Atribución de referidos y campañas
--
-- Objetivo:
--   · guardar `ref` y `utm_*` que llegan en el link público;
--   · no romper links viejos ni llamadas sin atribución;
--   · no mezclar PII con la atribución.
--
-- Diseño:
--   · agrega solicitudes_reserva.atribucion jsonb default '{}';
--   · crea gadu_reserva_solicitud_v3 con p_atribucion opcional;
--   · v3 llama a la v2 existente y actualiza la atribución en la misma
--     transacción, así no se duplica la lógica de reserva;
--   · el front nuevo usa v3; los clientes viejos pueden seguir usando v2.
--
-- Orden: aplicar después de i125. No requiere cambios en turnos: la
-- atribución queda asociada a la solicitud y su turno aprobado por turno_id.
-- ============================================================================

begin;

alter table public.solicitudes_reserva
    add column if not exists atribucion jsonb not null default '{}'::jsonb;

comment on column public.solicitudes_reserva.atribucion is
    'GADU Turnos I126: ref/utm saneados del link de reserva. JSON pequeño, sin PII.';

create or replace function public.gadu_reserva_solicitud_v3(
    p_salon_id          uuid,
    p_profesional_id    uuid,
    p_cliente_nombre    text,
    p_cliente_telefono  text,
    p_fecha             date,
    p_hora              time,
    p_servicio_id       bigint,
    p_atribucion        jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_res    jsonb;
    v_id     bigint;
    v_atrib  jsonb := '{}'::jsonb;
begin
    -- v2 hace todas las validaciones y crea la solicitud.
    v_res := public.gadu_reserva_solicitud_v2(
        p_salon_id,
        p_profesional_id,
        p_cliente_nombre,
        p_cliente_telefono,
        p_fecha,
        p_hora,
        p_servicio_id
    );

    v_id := nullif(v_res ->> 'id', '')::bigint;
    if v_id is null then
        raise exception 'solicitud_sin_id';
    end if;

    if p_atribucion is not null and jsonb_typeof(p_atribucion) = 'object' then
        v_atrib := jsonb_strip_nulls(jsonb_build_object(
            'ref',
                nullif(left(regexp_replace(coalesce(p_atribucion ->> 'ref', ''), '[^A-Za-z0-9._~-]', '', 'g'), 64), ''),
            'utm_source',
                nullif(left(btrim(coalesce(p_atribucion ->> 'utm_source', '')), 80), ''),
            'utm_medium',
                nullif(left(btrim(coalesce(p_atribucion ->> 'utm_medium', '')), 80), ''),
            'utm_campaign',
                nullif(left(btrim(coalesce(p_atribucion ->> 'utm_campaign', '')), 80), ''),
            'utm_content',
                nullif(left(btrim(coalesce(p_atribucion ->> 'utm_content', '')), 80), ''),
            'utm_term',
                nullif(left(btrim(coalesce(p_atribucion ->> 'utm_term', '')), 80), '')
        ));
    end if;

    update public.solicitudes_reserva
       set atribucion = v_atrib
     where id = v_id;

    return v_res || jsonb_build_object('atribucion', v_atrib);
end $$;

comment on function public.gadu_reserva_solicitud_v3(uuid, uuid, text, text, date, time, bigint, jsonb) is
    'GADU Turnos I126: crea la solicitud con v2 y guarda ref/utm saneados.';

revoke all on function public.gadu_reserva_solicitud_v3(uuid, uuid, text, text, date, time, bigint, jsonb) from public;
grant execute on function public.gadu_reserva_solicitud_v3(uuid, uuid, text, text, date, time, bigint, jsonb) to anon, authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Columna:
-- select column_name, data_type, column_default, is_nullable
--   from information_schema.columns
--  where table_schema = 'public'
--    and table_name = 'solicitudes_reserva'
--    and column_name = 'atribucion';
-- esperado: jsonb | '{}'::jsonb | NO
--
-- 2) RPC:
-- select proname, pg_get_function_identity_arguments(oid) as args
--   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--  where n.nspname = 'public'
--    and proname = 'gadu_reserva_solicitud_v3';
--
-- 3) Llamada sin atribución:
-- select public.gadu_reserva_solicitud_v3(
--   '<salon>', '<profesional>', 'Prueba', '5490000000000',
--   current_date + 1, '10:00', <servicio>
-- );
-- esperado: atribucion = {}
--
-- 4) Llamada con ref/UTM:
-- select public.gadu_reserva_solicitud_v3(
--   '<salon>', '<profesional>', 'Prueba', '5490000000000',
--   current_date + 1, '10:00', <servicio>,
--   '{"ref":"instagram","utm_source":"ig","utm_campaign":"verano"}'::jsonb
-- );
-- esperado: la fila de solicitudes_reserva tiene atribucion con esas claves.
-- ============================================================================
