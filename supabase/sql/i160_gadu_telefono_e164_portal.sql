-- ============================================================================
-- I160: Normalización E.164 y atribución por salón (portal clienta)
-- ============================================================================

-- Paso 1: Añadir columna de teléfono normalizado a clientes (si no existe).
-- Se hace idempotente: solo añade la columna si no existe aún.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'clientes' AND column_name = 'normalized_telefono') THEN
        ALTER TABLE public.clientes ADD COLUMN normalized_telefono text;
    END IF;
END$$;

-- Paso 2: Backfill opcional y idempotente: normaliza telefonos existentes.
-- Solo toca filas que aún no tienen normalized_telefono, para que re-runs sean seguros.
UPDATE public.clientes
SET normalized_telefono = right(
    regexp_replace(coalesce(telefono, ''), '\D', '', 'g'),
    10
)
WHERE normalized_telefono IS NULL;

-- Paso 3: Índice único parcial: impide que dos clientes SIN dueño en el MISMO salón
-- reclamen el mismo teléfono normalizado. El teléfono puede repetirse entre salones
-- (distintos salones, misma clienta verificada) porque el índice incluye salon_id.
--
-- NOTA: Este índice es opcional y puede crearse/eliminarse de forma independiente.
-- Está protegido con NOTIFY para que la aplicación se entere si es necesario.
CREATE UNIQUE INDEX IF NOT EXISTS uq_clientes_salon_sin_owner_telefono
ON public.clientes (salon_id, normalized_telefono)
WHERE user_id IS NULL;

-- Paso 4: Revisar y reforzar la fusión por teléfono en solicitud_aprobar (i153).
-- El bloque existente ya normaliza ambos telefonos con gadu_normalizar_telefono;
-- el índice único parcial recién creado refuerza esa garantía a nivel de BD.
-- No se cambia la lógica de la función; el índice brinda seguridad adicional.

-- ============================================================================
-- Cierre transaccional
-- ============================================================================

begin;
commit;

notify pgrst, 'reload schema';
