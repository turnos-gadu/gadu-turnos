'use strict';

/**
 * Fase 3 · métricas operativas en admin.html.
 *
 *   · sin MRR/ARR/churn/LTV ni cálculo de facturación;
 *   · sin KPI "En trial" ni contadores de plan;
 *   · `calcularSaas` solo cuenta Fundador/Pro Control (líneas que fija el
 *     contrato de `adminPlanEfectivo`), sin render de dinero;
 *   · se conservan online/semana/nuevos, riesgo y gráfico de salones nuevos.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const admin = readFileSync(join(RAIZ, 'admin.html'), 'utf8');

function bloque(desde, hasta) {
  const inicio = admin.indexOf(desde);
  assert.ok(inicio > 0, `falta ${desde}`);
  const fin = admin.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} después de ${desde}`);
  return admin.slice(inicio, fin);
}

const calcular = bloque('function calcularSaas() {', 'function salonInactivo(');

test('admin · sin métricas ni textos de facturación', () => {
  assert.doesNotMatch(admin, /\b(mrr|arr|churn|ltv)\b/i);
  assert.doesNotMatch(admin, /\bfactur(ación|acion|ar)\b/i);
  assert.doesNotMatch(admin, /En trial/);
  assert.doesNotMatch(admin, /id="kpi-trial"/);
  assert.doesNotMatch(admin, /id="kpi-activos"/);
  assert.doesNotMatch(admin, /id="kpi-pastdue"/);
  assert.doesNotMatch(admin, /id="kpi-gratis"/);
});

test('admin · calcularSaas no calcula ni renderiza dinero', () => {
  assert.doesNotMatch(calcular, /\bmrr\b/i);
  assert.doesNotMatch(calcular, /precioPlan/);
  assert.doesNotMatch(calcular, /kpi-trial/);
  assert.doesNotMatch(calcular, /kpi-pastdue/);
  assert.match(calcular, /setKpi\('kpi-fundadores'/);
  assert.match(calcular, /if \(s\.pro_control\) proControl\+\+;/);
  assert.match(calcular, /if \(s\.plan_id === 'gratis' && !s\.pro_control\) gratis\+\+;/);
});

test('admin · métricas operativas siguen presentes', () => {
  assert.match(admin, /id="met-online"/);
  assert.match(admin, /id="met-semana"/);
  assert.match(admin, /id="met-nuevos"/);
  assert.match(admin, /id="panel-riesgo"/);
  assert.match(admin, /id="grafico-salones"/);
});

test('admin · inactividad sin nombre de churn', () => {
  assert.match(admin, /DIAS_INACTIVIDAD/);
  assert.doesNotMatch(admin, /DIAS_CHURN/);
  assert.match(admin, /Ningún salón lleva 15 días sin turnos\./);
});

test('admin · sin metadatos de secciones de facturación', () => {
  assert.doesNotMatch(admin, /suscripciones: \{/);
  assert.doesNotMatch(admin, /cobros: \{/);
  assert.doesNotMatch(admin, /planes: \{/);
});
