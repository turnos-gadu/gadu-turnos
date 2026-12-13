'use strict';

/**
 * Tramo 2 · Reserva más honesta.
 *
 *   · si TODAS las consultas de disponibilidad fallan (red/error), se muestra
 *     un mensaje de error y NO se dice "no hay horarios";
 *   · una respuesta válida sin slots sigue mostrando "no hay horarios";
 *   · el selector manual de fecha tiene `min` con hoy en hora de Argentina.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const html = readFileSync(join(RAIZ, 'reservar.html'), 'utf8');

function bloque(desde, hasta) {
  const inicio = html.indexOf(desde);
  assert.ok(inicio > 0, `falta ${desde}`);
  const fin = html.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} después de ${desde}`);
  return html.slice(inicio, fin);
}

const dias = bloque('async function pintarDias() {', 'function elegirDia(fecha, chip) {');
const limpiar = bloque('function limpiarHorasPorError() {', 'async function pintarDias() {');

test('reserva · distingue fallo de consulta de respuesta sin cupo', () => {
  assert.match(dias, /var fallidos = resultados\.filter\(function \(r\) \{ return r === null; \}\)\.length;/);
  assert.match(dias, /var consultados = resultados\.length - fallidos;/);
  assert.match(dias, /if \(!consultados\) \{/);
  assert.match(dias, /No pudimos consultar la disponibilidad\./);
  assert.match(dias, /Revisá tu conexión e intentá de nuevo\./);
});

test('reserva · si nada respondió no llama a actualizarSlots en falso', () => {
  const error = dias.indexOf('No pudimos consultar la disponibilidad');
  const limpiarIdx = dias.indexOf('limpiarHorasPorError();', error);
  const retorno = dias.indexOf('return;', limpiarIdx);
  const actualizar = dias.indexOf('await actualizarSlots();');
  assert.ok(error > 0, 'falta mensaje de error');
  assert.ok(limpiarIdx > error, 'falta limpiarHorasPorError');
  assert.ok(retorno > limpiarIdx, 'falta return antes de actualizarSlots');
  assert.ok(actualizar > retorno, 'actualizarSlots debe quedar fuera del branch de error');
});

test('reserva · respuesta válida sin cupo sigue mostrando "no hay horarios"', () => {
  assert.match(dias, /No hay horarios libres en los próximos ' \+ DIAS_VISIBLES/);
  assert.match(dias, /Algunos días no se pudieron consultar\./);
});

test('reserva · cachea solo si el rango respondió al menos un día', () => {
  assert.match(dias, /if \(vinoDeRango && consultados > 0\) guardarSlotsRango\(/);
});

test('reserva · limpiarHorasPorError deja la hora y el botón deshabilitados', () => {
  assert.match(limpiar, /select\.disabled = true;/);
  assert.match(limpiar, /boton\.disabled = true;/);
  assert.match(limpiar, /mostrarError\(''\);/);
});

test('reserva · min de fecha con hoy en Argentina', () => {
  assert.match(html, /<input id="reserva-fecha" name="fecha" type="date" required>/);
  assert.match(html, /var TZ_RESERVA = 'America\/Argentina\/Buenos_Aires';/);
  assert.match(html, /timeZone: TZ_RESERVA/);
  assert.match(dias, /fechaInput\.min = hoy;/);
});
