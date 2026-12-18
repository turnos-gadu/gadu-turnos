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

test('arranque Â· watchdog de 18 s libera candados y oculta telÃ³n si la app no carga', () => {
  const inicio = index.indexOf('async function iniciarApp(session) {');
  assert.ok(inicio > 0, 'no se encontrÃ³ iniciarApp');
  const bloque = index.slice(inicio);
  // watchdog con temporizador de 18 s
  assert.match(bloque, /var watchdogArranque\s*=\s*setTimeout\(function\s*\(\)\s*\{/);
  assert.match(bloque, /18000\);/);
  // guarda: si ya estÃ¡ en app-lista o login-listo, no actÃºa
  assert.match(bloque, /app-lista/);
  assert.match(bloque, /login-listo/);
  // libera candados y oculta telÃ³n
  assert.match(bloque, /authEnProgreso\s*=\s*false;/);
  assert.match(bloque, /appIniciada\s*=\s*false;/);
  assert.match(bloque, /ocultarPantallaCarga\(\);/);
  assert.match(bloque, /mostrarLogin\('La agenda tard/);
  assert.match(bloque, /demasiado en cargar/);
});
