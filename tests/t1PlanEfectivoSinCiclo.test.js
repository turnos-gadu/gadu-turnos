'use strict';

/**
 * T1/I148 · anti-ciclo entre _saas_plan_efectivo y gadu_es_pro.
 * Pruebas estáticas: no ejecutan SQL ni red.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, readdirSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const i115 = leer('supabase/sql/i115_gadu_entitlement_control.sql');
const i146 = leer('supabase/sql/i146_gadu_plan_efectivo_con_entitlement.sql');
const i148 = leer('supabase/sql/i148_gadu_plan_efectivo_sin_ciclo.sql');

function cuerpoDeFuncion(sql, firma) {
  const inicio = sql.indexOf(firma);
  assert.notEqual(inicio, -1, `no se encontró ${firma}`);
  const fin = sql.indexOf('\nend;\n$$;', inicio);
  assert.notEqual(fin, -1, `no se encontró el cierre de ${firma}`);
  return sql.slice(inicio, fin + '\nend;\n$$;'.length);
}

function sinComentarios(texto) {
  return texto.split('\n').filter((l) => !/^\s*--/.test(l)).join('\n');
}

function normalizar(texto) {
  return sinComentarios(texto).replace(/\s+/g, ' ').trim();
}

test('i148 existe y es la migración más nueva', () => {
  const archivos = readdirSync(join(RAIZ, 'supabase', 'sql'));
  const versiones = archivos
    .map((nombre) => Number((nombre.match(/^i(\d+)_/) || [])[1]))
    .filter((n) => Number.isFinite(n));
  assert.ok(versiones.includes(148), 'falta supabase/sql/i148_*.sql');
  assert.ok(Math.max(...versiones) >= 148, 'i148 quedó por detrás de la última migración');
});

test('T1 · _saas_plan_efectivo usa _gadu_entitlement_pro directo y no gadu_es_pro', () => {
  const fn = cuerpoDeFuncion(i148, 'create or replace function public._saas_plan_efectivo(');
  const codigo = sinComentarios(fn);

  assert.match(codigo, /v_plan = 'gratis' and public\._gadu_entitlement_pro\(p_salon\)/);
  assert.doesNotMatch(codigo, /\bgadu_es_pro\s*\(/);
  assert.match(codigo, /v_plan := 'pro'/);
  assert.match(codigo, /v_estado := 'active'/);
  assert.match(codigo, /v_motivo := 'control'/);
  assert.match(codigo, /security definer/i);
  assert.match(codigo, /set search_path = public/i);
});

test('T1 · i148 conserva el cuerpo/contrato de i146 salvo el helper anti-ciclo', () => {
  const antes = cuerpoDeFuncion(i146, 'create or replace function public._saas_plan_efectivo(');
  const despues = cuerpoDeFuncion(i148, 'create or replace function public._saas_plan_efectivo(');
  assert.equal(
    normalizar(despues),
    normalizar(antes).replaceAll('gadu_es_pro(p_salon)', '_gadu_entitlement_pro(p_salon)')
  );

  for (const columna of [
    'salon_id', 'plan_efectivo', 'estado', 'motivo', 'dias_restantes',
    'trial_hasta', 'vence_en', 'precio', 'limite_empleadas',
  ]) {
    assert.match(despues, new RegExp('\\b' + columna + '\\b'));
  }
});

test('T1 · gadu_es_pro sigue siendo wrapper de _saas_plan_efectivo (sin reverso en i148)', () => {
  const esPro = cuerpoDeFuncion(i115, 'create or replace function public.gadu_es_pro(');
  assert.match(sinComentarios(esPro), /from public\._saas_plan_efectivo\(p_salon\) e;/);
  assert.match(sinComentarios(esPro), /_gadu_entitlement_pro\(p_salon\)/);
  // El helper directo no vuelve a _saas_plan_efectivo: no cierra el ciclo.
  const entitlement = i115.slice(
    i115.indexOf('create or replace function public._gadu_entitlement_pro('),
    i115.indexOf('comment on function public._gadu_entitlement_pro')
  );
  assert.doesNotMatch(sinComentarios(entitlement), /_saas_plan_efectivo\s*\(/);
});

test('T1 · i148 es transaccional, idempotente y conserva grants de la función', () => {
  const sql = sinComentarios(i148);
  assert.match(sql, /^begin;/m);
  assert.match(sql, /^commit;/m);
  assert.match(sql, /notify pgrst, 'reload schema';/);
  assert.match(sql, /revoke all on function public\._saas_plan_efectivo\(uuid\) from public, anon, authenticated;/);
  assert.doesNotMatch(sql, /drop function|drop table|delete from|truncate/i);
});
