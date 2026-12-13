'use strict';

/**
 * P2-6 fase 1 · Disponibilidad por rango (i121).
 *
 * Cubre:
 *   · SQL: firma, límites 1..31, aislamiento por día, grants y solo lectura;
 *   · reservar.html: usa la RPC de rango y cae al Promise.all por día si la
 *     función no está aplicada (404/PGRST202), sin tocar actualizarSlots.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const sql = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i121_gadu_disponibilidad_rango.sql'),
  'utf8',
);
const reservar = readFileSync(join(RAIZ, 'reservar.html'), 'utf8');

const SQL_CODIGO = sql
  .split('\n')
  .filter((linea) => !linea.trim().startsWith('--'))
  .join('\n');

test('i121 · firma con p_dias default 10 y límite 1..31', () => {
  assert.match(sql, /function public\.gadu_reserva_disponibilidad_rango\(/);
  assert.match(sql, /p_salon_id\s+uuid,/);
  assert.match(sql, /p_profesional_id uuid,/);
  assert.match(sql, /p_servicio_id\s+bigint,/);
  assert.match(sql, /p_desde\s+date,/);
  assert.match(sql, /p_dias\s+integer default 10/);
  assert.match(sql, /v_dias < 1 or v_dias > 31/);
  assert.match(sql, /raise exception 'dias_invalidos'/);
});

test('i121 · reutiliza la RPC de i117 y aísla errores por día', () => {
  assert.match(sql, /public\.gadu_reserva_disponibilidad\(\s*p_salon_id,/);
  assert.match(sql, /exception when others then/);
  assert.match(sql, /'ok', false/);
  assert.match(sql, /jsonb_build_object\('dias', v_salida\)/);
});

test('i121 · seguridad y solo lectura', () => {
  assert.match(sql, /security definer/);
  assert.match(sql, /set search_path = public/);
  assert.match(sql, /revoke all on function public\.gadu_reserva_disponibilidad_rango\([^)]*\)\s+from public;/);
  assert.match(sql, /grant execute on function public\.gadu_reserva_disponibilidad_rango\([^)]*\)\s+to anon, authenticated;/);
  assert.doesNotMatch(SQL_CODIGO, /\binsert into\b/i);
  assert.doesNotMatch(SQL_CODIGO, /\bupdate\s+public\./i);
  assert.doesNotMatch(SQL_CODIGO, /\bdelete from\b/i);
  assert.doesNotMatch(SQL_CODIGO, /\bdrop\s+function\b/i);
});

test('i121 · incluye verificación y rollback comentado', () => {
  assert.match(sql, /VERIFICACIÓN/);
  assert.match(sql, /ROLLBACK/);
  assert.match(sql, /drop function if exists public\.gadu_reserva_disponibilidad_rango/);
});

test('reservar · pide el rango y usa sus días en pintarDias', () => {
  assert.match(reservar, /var RANGO_DISPONIBLE = true;/);
  assert.match(reservar, /async function pedirDisponibilidadRango\(/);
  assert.match(reservar, /\/rest\/v1\/rpc\/gadu_reserva_disponibilidad_rango/);
  assert.match(reservar, /p_desde: desde/);
  assert.match(reservar, /p_dias: Number\(dias\) \|\| DIAS_VISIBLES/);
  assert.match(reservar, /var diasRango = await pedirDisponibilidadRango\(/);
  assert.match(reservar, /dia\.ok === false/);
});

test('reservar · fallback automático si la RPC no está aplicada', () => {
  assert.match(reservar, /function rangoNoDisponible\(error\)/);
  assert.match(reservar, /error\.status === 404/);
  assert.match(reservar, /PGRST202/);
  assert.match(reservar, /RANGO_DISPONIBLE = false/);
  assert.match(reservar, /if \(!resultados\) \{/);
  assert.match(reservar, /resultados = await Promise\.all\(fechas\.map/);
});

test('reservar · actualizarSlots reutiliza el rango y consulta si no hay caché', () => {
  assert.match(reservar, /var cache = slotsDelRango\(fecha, servicio, profesionalId\);/);
  assert.match(reservar, /datos = await pedirDisponibilidad\(fecha, servicio, profesionalId\);/);
  assert.match(reservar, /if \(token !== SLOTS_REQUEST\) return;/);
  assert.match(reservar, /pintarHoras\(datos\.slots, datos\.configurado, datos\.cerrado, profesionalId\);/);
});

test('reservar · caché del rango por servicio+profesional y TTL', () => {
  assert.match(reservar, /var RANGO_SLOTS = null;/);
  assert.match(reservar, /var RANGO_SLOTS_MS = 60000;/);
  assert.match(reservar, /function guardarSlotsRango\(/);
  assert.match(reservar, /function slotsDelRango\(/);
  assert.match(reservar, /RANGO_SLOTS\.servicio !== String\(servicio\)/);
  assert.match(reservar, /RANGO_SLOTS\.profesional !== String\(profesionalId \|\| ''\)/);
  assert.match(reservar, /Date\.now\(\) > RANGO_SLOTS\.expira/);
});

test('reservar · solo cachea si vino del rango y refresca en fallback', () => {
  assert.match(reservar, /var vinoDeRango = false;/);
  assert.match(reservar, /vinoDeRango = true;/);
  assert.match(reservar, /if \(vinoDeRango && consultados > 0\) guardarSlotsRango\(/);
  assert.match(reservar, /Al cambiar de servicio\/profesional o recargar días, la caché vieja no sirve\./);
});

test('reservar · invalida la caché después de reservar', () => {
  assert.match(reservar, /después de reservar, la próxima selección vuelve a pedir al servidor/);
  assert.match(reservar, /RANGO_SLOTS = null;\s*\n\s*var profesionalFinal/);
});
