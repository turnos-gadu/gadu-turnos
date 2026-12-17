'use strict';

/**
 * P1-D · i143
 * F-09: puntos solo sobre el turno del cliente autenticado vinculado.
 * F-13: admin_kpis_saas exige SuperAdmin AAL2 vía es_super_admin().
 * Pruebas estáticas: no ejecutan SQL ni red.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const i143 = leer('supabase/sql/i143_gadu_puntos_ownership_y_kpis_aal2.sql');
const i127 = leer('supabase/sql/i127_gadu_admin_aal2.sql');

function slice(texto, desde, hasta) {
  const inicio = texto.indexOf(desde);
  assert.ok(inicio >= 0, `falta ${desde}`);
  const fin = texto.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta}`);
  return texto.slice(inicio, fin);
}

const saldo = slice(i143, 'create or replace function public.cliente_saldo_puntos_turno(', 'create or replace function public.cliente_canjear_puntos(');
const canje = slice(i143, 'create or replace function public.cliente_canjear_puntos(', 'create or replace function public.admin_kpis_saas(');
const kpi = slice(i143, 'create or replace function public.admin_kpis_saas(', 'revoke all on function public.cliente_saldo_puntos_turno(');

test('i143 · estructura idempotente con tres funciones, transacción y notify', () => {
  assert.equal((i143.match(/create or replace function/g) || []).length, 3);
  assert.match(i143, /begin;/);
  assert.match(i143, /commit;/);
  assert.match(i143, /notify pgrst, 'reload schema';/);
  assert.equal((i143.match(/language plpgsql\s+security definer/gi) || []).length, 3);
  assert.equal((i143.match(/set search_path(?: =| to) '?public'?/gi) || []).length, 3);
});

test('F-09 · saldo: verifica dueño antes de leer estado o billetera', () => {
  assert.match(saldo, /cliente_saldo_puntos_turno\(p_turno_id bigint\)/);
  assert.match(saldo, /returns table \([\s\S]*?saldo_disponible[\s\S]*?turno_estado/);
  assert.match(saldo, /if v_cliente_id is null\s+or v_turno\.cliente_id is distinct from v_cliente_id then/);
  const posCheck = saldo.indexOf('v_turno.cliente_id is distinct from v_cliente_id');
  const posEstado = saldo.indexOf("lower(coalesce(v_turno.status, ''))");
  const posBilletera = saldo.indexOf('from public.billeteras_puntos b');
  assert.ok(posCheck >= 0 && posCheck < posEstado && posEstado < posBilletera);
  assert.match(i143, /revoke all on function public\.cliente_saldo_puntos_turno\(bigint\) from public, anon;/);
  assert.match(i143, /grant execute on function public\.cliente_saldo_puntos_turno\(bigint\) to authenticated;/);
});

test('F-09 · canje: verifica dueño antes del FOR UPDATE y devuelve turno_no_pertenece_cliente', () => {
  assert.match(canje, /cliente_canjear_puntos\(\s*p_turno_id bigint,\s*p_puntos\s+numeric\s*\)/);
  assert.match(canje, /if v_cliente_id is null\s+or v_turno\.cliente_id is distinct from v_cliente_id then[\s\S]*?'turno_no_pertenece_cliente'::text;[\s\S]*?return;/);
  const posCheck = canje.indexOf('v_turno.cliente_id is distinct from v_cliente_id');
  const posLock = canje.indexOf('for update');
  assert.ok(posCheck >= 0 && posCheck < posLock, 'la verificación de dueño debe ir antes de FOR UPDATE');
  assert.match(canje, /c_tope constant numeric := 0\.30;/);
  assert.match(i143, /revoke all on function public\.cliente_canjear_puntos\(bigint, numeric\) from public, anon;/);
  assert.match(i143, /grant execute on function public\.cliente_canjear_puntos\(bigint, numeric\) to authenticated;/);
});

test('F-13 · admin_kpis_saas usa es_super_admin (AAL2) y conserva firma/grants', () => {
  assert.match(kpi, /admin_kpis_saas\(\)[\s\S]*?returns table\s*\(\s*mrr_estimado bigint,[\s\S]*?salones_trial bigint,[\s\S]*?salones_active bigint,[\s\S]*?salones_past_due bigint,[\s\S]*?salones_gratis bigint\s*\)/i);
  assert.match(kpi, /if not public\.es_super_admin\(\) then/);
  assert.match(kpi, /raise exception 'no_autorizado' using errcode = '42501';/);
  assert.doesNotMatch(kpi, /super_admins/);
  assert.match(i127, /create or replace function public\.es_super_admin_aal2\(\)[\s\S]*?'aal2'/i);
  assert.match(i127, /create or replace function public\.es_super_admin\(\)[\s\S]*?select public\.es_super_admin_aal2\(\);/i);
  // No se re-emiten grants para esta función: deben quedar los vigentes.
  const sqlSinComentarios = i143.split(/\r?\n/).filter((linea) => !/^\s*--/.test(linea)).join('\n');
  assert.doesNotMatch(sqlSinComentarios, /(?:revoke|grant)[^;]*\badmin_kpis_saas\b/i);
});
