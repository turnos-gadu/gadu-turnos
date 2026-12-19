'use strict';

/**
 * Tramo 4 · Guardado atómico del tornero (i122).
 *
 *   · SQL: una sola RPC que reutiliza las tres operaciones existentes dentro de
 *     la misma transacción; si una falla, no queda nada a medias.
 *   · Front: `guardarProfesionalConfig` usa esa RPC y muestra errores claros
 *     (solapamiento, falta de migración, permisos) sin fallback parcial.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const sql = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i122_gadu_guardar_profesional_completo.sql'),
  'utf8',
);
const html = readFileSync(join(RAIZ, 'index.html'), 'utf8');

const SQL_CODIGO = sql
  .split('\n')
  .filter((linea) => !linea.trim().startsWith('--'))
  .join('\n');

function bloque(desde, hasta) {
  const inicio = html.indexOf(desde);
  assert.ok(inicio > 0, `falta ${desde}`);
  const fin = html.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} después de ${desde}`);
  return html.slice(inicio, fin);
}

const guardar = bloque('async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');

test('i122 · una RPC con datos, horarios y servicios en la misma transacción', () => {
  assert.match(sql, /function public\.gadu_guardar_profesional_completo\(/);
  assert.match(sql, /p_miembro_id uuid,/);
  assert.match(sql, /p_horarios\s+jsonb,/);
  assert.match(sql, /p_servicios\s+bigint\[\]/);
  assert.match(sql, /security definer/);
  assert.match(sql, /set search_path = public/);
  assert.match(sql, /perform public\.gadu_guardar_profesional\(/);
  assert.match(sql, /perform public\.gadu_guardar_horarios\(/);
  assert.match(sql, /perform public\.gadu_guardar_servicios_profesional\(/);
});

test('i122 · permisos y solo lectura de la definición', () => {
  assert.match(sql, /raise exception 'sin_permisos'/);
  assert.match(sql, /revoke all on function public\.gadu_guardar_profesional_completo\(/);
  assert.match(sql, /grant execute on function public\.gadu_guardar_profesional_completo\([^)]*\)\s+to authenticated;/);
  assert.doesNotMatch(SQL_CODIGO, /\binsert into\b/i);
  assert.doesNotMatch(SQL_CODIGO, /\bupdate\s+public\./i);
  assert.doesNotMatch(SQL_CODIGO, /\bdelete from\b/i);
});

test('i122 · incluye verificación y rollback comentado', () => {
  assert.match(sql, /VERIFICACIÓN/);
  assert.match(sql, /ROLLBACK/);
  assert.match(sql, /drop function if exists public\.gadu_guardar_profesional_completo/);
});

test('front · guarda con una sola RPC atómica', () => {
  assert.match(guardar, /supabase\.rpc\('gadu_guardar_profesional_completo'/);
  assert.match(guardar, /p_horarios: publicarHorario \? horarios : null/);
  assert.match(guardar, /p_servicios: serviciosElegidos/);
  // Selector renovado: "Todos" -> [] y "Solo..." -> checkboxes tildados.
  assert.match(guardar, /const modoServicios = \(document\.querySelector\('input\[name="profesional-servicios-modo"\]:checked'\) \|\| \{\}\)\.value \|\| 'todos';/);
  assert.match(guardar, /const serviciosElegidos = modoServicios === 'todos'\s*\? \[\]\s*:\s*Array\.from\(/);
  // Ya no se guarda en tres pasos separados.
  assert.doesNotMatch(guardar, /rpc\('gadu_guardar_profesional'/);
  assert.doesNotMatch(guardar, /rpc\('gadu_guardar_horarios'/);
  assert.doesNotMatch(guardar, /rpc\('gadu_guardar_servicios_profesional'/);
});

test('front · errores claros y sin guardado parcial', () => {
  assert.match(guardar, /faltaRpc/);
  assert.match(guardar, /PGRST202/);
  assert.match(guardar, /No se guardó nada\./);
  assert.match(guardar, /horario_solapado/);
  assert.match(guardar, /No se guardó nada; corregilos antes de reintentar\./);
  assert.match(guardar, /sin_permisos/);
  assert.match(guardar, /Falta aplicar la migración i122/);
});
