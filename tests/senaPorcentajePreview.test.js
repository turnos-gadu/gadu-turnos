'use strict';

/**
 * Tramo 2 · Seña porcentual: vista previa en Ajustes, criterio con precio 0
 * y vectores numéricos reales.
 *
 * Pruebas estáticas sobre index.html/i152/i162 + helper JS ejecutado en node.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const i152 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i152_gadu_sena_porcentaje_y_vigencia.sql'), 'utf8');
const i162 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i162_gadu_fix_lock_hashtextextended.sql'), 'utf8');

function entre(texto, desde, hasta) {
  const i = texto.indexOf(desde);
  assert.ok(i >= 0, 'no se encontro ' + desde);
  const f = texto.indexOf(hasta, i + desde.length);
  assert.ok(f > i, 'no se encontro ' + hasta);
  return texto.slice(i, f);
}

function leerHelper() {
  const helper = entre(index, 'function senaEfectivaPreview(', 'function pintarSenaPreview(');
  return new Function(helper + '; return senaEfectivaPreview;')();
}

test('UI · el panel de Ajustes tiene vista previa de la seña por servicio', () => {
  assert.match(index, /<div class="sena-preview" id="sena-preview" aria-live="polite">/);
  assert.match(index, /<ul class="sena-preview-lista" id="sena-preview-lista"><\/ul>/);
  assert.match(index, /Vista previa de la seña por servicio/);
  assert.match(index, /Si el precio del servicio es \$0, no se pide seña\./);
  assert.match(index, /Un servicio de \$0 no pide seña\./);

  const pintar = entre(index, 'function pintarSenaPreview() {', 'function pintarSenaConfig() {');
  assert.match(pintar, /senaEfectivaPreview\(servicio\.precio_base, true, tipo, monto, porcentaje\)/);
  assert.match(pintar, /'Sin seña'/);
  assert.match(pintar, /textContent/);
  assert.doesNotMatch(pintar, /innerHTML/);
});

test('UI · la vista previa se recalcula al cambiar tipo/monto/porcentaje y al cargar servicios', () => {
  const config = entre(index, 'function pintarSenaConfig() {', 'async function guardarSenaConfig() {');
  assert.match(config, /pintarSenaPreview\(\);/);

  const conectar = entre(index, '(function conectarSenaConfig() {', 'function mostrarUpsellMultiStaff() {');
  assert.match(conectar, /'sena-tipo'/);
  assert.match(conectar, /'sena-monto'/);
  assert.match(conectar, /'sena-porcentaje'/);
  assert.match(conectar, /addEventListener\('input', pintarSenaPreview\)/);
  assert.match(conectar, /addEventListener\('change', pintarSenaPreview\)/);

  const render = entre(index, 'function renderServicios() {', 'function abrirServicio(');
  assert.match(render, /pintarSenaPreview\(\);/);
});

test('cálculo · vectores numéricos reales (redondeo, tope, fallback y precio 0)', () => {
  const sena = leerHelper();
  const casos = [
    { args: [12345, true, 'porcentaje', 0, 20], esperado: 2469, nota: '20% de 12.345' },
    { args: [999, true, 'porcentaje', 0, 15], esperado: 150, nota: '15% de 999: 149,85 redondea 150' },
    { args: [19999, true, 'porcentaje', 0, 33.33], esperado: 6666, nota: '33,33% de 19.999: 6665,67 redondea 6666' },
    { args: [1399, true, 'porcentaje', 0, 12.5], esperado: 175, nota: '12,5% de 1.399: 174,875 redondea 175' },
    { args: [50000, true, 'porcentaje', 999999, 100], esperado: 50000, nota: 'tope en el precio' },
    { args: [10000, true, 'porcentaje', 3000, 0], esperado: 3000, nota: 'porcentaje 0 cae al monto fijo' },
    { args: [10000, true, 'monto', 5000, 0], esperado: 5000, nota: 'monto fijo' },
    { args: [10000, true, 'monto', 20000, 0], esperado: 10000, nota: 'monto fijo no supera el precio' },
    { args: [10000, false, 'porcentaje', 5000, 50], esperado: 0, nota: 'seña inactiva' },
    { args: [1, true, 'porcentaje', 0, 50], esperado: 1, nota: '0,5 redondea a 1' },
    { args: [0, true, 'porcentaje', 5000, 50], esperado: 0, nota: 'precio 0 no pide seña (porcentaje)' },
    { args: [0, true, 'monto', 5000, 0], esperado: 0, nota: 'precio 0 no pide seña (monto fijo)' },
  ];
  casos.forEach(function (caso) {
    assert.strictEqual(sena.apply(null, caso.args), caso.esperado, caso.nota);
  });
});

test('SQL · precio 0: gadu_sena_efectiva devuelve 0 y v2 deja requiere_sena=false', () => {
  const sena = entre(i152, 'create or replace function public.gadu_sena_efectiva(', 'comment on function public.gadu_sena_efectiva');
  assert.match(sena, /coalesce\(p_precio_base, 0\) > 0/);
  assert.match(sena, /greatest\(coalesce\(p_precio_base, 0\), 0\)/);

  const v2 = entre(i162, 'create or replace function public.gadu_reserva_solicitud_v2(', 'comment on function public.gadu_reserva_solicitud_v2');
  assert.match(v2, /v_sena_monto := public\.gadu_sena_efectiva\(p_salon_id, v_servicio\.precio_base\);/);
  assert.match(v2, /v_requiere_sena := coalesce\(v_salon\.sena_online_activa, false\) and v_sena_monto > 0;/);
});
