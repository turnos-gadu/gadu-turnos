'use strict';

/**
 * Tramo T3 · Service Worker v33.
 *
 * Verifica el contrato del shell/caché:
 *   · CACHE = gadu-turnos-v36 (sin rastro de v30);
 *   · `admin.html` precargado en SHELL;
 *   · fallback offline honesto para /admin.html (nunca la landing `./`);
 *   · la caché de navegaciones no crece con URLs con query.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const sw = readFileSync(join(RAIZ, 'sw.js'), 'utf8');

function listaShell() {
  const inicio = sw.indexOf('const SHELL = [');
  const fin = sw.indexOf('];', inicio);
  assert.ok(inicio > 0 && fin > inicio, 'no se encontró SHELL');
  return sw.slice(inicio, fin);
}

test('T3 · la caché sube a gadu-turnos-v36 y no queda v30', () => {
  assert.match(sw, /const CACHE = 'gadu-turnos-v36';/);
  assert.doesNotMatch(sw, /gadu-turnos-v30/);
});

test('T3 · admin.html entra en el precache del shell', () => {
  const shell = listaShell();
  assert.match(shell, /'admin\.html'/);
  assert.match(shell, /'index\.html'/);
  assert.match(shell, /'reservar\.html'/);
  assert.match(shell, /'portal\.html'/);
});

test('T3 · el fallback de /admin.html usa la copia de admin, no la landing', () => {
  assert.match(sw, /const RUTAS_OFFLINE = \{/);
  assert.match(sw, /'\/admin\.html': 'admin\.html'/);
  assert.match(sw, /'\/reservar': 'reservar\.html'/);
  assert.match(sw, /'\/portal\.html': 'portal\.html'/);
  assert.match(sw, /function rutaOffline\(pathname\)/);
  assert.match(sw, /caches\.match\(respaldoOffline\)/);
  // Ya no se devuelve `./` a ciegas para cualquier navegación.
  assert.doesNotMatch(sw, /caches\.match\('\.\/'\)/);
});

test('T3 · sin conexión muestra una página honesta, no la landing', () => {
  assert.match(sw, /function paginaSinConexion\(\)/);
  assert.match(sw, /Sin conexión/);
  assert.match(sw, /return paginaSinConexion\(\);/);
});

test('T3 · la caché de navegaciones no crece con queries', () => {
  assert.match(sw, /const sePuedeCachear = esRutaShellExacta\(url\.pathname\) && url\.search === '';/);
  assert.match(sw, /if \(respuesta && respuesta\.ok && sePuedeCachear\)/);
});

test('T3 · se conservan las reglas base del SW', () => {
  assert.match(sw, /self\.skipWaiting\(\)/);
  assert.match(sw, /self\.clients\.claim\(\)/);
  assert.match(sw, /const EXCLUDE_FROM_CACHE = \['manifest\.json'\];/);
  assert.match(sw, /if \(peticion\.method !== 'GET'\) return;/);
  assert.match(sw, /peticion\.url\.indexOf\(self\.location\.origin\) !== 0/);
});
