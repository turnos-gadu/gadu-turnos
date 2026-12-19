/**
 * I147 · Reserva pública: privacidad y badges.
 * Pruebas estáticas: no tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');

const reservar = leer('reservar.html');
const i147 = leer('supabase/sql/i147_gadu_no_disponible_deshacer.sql');

test('I147 · reservar.html filtra solo publicados === true', () => {
  // El filtro debe ser p.publicado === true (no !== false)
  assert.match(reservar, /p\.publicado === true/);
  assert.doesNotMatch(reservar, /p\.publicado !== false/);
});

test('I147 · reservar.html oculta legado (publicado=null)', () => {
  assert.match(reservar, /p\.publicado === true/);
  assert.doesNotMatch(reservar, /p\.publicado !== false/);
});

test('T2/I149 · reservar.html deriva "Cerrado hoy" de la disponibilidad real', () => {
  assert.match(reservar, /function actualizarBadgeCerradoHoy\(profesionalId, resultadoHoy\)/);
  assert.match(reservar, /chip-badge cerrado/);
  assert.match(reservar, /Cerrado hoy/);
  assert.match(reservar, /actualizarBadgeCerradoHoy\(profesionalId, resultados\[0\] \|\| null\);/);
  // Ya no se infiere de servicios ni de un branch legacy inalcanzable.
  assert.doesNotMatch(reservar, /chip-badge legacy/);
  assert.doesNotMatch(reservar, /Horario legacy/);
});

test('I147 · estado vacío diferencia "nadie publicó" vs "todos cerrados"', () => {
  assert.match(reservar, /Todos los profesionales estÃ¡n cerrados hoy\. VolvÃ© a consultar mÃ¡s tarde/);
  assert.match(reservar, /Este salón todavía no tiene profesionales con horarios publicados/);
});

test('I147 · gadu_reserva_salon devuelve publicado como booleano explícito', () => {
  const sql = leer("supabase/sql/i147_gadu_no_disponible_deshacer.sql");
  // publicado = (m.horario_publicado_en is not null)
  assert.match(sql, /'publicado', \(m\.horario_publicado_en is not null\),/);
  assert.doesNotMatch(sql, /m\.horarios_legacy/);
});

test('I147 · gadu_deshacer_no_disponible existe con ventana 2 min', () => {
  const sql = leer("supabase/sql/i147_gadu_no_disponible_deshacer.sql");
  assert.match(sql, /create or replace function public\.gadu_deshacer_no_disponible/);
  assert.match(sql, /interval '2 minutes'/);
  assert.match(sql, /no_disponible_undo_minutos/);
  assert.match(sql, /ventana_vencida/);
  assert.match(sql, /ya_anulado/);
  assert.match(sql, /sin_permisos/);
});

test('I147 · privacidad: no expone notas, teléfono privado ni ficha interna', () => {
  const sql = leer("supabase/sql/i147_gadu_no_disponible_deshacer.sql");
  const salon = sql.slice(
    sql.indexOf("create or replace function public.gadu_reserva_salon("),
    sql.indexOf("revoke all on function public.gadu_reserva_salon(")
  );
  // No debe exponer notas internas, teléfono privado ni ficha
  assert.doesNotMatch(salon, /notas|notes/);
  assert.doesNotMatch(salon, /telefono.*privado|telefono_publico_visible.*false/);
  // Solo expone teléfono si telefono_publico_visible = true
  assert.match(salon, /telefono_publico_visible/);
  assert.match(salon, /telefono_publico/);
  // No expone cliente_id, ficha interna, etc.
  assert.doesNotMatch(salon, /cliente_id|ficha|interno/);
});
