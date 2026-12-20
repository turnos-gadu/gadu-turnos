'use strict';

/**
 * Tramo T4 · Plan efectivo / Pro de Control en `admin.html`.
 *
 * Refleja el Pro de GADU Control sin tocar el plan local:
 *   · usa la RPC de solo lectura `admin_salones_plan_efectivo` (i119);
 *   · si la RPC no está aplicada, el panel sigue con `salones.plan_id`;
 *   · el badge "Pro Control" no cambia `plan_id` ni cuenta como Gratis;
 *   · "Gratis" deja de contar salones que tienen Pro por Control.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, readdirSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const admin = readFileSync(join(RAIZ, 'admin.html'), 'utf8');
const sql = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i155_gadu_admin_plan_efectivo_unico.sql'),
  'utf8',
);

function bloqueT4() {
  const inicio = admin.indexOf('// ── I119 · plan efectivo en el panel');
  const fin = admin.indexOf('// ── fin I119');
  assert.ok(inicio > 0, 'falta el bloque I119 en admin.html');
  assert.ok(fin > inicio, 'falta el cierre del bloque I119');
  return admin.slice(inicio, fin);
}

const T4 = bloqueT4();
const T4_CODIGO = T4.split('\n')
  .filter((linea) => !linea.trim().startsWith('//'))
  .join('\n');

const SQL_CODIGO = sql
  .split('\n')
  .filter((linea) => !linea.trim().startsWith('--'))
  .join('\n');

test('T4 · admin lee el plan efectivo por RPC y degrada si falta', () => {
  assert.match(admin, /supabase\.rpc\('admin_salones_plan_efectivo'\)/);
  assert.match(T4, /planEfectivoDisponible = false;/);
  assert.match(T4, /planEfectivoDisponible = true;/);
  assert.match(T4, /catch \(error\)/);
  assert.match(T4, /console\.info\('I119/);
});

test('T4 · Pro de Control se detecta por source=control y no pisa el plan', () => {
  assert.match(T4, /fila\.pro === true && fila\.source === 'control'/);
  assert.match(T4, /s\.pro_control = /);
  assert.match(T4, /s\.plan_efectivo = /);
  assert.match(T4, /planesEfectivos\[String\(fila\.salon_id\)\] = fila;/);
});

test('T4 · el badge Pro Control se muestra junto al plan local', () => {
  assert.match(admin, /planPill\(s\.plan_id\)/);
  assert.match(admin, /if \(s\.pro_control\) tdPlanFila\.appendChild\(chipProControl\(s\)\);/);
  assert.match(T4, /function chipProControl\(s\)/);
  assert.match(T4, /'Pro Control'/);
});

test('T4 · el Pro de Control no cuenta como Gratis', () => {
  assert.doesNotMatch(admin, /precioPlan\('control'\)/);
  assert.doesNotMatch(admin, /mrr \+= precioPlan\(s\.plan_id\);/);
  assert.match(admin, /if \(s\.plan_id === 'gratis' && !s\.pro_control\) gratis\+\+;/);
  assert.match(admin, /if \(s\.pro_control\) proControl\+\+;/);
});

test('T4 · el bloque no escribe plan ni toca el servidor', () => {
  assert.doesNotMatch(T4_CODIGO, /\.update\(/);
  assert.doesNotMatch(T4_CODIGO, /\.insert\(/);
  assert.doesNotMatch(T4_CODIGO, /\.delete\(/);
  assert.doesNotMatch(T4_CODIGO, /plan_id\s*=/);
  assert.doesNotMatch(T4_CODIGO, /gadu_es_pro/);
  assert.doesNotMatch(T4_CODIGO, /from\(['"]salones['"]\)/);
});



test('i146 existe y no es más vieja que la última migración', () => {
  const archivos = readdirSync(join(RAIZ, 'supabase', 'sql'));
  const versiones = archivos
    .map((nombre) => Number((nombre.match(/^i(\d+)_/) || [])[1]))
    .filter((numero) => Number.isFinite(numero));

  assert.ok(versiones.includes(146), 'falta supabase/sql/i146_*.sql');
  assert.ok(Math.max(...versiones) >= 146, 'i146 quedó por delante de la última migración');
});

test('I146 · _saas_plan_efectivo promueve a Pro cuando gadu_es_pro es true por entitlement_control', () => {
  const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i146_gadu_plan_efectivo_con_entitlement.sql'), 'utf8');

  // Debe verificar gadu_es_pro tras resolver plan local
  assert.match(sql, /public\.gadu_es_pro\(p_salon\)/);
  // Si plan es gratis y gadu_es_pro es true, promueve a pro
  assert.match(sql, /v_plan = 'gratis' and public\.gadu_es_pro\(p_salon\)/);
  assert.match(sql, /v_plan := 'pro'/);
  assert.match(sql, /v_estado := 'active'/);
  assert.match(sql, /v_motivo := 'control'/);
  // Debe buscar precio y límite del plan 'pro'
  assert.match(sql, /from public\.planes p\s+where p\.id = v_plan/);
  // No debe tocar salones.plan_id
  // El script lee salones.plan_id como fuente, pero no lo escribe ni lo usa como decisión final
  assert.doesNotMatch(sql, /update.*salones.*plan_id/i);
  assert.doesNotMatch(sql, /insert.*salones.*plan_id/i);
});

test('I146 · el script es transaccional e idempotente', () => {
  const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i146_gadu_plan_efectivo_con_entitlement.sql'), 'utf8');
  assert.match(sql, /^begin;/m);
  assert.match(sql, /^commit;/m);
  assert.match(sql, /notify pgrst, 'reload schema';/);

  // Sin operaciones destructivas (se ignoran los comentarios, que las nombran).
  const codigo = sql
    .split('\n')
    .filter((linea) => !linea.trim().startsWith('--'))
    .join('\n');
  assert.doesNotMatch(codigo, /\b(drop table|delete from|truncate)\b/i);
});

test('T4 · la RPC i119 es de solo lectura y solo para superadmin', () => {
  assert.match(sql, /create or replace function public\.admin_salones_plan_efectivo\(\)/);
  assert.match(sql, /if not public\.es_super_admin\(\) then/);
  assert.match(sql, /left join public\.entitlement_control e on e\.salon_id = s\.id/);
  assert.match(sql, /'control'/);
  assert.match(sql, /revoke all on function public\.admin_salones_plan_efectivo\(\) from public, anon;/);
  assert.match(sql, /grant execute on function public\.admin_salones_plan_efectivo\(\) to authenticated;/);

  assert.doesNotMatch(SQL_CODIGO, /\binsert into\b/i);
  assert.doesNotMatch(SQL_CODIGO, /\bupdate\s+public\./i);
  assert.doesNotMatch(SQL_CODIGO, /\bdelete from\b/i);
  assert.doesNotMatch(SQL_CODIGO, /\bupdate\s+.*plan_id/i);
});
