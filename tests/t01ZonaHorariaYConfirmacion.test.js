/**
 * T-01 · B-01 (zona horaria IANA) + B-05 (confirmación al cerrar semana).
 * Pruebas estáticas/unitarias: no ejecutan SQL ni red.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { spawnSync } = require('node:child_process');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const index = leer('index.html');
const portal = leer('portal.html');

function extraerFuncion(texto, nombre, siguiente) {
  const inicio = texto.indexOf(nombre);
  assert.ok(inicio >= 0, `falta ${nombre}`);
  const fin = texto.indexOf(siguiente, inicio + nombre.length);
  assert.ok(fin > inicio, `falta ${siguiente}`);
  return texto.slice(inicio, fin);
}

function ejecutar(script, tz) {
  const r = spawnSync(process.execPath, ['-e', script], {
    env: { ...process.env, TZ: tz },
    encoding: 'utf8'
  });
  assert.equal(r.status, 0, `TZ=${tz} falló: ${r.stderr || r.stdout}`);
  return r.stdout.trim();
}

test('T-01 B-01 · portal fechaLegible usa IANA y no el offset fijo -03:00', () => {
  const fn = extraerFuncion(portal, 'function fechaLegible(fecha, hora) {', 'function estadoClase(estado) {');
  assert.doesNotMatch(fn, /-03:00/);
  assert.match(fn, /Intl\.DateTimeFormat\(/);
  assert.match(fn, /timeZone: ["']America\/Argentina\/Buenos_Aires["']/);
  // Distintas zonas del dispositivo dan el mismo texto para la misma hora de pared.
  const script = [fn, "console.log(fechaLegible('2026-12-17', '23:30'));"].join('\n');
  const esperado = ejecutar(script, 'UTC');
  for (const tz of ['America/Los_Angeles', 'Europe/Madrid', 'Asia/Tokyo', 'America/Argentina/Buenos_Aires']) {
    assert.equal(ejecutar(script, tz), esperado, `TZ=${tz} no debe cambiar el resultado`);
  }
  assert.match(esperado, /23:30/);
  assert.match(esperado, /17/);
});

test('T-01 B-01 · formateadores visibles de index.html fijan America/Argentina/Buenos_Aires', () => {
  const fmtRecarga = extraerFuncion(index, 'function formatearFechaRecarga(valor) {', 'function mostrarErrorHistorial(');
  assert.match(fmtRecarga, /Intl\.DateTimeFormat\(/);
  assert.match(fmtRecarga, /timeZone: 'America\/Argentina\/Buenos_Aires'/);
  const notif = extraerFuncion(index, 'function fechaNotif(iso) {', 'function pintarNotificaciones(');
  assert.match(notif, /timeZone: 'America\/Argentina\/Buenos_Aires'/);
  const fmtDate = extraerFuncion(index, 'function formatDate(dateString) {', 'function formatMoney(value) {');
  assert.match(fmtDate, /Intl\.DateTimeFormat\(/);
  assert.match(fmtDate, /timeZone: 'America\/Argentina\/Buenos_Aires'/);
  assert.match(fmtDate, /weekday: 'long'/);
});

test('T-01 B-01 · formatDate/shortDate conservan el día calendario en cualquier TZ del equipo', () => {
  const parse = extraerFuncion(index, 'function parseFechaCalendario(dateString) {', 'function formatDate(dateString) {');
  const fmt = extraerFuncion(index, 'function formatDate(dateString) {', 'function shortDate(dateString) {');
  const corto = extraerFuncion(index, 'function shortDate(dateString) {', 'function formatMoney(value) {');
  const script = [parse, fmt, corto, "console.log(formatDate('2027-01-01') + '|' + shortDate('2027-01-01'));"].join('\n');
  const esperado = ejecutar(script, 'UTC');
  for (const tz of ['America/Los_Angeles', 'Europe/Madrid', 'Asia/Tokyo', 'America/Argentina/Buenos_Aires']) {
    assert.equal(ejecutar(script, tz), esperado, `TZ=${tz} no debe cambiar el día`);
  }
  assert.match(esperado, /2027/);
});

test('T-01 B-05 · Cerrar semana pide confirmación explícita antes de vaciar la grilla', () => {
  const inicio = index.indexOf("if (tipo === 'limpiar')");
  assert.ok(inicio >= 0, 'falta el handler de presets');
  const bloque = index.slice(inicio, index.indexOf('const bloquear =', inicio));
  const cerrar = bloque.indexOf("if (tipo === 'cerrar')");
  assert.ok(cerrar >= 0, 'falta rama cerrar');
  const rama = bloque.slice(cerrar);
  const confirma = rama.indexOf('pedirConfirmacion(');
  const aplica = rama.indexOf("aplicarPresetHorarios('cerrar')");
  assert.ok(confirma >= 0, 'la rama cerrar debe confirmar');
  assert.ok(aplica > confirma, 'no debe vaciar antes de confirmar');
  assert.match(rama, /Cerrar semana/);
  assert.match(rama, /La grilla quedará vacía y la agenda cerrada/);
});

test('T-01 B-05 · al guardar/publicar una semana vacía sigue pidiendo confirmación', () => {
  const guardar = extraerFuncion(index, 'async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');
  assert.match(guardar, /if \(publicarHorario && horarios\.length === 0\)/);
  assert.match(guardar, /pedirConfirmacion\(/);
  assert.match(guardar, /Publicar semana vacía/);
  assert.match(guardar, /La agenda quedará cerrada; ¿publicar igual\?/);
});
