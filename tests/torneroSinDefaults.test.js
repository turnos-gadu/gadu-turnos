'use strict';

/**
 * Tramo 1 · Tornero sin defaults fantasma.
 *
 * Antes, cada día sin filas se pintaba con una fila 09:00–20:00 tildada y al
 * guardar se materializaba (abría fines de semana). Ahora:
 *   · día sin filas = grupo vacío + nota;
 *   · si la carga de horarios falla, no se permite guardar;
 *   · un tramo inválido (inicio >= fin) se avisa y no se descarta en silencio.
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

const render = bloque('function pintarHorariosProfesional(horarios) {', 'async function pintarServiciosProfesional(');
const abrir = bloque('async function abrirProfesionalModal(miembro) {', 'async function guardarProfesionalConfig() {');
const guardar = bloque('async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');

test('tornero · día sin filas no se rellena con 09–20 tildado', () => {
  assert.match(render, /const filas = porDia\[dia\] && porDia\[dia\]\.length \? porDia\[dia\] : \[\];/);
  assert.doesNotMatch(render, /activo:\s*true/);
  assert.match(render, /horario-nota/);
  assert.match(render, /sinTramos/);
  assert.match(render, /Si no agregás ninguno, la reserva usa 09:00–20:00 por defecto|si no agregás ninguno, la reserva usa 09:00–20:00 por defecto/);
  assert.match(render, /Sin tramos este día · la reserva lo muestra cerrado\./);
});

test('tornero · agregar un tramo quita la nota de día vacío', () => {
  assert.match(html, /const nota = grupo\.querySelector\('\.horario-nota'\);/);
  assert.match(html, /if \(nota\) nota\.remove\(\);/);
});

test('tornero · si la carga de horarios falla no se puede guardar', () => {
  assert.match(abrir, /horariosProfesionalCargados = false;/);
  assert.match(abrir, /errorHorarios/);
  assert.match(abrir, /pintarHorariosProfesional\(data \|\| \[\]\);/);
  assert.match(abrir, /horariosProfesionalCargados = true;/);

  const guarda = guardar.indexOf('if (!horariosProfesionalCargados)');
  const rpc = guardar.indexOf("supabase.rpc('gadu_guardar_profesional_completo'");
  assert.ok(guarda > 0, 'falta el guard de horariosCargados');
  assert.ok(rpc > guarda, 'el guard debe ejecutarse antes de guardar');
  assert.match(guardar, /No se pudieron cargar los horarios de este profesional/);
});

test('tornero · un tramo inválido se avisa, no se descarta en silencio', () => {
  assert.match(guardar, /const horariosCrudos = filas\.map/);
  assert.match(guardar, /h\.hora_inicio >= h\.hora_fin/);
  assert.match(guardar, /tramo inválido/);
  assert.match(guardar, /const horarios = horariosCrudos;/);
  assert.doesNotMatch(guardar, /\.filter\(function \(h\) \{ return h\.hora_inicio < h\.hora_fin; \}\)/);
});
