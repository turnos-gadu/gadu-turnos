'use strict';

/**
 * Tramo 5 · Coherencia de planes y notificaciones.
 *
 *   · `datosPlan('founder')` se normaliza a Pro (igual que premium).
 *   · Un Fundador ve el chip "Pro · Fundador".
 *   · La UI de Turnos no usa la etiqueta "Freemium".
 *   · Las notificaciones se pausan con la pestaña oculta y se refrescan al volver.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const html = readFileSync(join(RAIZ, 'index.html'), 'utf8');

function bloque(desde, hasta) {
  const inicio = html.indexOf(desde);
  assert.ok(inicio > 0, `falta ${desde}`);
  const fin = html.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} después de ${desde}`);
  return html.slice(inicio, fin);
}

const datos = bloque('function datosPlan(id) {', 'I56 · plan efectivo');
const notis = bloque('function iniciarNotificaciones() {', '// I49 · feature flags');

test('planes · founder y premium se normalizan a Pro', () => {
  assert.match(datos, /const crudo = String\(id \|\| 'gratis'\);/);
  assert.match(datos, /\(crudo === 'premium' \|\| crudo === 'founder'\) \? 'pro' : crudo/);
});

test('planes · Fundador muestra "Pro · Fundador" sin perder el plan activo', () => {
  assert.match(html, /const actualId = contexto\.esFundador/);
  assert.match(html, /if \(contexto\.esFundador === true\) \{/);
  assert.match(html, /chip\.textContent = 'Pro · Fundador';/);
});

test('planes · la UI de Turnos no usa "Freemium"', () => {
  assert.doesNotMatch(html, /Freemium|freemium/);
});

test('notificaciones · se pausan con la pestaña oculta', () => {
  assert.match(html, /iniciado: false/);
  assert.match(notis, /if \(!btn \|\| notifEstado\.iniciado\) return;/);
  assert.match(notis, /if \(!document\.hidden\) programarNotificaciones\(\);/);
  assert.match(notis, /if \(document\.hidden\) \{/);
  assert.match(notis, /clearInterval\(notifEstado\.timer\);/);
  assert.match(notis, /notifEstado\.timer = null;/);
});

test('notificaciones · refrescan al volver la pestaña', () => {
  assert.match(notis, /document\.addEventListener\('visibilitychange'/);
  assert.match(notis, /cargarNotificaciones\(true\);\s*\n\s*programarNotificaciones\(\);/);
});
