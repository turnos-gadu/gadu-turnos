-- ============================================================================
-- GADU TURNOS · I122 · Guardado atómico del profesional (tornero)
--
-- Problema: el frontend guardaba en 3 RPCs separadas (datos, horarios,
-- servicios). Si horarios fallaba por solapamiento, el nombre/contacto ya
-- habían quedado guardados: guardado parcial e inconsistente.
--
-- Esta RPC envuelve las tres operaciones en un solo statement/transacción:
--   · reutiliza `gadu_guardar_profesional` (i111),
--     `gadu_guardar_horarios` (i113: valida tramos/solapamientos) y
--     `gadu_guardar_servicios_profesional` (i111);
--   · si cualquiera falla, PostgreSQL revierte las tres (no queda nada a medias);
--   · no duplica validaciones ni toca tablas/columnas.
--
-- Idempotente: `create or replace`; solo lectura de definiciones, sin DDL
-- destructivo. Ejecutar a mano en el SQL Editor después de i121.
-- ============================================================================

begin;

create or replace function public.gadu_guardar_profesional_completo(
    p_miembro_id uuid,
    p_nombre     text,
    p_telefono   text,
    p_visible    boolean,
    p_color      text,
    p_horarios   jsonb,
    p_servicios  bigint[]
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_salon uuid;
begin
    -- Verificación temprana (las RPCs internas la repiten por seguridad).
    select m.salon_id
      into v_salon
      from public.miembros_salon m
     where m.id = p_miembro_id;

    if v_salon is null or not public.es_owner(v_salon) then
        raise exception 'sin_permisos';
    end if;

    -- Misma transacción del statement: cualquier excepción revierte todo.
    perform public.gadu_guardar_profesional(
        p_miembro_id, p_nombre, p_telefono, p_visible, p_color
    );
    perform public.gadu_guardar_horarios(
        p_miembro_id, p_horarios
    );
    perform public.gadu_guardar_servicios_profesional(
        p_miembro_id, p_servicios
    );
end $$;

comment on function public.gadu_guardar_profesional_completo(uuid, text, text, boolean, text, jsonb, bigint[]) is
    'GADU Turnos I122: guarda datos + horarios + servicios del profesional en una sola transacción. Si algo falla, no se guarda nada.';

revoke all on function public.gadu_guardar_profesional_completo(uuid, text, text, boolean, text, jsonb, bigint[])
    from public;
grant execute on function public.gadu_guardar_profesional_completo(uuid, text, text, boolean, text, jsonb, bigint[])
    to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Firma y grants:
-- select p.proname, p.prosecdef, coalesce(array_to_string(p.proacl, ' | '), '(default)')
--   from pg_proc p
--  where p.pronamespace = 'public'::regnamespace
--    and p.proname = 'gadu_guardar_profesional_completo';
-- esperado: security_definer = true, authenticated con EXECUTE.
--
-- 2) Prueba atómica (en una transacción de prueba, con un profesional de QA):
-- begin;
--   select public.gadu_guardar_profesional_completo(
--     '<miembro>', 'Nombre QA', '+549...', false, '#B08A4F',
--     '[{"dia_semana":6,"hora_inicio":"09:00","hora_fin":"20:00","activo":true}]'::jsonb,
--     array[]::bigint[]
--   );
--   -- el nombre NO debe haber cambiado si el solapamiento falla:
--   select nombre from public.miembros_salon where id = '<miembro>';
-- rollback;
-- ============================================================================

-- ============================================================================
-- ROLLBACK (opcional, descomentar solo si hay que revertir la migración)
-- ============================================================================
-- begin;
-- drop function if exists public.gadu_guardar_profesional_completo(uuid, text, text, boolean, text, jsonb, bigint[]);
-- notify pgrst, 'reload schema';
-- commit;
-- ============================================================================
