-- ============================================================================
-- GADU TURNOS · I120 · Vínculo salón ↔ negocio de GADU Control
--
-- Agrega `salones.control_negocio_id` (nullable, retrocompatible). Si está
-- seteado, `sync-gadu-pro` lo envía como `control_negocio_id` al endpoint
-- `/api/gadu/entitlement-turnos`; si es NULL, el puente sigue resolviendo por
-- email verificado como hasta ahora.
--
-- No toca `plan_id`, `gadu_es_pro`, RLS ni datos existentes. Control valida
-- dueño/membresía del negocio: un id ajeno, vencido o inactivo no habilita nada
-- (el edge reintenta por email una vez y deja `saltado:"negocio_id_rechazado"`).
--
-- Idempotente: `add column if not exists` + `create index if not exists`.
-- Ejecutar a mano en el SQL Editor después de i119.
-- ============================================================================

begin;

alter table public.salones
    add column if not exists control_negocio_id uuid;

comment on column public.salones.control_negocio_id is
    'GADU Turnos I120: negocio de GADU Control asociado a este salón. NULL = vínculo por email.';

create index if not exists salones_control_negocio_id_idx
    on public.salones (control_negocio_id)
    where control_negocio_id is not null;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) La columna existe y es nullable:
-- select column_name, data_type, is_nullable
--   from information_schema.columns
--  where table_schema = 'public'
--    and table_name = 'salones'
--    and column_name = 'control_negocio_id';
-- esperado: uuid | YES
--
-- 2) No se rompió ningún dato:
-- select count(*) as salones,
--        count(control_negocio_id) as con_control
--   from public.salones;
-- esperado: `con_control` = 0 hasta que se configure a mano.
--
-- 3) Configurar un salón (ejemplo, reemplazar ambos UUID):
-- update public.salones
--    set control_negocio_id = '<uuid-del-negocio-en-control>'
--  where id = '<uuid-del-salon>';
--
-- 4) Desde el edge (dueña logueada) forzar sync y revisar la respuesta:
--    { "ok": true, "actualizado": true }  → Control validó el negocio.
--    { "saltado": "negocio_id_rechazado" } → el id no pertenece a la cuenta;
--    se usó email como fallback (corregir el mapeo).
-- ============================================================================
