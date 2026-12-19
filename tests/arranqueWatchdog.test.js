'use strict';

/**
 * Arranque / watchdog del splash (GADU Turnos · index.html).
 *
 * Verifica contratos de origen (sin red, sin Supabase, sin navegador):
 *   Â· timeout de 3 s libera authEnProgreso antes de mostrarLogin('');
 *   Â· dbReady resuelve incluso cuando IndexedDB queda bloqueada (onblocked);
 *   Â· watchdog de arranque (18 s) libera candados y oculta el telÃ³n si la
 *     app no terminÃ³ de cargar, con guarda de estado ya resuelto.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');

test('arranque Â· timeout de 3 s resetea authEnProgreso antes de mostrarLogin', () => {
  const inicio = index.indexOf('async function iniciarAuth()');
  assert.ok(inicio > 0, 'no se encontrÃ³ iniciarAuth');
  const bloque = index.slice(inicio);
  // authResuelta y authEnProgreso se ponen en false antes de mostrarLogin('')
  assert.match(bloque, /authResuelta\s*=\s*true;/);
  assert.match(bloque, /authEnProgreso\s*=\s*false;/);
  assert.match(bloque, /mostrarLogin\(''\);/);
  // Orden: authEnProgreso=false aparece ANTES del mostrarLogin('')
  const iReset = bloque.indexOf('authEnProgreso = false');
  const iMostrar = bloque.indexOf("mostrarLogin('')");
  assert.ok(iMostrar > iReset && iReset >= 0, 'authEnProgreso=false debe ir antes de mostrarLogin()');
});

test('arranque Â· dbReady resuelve sin onsuccess cuando IndexedDB estÃ¡ bloqueada', () => {
  const inicio = index.indexOf('const dbReady = new Promise(function(resolve) {');
  const fin = index.indexOf('});', inicio) + '});'.length;
  const bloque = index.slice(inicio, fin);
  assert.ok(inicio > 0, 'no se encontrÃ³ dbReady');
  assert.match(bloque, /request\.onerror\s*=\s*function\(event\)\s*\{/);
  assert.match(bloque, /request\.onblocked\s*=\s*function\(\)\s*\{/);
  assert.match(bloque, /resolve\(null\);/);
  assert.match(bloque, /otra pestaña impide la apertura/);
});

test('arranque · watchdog de 18 s chequea el telón visible y libera candados', () => {
  const inicio = index.indexOf('async function iniciarApp(session) {');
  assert.ok(inicio > 0, 'no se encontró iniciarApp');
  const bloque = index.slice(inicio);
  // watchdog con temporizador de 18 s
  assert.match(bloque, /var watchdogArranque\s*=\s*setTimeout\(function\s*\(\)\s*\{/);
  assert.match(bloque, /18000\);/);

  const wStart = bloque.indexOf('var watchdogArranque');
  const wEnd = bloque.indexOf('}, 18000);', wStart) + '}, 18000);'.length;
  assert.ok(wStart >= 0 && wEnd > wStart, 'no se encontró el callback del watchdog');
  const watchdog = bloque.slice(wStart, wEnd);

  // T-02: la guarda es la visibilidad real del telón, no las clases del body.
  assert.match(watchdog, /getElementById\('pantalla-carga'\)/);
  assert.match(watchdog, /classList\.contains\('oculto'\)/);
  assert.doesNotMatch(watchdog, /classList\.contains\('app-lista'\)/);
  assert.doesNotMatch(watchdog, /classList\.contains\('login-listo'\)/);

  // Invalida la corrida colgada, libera candados, oculta el telón y avisa.
  assert.match(watchdog, /cuentaEpoch \+= 1;/);
  assert.match(watchdog, /authEnProgreso\s*=\s*false;/);
  assert.match(watchdog, /appIniciada\s*=\s*false;/);
  assert.match(watchdog, /ocultarPantallaCarga\(\);/);
  assert.match(watchdog, /mostrarLogin\('La agenda tard/);
  assert.match(watchdog, /demasiado en cargar/);
});

test('arranque · pasos críticos tienen timeout acotado con Promise.race', () => {
  const hStart = index.indexOf('function conTimeoutArranque(');
  const hEnd = index.indexOf('async function arrancar(', hStart);
  assert.ok(hStart > 0 && hEnd > hStart, 'falta conTimeoutArranque');
  const helper = index.slice(hStart, hEnd);
  assert.match(helper, /Promise\.race\(/);
  assert.match(helper, /setTimeout\(/);
  assert.match(helper, /clearTimeout\(/);

  const aStart = index.indexOf('async function arrancar(columnasListas) {');
  const aEnd = index.indexOf('async function iniciarApp(session) {', aStart);
  assert.ok(aStart > 0 && aEnd > aStart, 'falta arrancar');
  const arrancar = index.slice(aStart, aEnd);
  assert.match(arrancar, /conTimeoutArranque\(columnasListas \|\| detectarColumnas\(\), 12000, 'detectarColumnas'\)/);
  assert.match(arrancar, /conTimeoutArranque\(cargarTodo\(\), 12000, 'cargarTodo'\)/);
  assert.match(arrancar, /conTimeoutArranque\(loadAppointments\(\), 12000, 'loadAppointments'\)/);

  const iStart = index.indexOf('async function iniciarApp(session) {');
  const iEnd = index.indexOf('// I51', iStart);
  const iniciar = index.slice(iStart, iEnd);
  assert.match(iniciar, /conTimeoutArranque\(paletasListas, 12000, 'paletasListas'\)/);
});
