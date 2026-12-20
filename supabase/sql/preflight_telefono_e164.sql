-- ============================================================================
-- P1-1: Preflight read-only - Telefonos E.164 y atribución
-- ============================================================================

-- 1. Metadatos de gadu_normalizar_telefono
SELECT proname,
       prolang,
       provolatile,
       prosecdef,
       prosrc
FROM pg_proc
WHERE proname = 'gadu_normalizar_telefono';

-- 2. ACL actual de la función (lo que dice pg_catalog.acl)
SELECT priv_type, priv_class, grantee
FROM pg_acl
WHERE objid = (SELECT oid FROM pg_proc WHERE proname = 'gadu_normalizar_telefono');

-- 3. Sobrecargas/colisiones: cuántas funciones con nombre similar existen
SELECT proname, prolang, prosrc
FROM pg_proc
WHERE proname LIKE '%telefono%' OR proname LIKE '%normalizar%';

-- 4. Atribución de salones: dueños activos y salones sin owner
SELECT s.id AS salon_id,
       s.nombre,
       count(m.id) FILTER (WHERE m.rol = 'owner' AND m.activo) AS dueños_activos,
       count(m.id) FILTER (WHERE m.rol IS NULL OR m.rol != 'owner') AS otros_miembros,
       bool_and(m.activo) AS todos_activos
FROM salones s
LEFT JOIN miembros_salon m ON m.salon_id = s.id
GROUP BY s.id, s.nombre
ORDER BY s.nombre;

-- 5. Sena state resumen (para contexto P0-4)
SELECT count(*) AS total_senas,
       count(sena_vence_en IS NOT NULL) AS con_vence_en,
       count(sena_vence_en FILTER (WHERE sena_vence_en <= now())) AS vencidas,
       count(sena_estado FILTER (WHERE sena_estado = 'pendiente')) AS pendientes
FROM solicitudes_reserva;

-- 6. Clientes con teléfono: total y duplicados por normalized
SELECT count(*) AS total_clientes,
       count(distinct telefono) AS telefonos_distintos,
       count(*) - count(distinct telefono) AS posibles_duplicados
FROM clientes;

-- 7. Muestra de telefonos sin normalizar (primeros 20)
SELECT id, salon_id, telefono
FROM clientes
WHERE telefono IS NOT NULL
LIMIT 20;

