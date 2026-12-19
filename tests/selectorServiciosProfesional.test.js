'use strict';

/**
 * Selector "Servicios que atiende" del profesional (GADU Turnos · index.html).
 *
 * Cubre:
 *   - el viejo <select multiple> fue reemplazado por radios Todos/Solo y
 *     checkboxes individuales;
 *   - "Todos los servicios activos" viaja como p_servicios: [] (sin restriccion);
 *   - "Solo los servicios que elija" toma solo los checkboxes tildados y bloquea
 *     el guardado si no hay ninguno;
 *   - si la consulta de servicio_profesionales falla, se avisa y no se guarda.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');

function entre(texto, desde, hasta) {
  const i = texto.indexOf(desde);
  const f = texto.indexOf(hasta, i + desde.length);
  assert.ok(i >= 0 && f > i, 'no se encontro ' + desde);
  return texto.slice(i, f);
}

test('index · Servicios que atiende usa radios Todos/Solo y checkboxes, ya no select multiple', () => {
  assert.doesNotMatch(index, /<select id="profesional-servicios"/);

  const bloque = entre(index,
    '<div class="full" id="profesional-servicios-bloque">',
    '<p class="setting-label" style="margin-top:16px">');

  assert.match(bloque, /name="profesional-servicios-modo"[^>]*id="servicios-modo-todos"[^>]*value="todos"[^>]*checked>/);
  assert.match(bloque, /name="profesional-servicios-modo"[^>]*id="servicios-modo-solo"[^>]*value="solo">/);
  assert.match(bloque, /Todos los servicios activos \(recomendado\)/);
  assert.match(bloque, /Solo los servicios que elija/);
  assert.match(bloque, /Incluye tambi.n los servicios que agregues m.s adelante/);
  assert.match(bloque, /<div id="profesional-servicios" class="servicios-checkboxes hidden" role="group"/);
  assert.match(bloque, /<p id="profesional-servicios-error" class="servicios-error hidden" role="alert"><\/p>/);
  assert.doesNotMatch(bloque, /<option/);
});

test('index · pintarServiciosProfesional valida error y mapea mappings activos a modo Solo', () => {
  const fn = entre(index,
    'async function pintarServiciosProfesional(miembro) {',
    'async function abrirProfesionalModal(miembro) {');

  assert.match(fn, /const \{ data, error \} = await supabase/);
  assert.match(fn, /if \(error\) throw error;/);
  assert.match(fn, /serviciosProfesionalCargados = false;/);
  assert.match(fn, /serviciosProfesionalCargados = true;/);
  assert.match(fn, /const modo = ids\.length \? 'solo' : 'todos';/);
  assert.match(fn, /cb\.type = 'checkbox';/);
  assert.match(fn, /cb\.className = 'profesional-servicio-check';/);
  assert.match(fn, /cb\.checked = ids\.indexOf\(cb\.value\) >= 0;/);
  // Ante error: aviso visible, checkboxes/radios deshabilitados y no se asume "todos".
  assert.match(fn, /No se pudieron cargar los servicios de este profesional\. Cerr. y volv. a abrir antes de guardar\./);
  assert.match(fn, /cb\.checked = false;\s*cb\.disabled = true;/);
});

test('index · actualizarModoServiciosProfesional oculta/muestra checkboxes y habilita Solo', () => {
  const fn = entre(index,
    'function actualizarModoServiciosProfesional() {',
    "document.querySelectorAll('input[name=\"profesional-servicios-modo\"]').forEach(function (radio) {");

  assert.match(fn, /const solo = !!\(radio && radio\.value === 'solo'\);/);
  assert.match(fn, /contenedor\.classList\.toggle\('hidden', !solo\)/);
  assert.match(fn, /cb\.disabled = !serviciosProfesionalCargados \|\| !solo/);
  assert.match(fn, /Solo se ofrecer.n en la reserva p.blica los servicios tildados\./);
  assert.match(fn, /Sin restricciones: atiende todos los servicios activos del sal.n/);
});

test('index · guardar: Todos envia [], Solo exige al menos una tilde y falla si no cargaron', () => {
  const fn = entre(index,
    'async function guardarProfesionalConfig() {',
    'async function pintarBloqueosProfesional(');

  assert.match(fn, /if \(!esStaff\(\) && !serviciosProfesionalCargados\) \{/);
  assert.match(fn, /No se pudieron cargar los servicios de este profesional\./);

  const modo = fn.match(/const modoServicios = [^\n]+/);
  assert.ok(modo, 'falta modoServicios');
  assert.match(modo[0], /input\[name="profesional-servicios-modo"\]:checked/);
  assert.match(modo[0], /\|\| 'todos'/);

  assert.match(fn, /const serviciosElegidos = modoServicios === 'todos'\s*\? \[\]\s*:\s*Array\.from\(/);
  assert.match(fn, /querySelectorAll\('#profesional-servicios input\[type="checkbox"\]:checked'\)/);
  assert.match(fn, /if \(!esStaff\(\) && modoServicios === 'solo' && serviciosElegidos\.length === 0\) \{/);
  assert.match(fn, /Eleg. al menos un servicio o marc. "Todos los servicios activos"\./);
  assert.match(fn, /return;/);
  assert.match(fn, /p_servicios: serviciosElegidos/);
});

test('index · abrirProfesionalModal resetea el estado de carga de servicios', () => {
  const fn = entre(index,
    'async function abrirProfesionalModal(miembro) {',
    'async function guardarProfesionalConfig() {');
  assert.match(fn, /serviciosProfesionalCargados = false;/);

  const estado = entre(index, 'let serviciosProfesionalCargados = false;', '</script>');
  assert.ok(estado.length > 0, 'falta la variable serviciosProfesionalCargados');
});
