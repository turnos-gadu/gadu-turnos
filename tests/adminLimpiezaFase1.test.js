'use strict';

/**
 * Fase 1 · limpieza de facturación en admin.html.
 *
 *   · fuera pestañas Suscripciones/Cobros/Planes y sus secciones;
 *   · fuera MRR/ARR/churn del home;
 *   · Fundadores queda dentro de Salones (masivo + por salón);
 *   · el arranque no pide series ni cobros; `calcularSaas` tolera KPIs ausentes.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const admin = readFileSync(join(RAIZ, 'admin.html'), 'utf8');
const sw = readFileSync(join(RAIZ, 'sw.js'), 'utf8');

function bloque(desde, hasta) {
  const inicio = admin.indexOf(desde);
  assert.ok(inicio > 0, `falta ${desde}`);
  const fin = admin.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} después de ${desde}`);
  return admin.slice(inicio, fin);
}

const salones = bloque('<section id="seccion-salones"', '<section id="seccion-reserva-federal"');
const cargarTodo = bloque('async function cargarTodo() {', 'function errorFaltaColumna(');
const pintarSalones = bloque('function pintarSalones() {', 'function salonPorId(');

test('admin · sin pestañas ni secciones de Suscripciones/Cobros/Planes', () => {
  assert.doesNotMatch(admin, /data-vista="suscripciones"/);
  assert.doesNotMatch(admin, /data-vista="cobros"/);
  assert.doesNotMatch(admin, /data-vista="planes"/);
  assert.doesNotMatch(admin, /id="seccion-suscripciones"/);
  assert.doesNotMatch(admin, /id="seccion-cobros"/);
  assert.doesNotMatch(admin, /id="seccion-planes"/);
});

test('admin · home sin MRR/ARR/churn ni gráfico de MRR', () => {
  assert.doesNotMatch(admin, /id="met-mrr"/);
  assert.doesNotMatch(admin, /id="met-arr"/);
  assert.doesNotMatch(admin, /id="met-churn"/);
  assert.doesNotMatch(admin, /id="grafico-mrr"/);
  assert.doesNotMatch(admin, /id="saas-churn"/);
  assert.doesNotMatch(admin, /Evolución del MRR/);
});

test('admin · Fundadores vive dentro de Salones', () => {
  assert.match(salones, /Fundadores \(movido desde Suscripciones\)/);
  assert.match(salones, /id="fundador-masivo-aplicar"/);
  assert.match(salones, /id="fundador-masivo-quitar"/);
  assert.match(salones, /id="kpi-fundadores"/);
  assert.match(pintarSalones, /btnFund/);
});

test('admin · el arranque ya no pide cobros ni suscripciones', () => {
  assert.doesNotMatch(cargarTodo, /cargarMetricasSaas\(/);
  assert.doesNotMatch(cargarTodo, /refrescarCobros\(/);
  assert.doesNotMatch(cargarTodo, /pintarSuscripciones\(/);
  assert.match(cargarTodo, /cargarPlanes\(\)/); // nombres/límites siguen disponibles
});

test('admin · métricas y pintado toleran los bloques eliminados', () => {
  assert.match(admin, /var setKpi = function \(id, valor\)/);
  assert.match(admin, /if \(!tbody\) return;/);
  assert.doesNotMatch(admin, /\$\("met-mrr"\)\.textContent/);
  assert.match(admin, /if \(\$\("met-online"\)\)/);
});

test('sw.js · v33 por el cambio de admin.html', () => {
  assert.match(sw, /const CACHE = 'gadu-turnos-v33';/);
  assert.doesNotMatch(sw, /gadu-turnos-v30/);
});
