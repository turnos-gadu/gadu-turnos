'use strict';

/**
 * P0 de código · calendario exacto, overlap por profesional, entitlement y Admin.
 * Pruebas estáticas; no tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const index = leer('index.html');
const admin = leer('admin.html');
const edge = leer('supabase/functions/sync-gadu-pro/index.ts');

test('P0 T-01 · conserva rangos originales y bloquea días desalineados tocados', () => {
  assert.match(index, /let horariosOriginales = \{\};/);
  assert.match(index, /let diasGrillaTocados = \{\};/);
  assert.match(index, /let diasPrecisionExacta = \{\};/);
  assert.match(index, /diasGrillaTocados\[dia\] = true;/);
  assert.match(index, /if \(!diasGrillaTocados\[dia\] && horariosOriginales\[dia\]/);
  assert.match(index, /function hayDiaExactoModificado\(\)/);
  assert.match(index, /Hay días con tramos que no son múltiplos de 15 y fueron modificados/);
  assert.match(index, /Tramos con minutos no múltiplos de 15 en/);
});

test('P0 T-02 · overlap por profesional y verificación de bloqueos', () => {
  assert.match(index, /async function buscarSolapamiento\(turno, staffId\)/);
  assert.match(index, /const staffOtro = otro\.staffUserId/);
  assert.match(index, /String\(staffOtro \|\| ''\) !== String\(staffObjetivo \|\| ''\)/);
  assert.match(index, /from\('profesional_bloqueos'\)/);
  assert.match(index, /\.eq\('miembro_id', miembro\.id\)/);
  assert.match(index, /const choque = await buscarSolapamiento\(appointment, staffElegido\)/);
});

test('P0 T-04 · no vacía entitlement_control ante error transitorio de Control', () => {
  assert.match(edge, /function esRevocacionExplicita/);
  assert.match(edge, /if \(!esRevocacionExplicita\(detalle, motivo\)\)/);
  assert.match(edge, /saltado: "control_error"/);
  assert.match(edge, /cache: cache \? "conservada" : "sin_cache"/);
  assert.match(edge, /const vinculacion = "sin_vinculacion";/);
});

test('P0 T-05 · respeta features.turnos_pro=false explícito', () => {
  assert.match(edge, /const features = datos\.features;/);
  assert.match(edge, /const featureTurnos = \(features as Record<string, unknown>\)\.turnos_pro;/);
  assert.match(edge, /if \(featureTurnos === false\) pro = false;/);
  assert.match(edge, /Missing features or missing turnos_pro keeps historical compatibility/);
});

test('P0 T-06 · Admin bloquea secciones legacy por hash', () => {
  assert.match(admin, /var SECCIONES_GADU_OCULTAS = \['reserva-federal', 'libro-contable', 'recargas', 'marcas'\];/);
  assert.match(admin, /if \(SECCIONES_GADU_OCULTAS\.indexOf\(nombre\) !== -1\)/);
  assert.match(admin, /nombre = 'salones';/);
  assert.match(admin, /history\.replaceState\(null, '', '#salones'\)/);
});
