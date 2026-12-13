'use strict';

/**
 * Fase 2 · limpieza de acciones de plan/cobros en admin.html.
 *
 *   · ficha del salón: plan/estado/trial SOLO lectura;
 *   · fuera funciones y RPCs de cobros/planes/trial;
 *   · se conservan Fundador, suspender/activar y plan efectivo (i119);
 *   · `cargarSeries` solo pinta el gráfico operativo de salones nuevos;
 *   · SW v30 por el cambio de admin.html.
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

const drawer = bloque('function pintarPlanDrawer(s, d) {', 'function botonAccion(');
const series = bloque('async function cargarSeries() {', 'async function cargarPlanes() {');
const calcular = bloque('function calcularSaas() {', 'function salonInactivo(');
const notis = bloque('function iniciarNotificaciones() {', 'actualizarContadorAnuncio();');

test('admin · acciones de plan/estado/trial eliminadas', () => {
  [
    'cambiarPlan',
    'cambiarEstadoSuscripcion',
    'extenderTrial',
    'registrarPago',
    'aplicarDegradaciones',
    'cargarCobros',
    'pintarCobros',
    'refrescarCobros',
    'pintarSuscripciones',
    'pintarPlanes',
    'guardarPlan',
    'crearPlanNuevo',
    'planBotones',
  ].forEach((nombre) => {
    assert.doesNotMatch(admin, new RegExp(`function ${nombre}\\b`), `quedó ${nombre}`);
    assert.doesNotMatch(admin, new RegExp(`\\b${nombre}\\(`), `quedó una llamada a ${nombre}`);
  });
});

test('admin · sin RPCs de suscripciones/planes', () => {
  assert.doesNotMatch(admin, /admin_set_suscripcion/);
  assert.doesNotMatch(admin, /admin_plan_guardar/);
  assert.doesNotMatch(admin, /admin_saas_plan/);
  assert.doesNotMatch(admin, /admin_saas_por_vencer/);
  assert.doesNotMatch(admin, /admin_saas_vencimientos/);
});

test('admin · ficha del salón en solo lectura', () => {
  assert.match(drawer, /'Plan \(solo lectura\)'/);
  assert.doesNotMatch(drawer, /planBotones/);
  assert.doesNotMatch(drawer, /cambiarPlan/);
  assert.match(drawer, /filaDetalle\('Plan'/);
  assert.match(drawer, /Límite de empleadas/);
});

test('admin · ficha muestra plan/límite efectivos con Pro Control o Fundador', () => {
  assert.match(drawer, /var esControl = s\.pro_control === true;/);
  assert.match(drawer, /s\.es_fundador === true \|\| planEfectivo === 'founder'/);
  assert.match(drawer, /var usaProEfectivo = esControl \|\| esFounder/);
  assert.match(drawer, /var planId = usaProEfectivo \? 'pro' :/);
  assert.match(drawer, /planDe\(planId\)/);
  assert.match(drawer, /'Pro · GADU Control'/);
  assert.match(drawer, /'Pro · Fundador'/);
  assert.doesNotMatch(drawer, /precioPlan|admin_saas|plan_guardar/);
});

test('admin · Fundador, suspender/activar y plan efectivo se conservan', () => {
  assert.match(admin, /admin_set_fundador/);
  assert.match(admin, /admin_set_salon_activo/);
  assert.match(admin, /admin_salones_plan_efectivo/);
  assert.match(admin, /planesCache = \(res\.data/);
  assert.match(admin, /alternarFundador\(/);
});

test('admin · series solo pinta salones nuevos (sin MRR)', () => {
  assert.match(series, /pintarSerie\('grafico-salones'/);
  assert.doesNotMatch(series, /grafico-mrr/);
  assert.match(admin, /cargarSeries\(\)/);
});

test('admin · calcularSaas ya no calcula MRR', () => {
  assert.doesNotMatch(calcular, /\bmrr\b/);
  assert.doesNotMatch(calcular, /precioPlan\(/);
});

test('sw.js · v30 por Fase 2', () => {
  assert.match(sw, /const CACHE = 'gadu-turnos-v30';/);
  assert.doesNotMatch(sw, /gadu-turnos-v29/);
});

test('admin · notificaciones pausan con la pestaña oculta', () => {
  assert.match(admin, /iniciado: false/);
  assert.match(notis, /if \(!btn \|\| notifEstado\.iniciado\) return;/);
  assert.match(notis, /function programarNotificaciones\(\)/);
  assert.match(notis, /if \(!document\.hidden\) programarNotificaciones\(\);/);
  assert.match(notis, /document\.addEventListener\('visibilitychange'/);
  assert.match(notis, /clearInterval\(notifEstado\.timer\);/);
  assert.match(notis, /notifEstado\.timer = null;/);
  assert.match(notis, /cargarNotificaciones\(true\);\s*\n\s*programarNotificaciones\(\);/);
});
