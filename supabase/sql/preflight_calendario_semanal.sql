-- ============================================================================
-- GADU TURNOS · PREFLIGHT MANUAL · Calendario semanal visual
--
-- SOLO LECTURA. No modifica datos. Pegar en Supabase SQL Editor
-- (proyecto wppleywdprvdlbajeubl) ANTES de aplicar i133/i134/i135/i136.
-- ============================================================================

-- 0) Confirmar que i123 (horarios_legacy) está aplicada.
select column_name, data_type, column_default
  from information_schema.columns
 where table_schema = 'public'
   and table_name = 'miembros_salon'
   and column_name = 'horarios_legacy';

-- 1) Profesionales activos: filas totales, activas y estado legado.
select m.salon_id,
       m.id as miembro_id,
       m.nombre,
       m.rol,
       m.horarios_legacy,
       count(h.id) as filas_totales,
       count(h.id) filter (where h.activo) as filas_activas
  from public.miembros_salon m
  left join public.profesional_horarios h
    on h.miembro_id = m.id
   and h.salon_id = m.salon_id
 where m.activo
 group by m.salon_id, m.id, m.nombre, m.rol, m.horarios_legacy
 order by m.salon_id, m.nombre;

-- 2) Legados explícitos que hoy dependen del fallback 09–20.
--    Revisar uno por uno. NO marcar en bloque.
select m.salon_id, m.id as miembro_id, m.nombre, m.rol
  from public.miembros_salon m
 where m.activo
   and coalesce(m.horarios_legacy, false)
   and not exists (
       select 1 from public.profesional_horarios h
        where h.miembro_id = m.id
          and h.salon_id = m.salon_id
   );

-- 3) Profesionales nuevos/activos sin ninguna fila de horario.
--    Deben quedar ocultos o sin disponibilidad hasta publicar.
select m.salon_id, m.id as miembro_id, m.nombre, m.rol, m.horarios_legacy
  from public.miembros_salon m
 where m.activo
   and m.user_id is not null
   and not exists (
       select 1 from public.profesional_horarios h
        where h.miembro_id = m.id
          and h.salon_id = m.salon_id
   )
 order by m.salon_id, m.nombre;

-- 4) Filas inactivas históricas que la UI nueva no debe revivir.
select h.salon_id, h.miembro_id, count(*) as inactivas
  from public.profesional_horarios h
 where h.activo is false
 group by h.salon_id, h.miembro_id
 order by inactivas desc;

-- 5) Teléfonos duplicados antes de normalizar (sin merge automático).
select c.salon_id,
       regexp_replace(coalesce(c.telefono, ''), '\D', '', 'g') as digitos,
       count(*) as fichas,
       array_agg(c.id order by c.id) as fichas_ids
  from public.clientes c
 where nullif(btrim(coalesce(c.telefono, '')), '') is not null
 group by c.salon_id, regexp_replace(coalesce(c.telefono, ''), '\D', '', 'g')
having count(*) > 1
 order by fichas desc
 limit 200;

select s.salon_id,
       regexp_replace(coalesce(s.cliente_telefono, ''), '\D', '', 'g') as digitos,
       count(*) as solicitudes,
       array_agg(s.id order by s.id) as solicitudes_ids
  from public.solicitudes_reserva s
 where s.estado in ('pendiente', 'aprobada')
   and nullif(btrim(coalesce(s.cliente_telefono, '')), '') is not null
 group by s.salon_id, regexp_replace(coalesce(s.cliente_telefono, ''), '\D', '', 'g')
having count(*) > 1
 order by solicitudes desc
 limit 200;

-- 6) Solicitudes pendientes que podrían recibir "No disponible" en 1 clic.
select count(*) as solicitudes_pendientes
  from public.solicitudes_reserva
 where estado = 'pendiente';

-- 7) Bloques activos actuales (para comprobar que el calendario los muestre).
select salon_id, count(*) as bloqueos_activos
  from public.profesional_bloqueos
 where activo
 group by salon_id
 order by bloqueos_activos desc;

-- 8) Confirmar columnas usadas por las acciones nuevas.
select table_name, column_name, data_type
  from information_schema.columns
 where table_schema = 'public'
   and (
        (table_name = 'turnos' and column_name in ('created_at', 'status', 'staff_user_id', 'servicio_id'))
        or (table_name = 'solicitudes_reserva' and column_name in ('servicio_duracion', 'estado', 'turno_id', 'staff_user_id', 'profesional_id'))
        or (table_name = 'profesional_bloqueos' and column_name in ('miembro_id', 'hora_inicio', 'hora_fin', 'activo'))
   )
 order by table_name, column_name;

-- ============================================================================
-- CÓMO USAR EL RESULTADO
-- · Si (2) devuelve legados reales: marcar horarios_legacy=true SOLO a esos
--   miembros, revisados uno por uno (no hacer el update en este preflight).
-- · Si (3) devuelve profesionales nuevos sin filas: quedan ocultos en
--   reservar.html hasta que publiquen una semana.
-- · Si (5) devuelve duplicados: resolver manualmente antes de backfill.
-- · NO ejecutar backfills ni merges automáticos desde este archivo.
-- ============================================================================
