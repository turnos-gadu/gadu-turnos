'use strict';

/**
 * Causa 3 · destrabe pre-watchdog (GADU Turnos).
 *
 *   - sw.js: la navegacion usa AbortController con timeout de 8 s; al abortar
 *     cae al respaldo en cache en vez de quedar esperando la red.
 *   - index.html: watchdog temprano inline, posterior al telon y sin esperar
 *     DOMContentLoaded ni los scripts defer de CDN; ofrece recargar y limpiar
 *     cache/SW si el arranque supera el plazo.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const sw = readFileSync(join(RAIZ, 'sw.js'), 'utf8');

test('sw.js · la navegacion usa AbortController con timeout de 8 a 10 s', () => {
  const m = sw.match(/const TIMEOUT_NAVEGACION_MS = (\d+);/);
  assert.ok(m, 'falta TIMEOUT_NAVEGACION_MS');
  const ms = Number(m[1]);
  assert.ok(ms >= 8000 && ms <= 10000, 'el timeout de navegacion debe ser de 8 a 10 s, es ' + ms);

  const inicio = sw.indexOf('const esNavegacion = peticion.mode ===');
  const fin = sw.indexOf('evento.respondWith(', inicio);
  assert.ok(inicio > 0 && fin > inicio, 'no se encontro el tramo de navegacion del fetch');
  const bloque = sw.slice(inicio, fin);
  assert.match(bloque, /if \(esNavegacion\) \{/);
  assert.match(bloque, /new AbortController\(\)/);
  assert.match(bloque, /opciones\.signal = controlador\.signal;/);
  assert.match(bloque, /controlador\.abort\(\)/);
  assert.match(bloque, /TIMEOUT_NAVEGACION_MS/);
});

test('sw.js · al abortar la navegacion cae al respaldo en cache y limpia el timer', () => {
  const inicio = sw.indexOf('evento.respondWith(');
  assert.ok(inicio > 0, 'no se encontro respondWith');
  const bloque = sw.slice(inicio);
  const limpiezas = (bloque.match(/clearTimeout\(temporizadorNavegacion\)/g) || []).length;
  assert.ok(limpiezas >= 2, 'debe limpiar el timer tanto en exito como en error');
  assert.match(
    bloque,
    /\.catch\(function\(\) \{\s*if \(temporizadorNavegacion\) clearTimeout\(temporizadorNavegacion\);\s*return caches\.match\(peticion\)/
  );
  // El respaldo offline honesto sigue estando.
  assert.match(bloque, /return caches\.match\(respaldoOffline\)/);
  assert.match(bloque, /return paginaSinConexion\(\);/);
});

test('index · watchdog temprano es inline, va despues del telon y no depende de DOMContentLoaded', () => {
  const etiqueta = '<script id="watchdog-carga-temprano">';
  const inicio = index.indexOf(etiqueta);
  assert.ok(inicio > 0, 'falta el script watchdog-carga-temprano');
  assert.ok(index.indexOf('<div id="pantalla-carga"') < inicio, 'el watchdog debe ir despues del telon');
  const fin = index.indexOf('</script>', inicio);
  assert.ok(fin > inicio, 'no cierra el script del watchdog');
  const bloque = index.slice(inicio, fin);
  const apertura = bloque.slice(0, bloque.indexOf('>') + 1);
  assert.doesNotMatch(apertura, /\bsrc=/);
  assert.doesNotMatch(apertura, /\b(defer|async)\b/);
  assert.doesNotMatch(bloque, /DOMContentLoaded/);
});

test('index · watchdog temprano se dispara antes del de 18 s y muestra recuperacion', () => {
  const etiqueta = '<script id="watchdog-carga-temprano">';
  const inicio = index.indexOf(etiqueta);
  const fin = index.indexOf('</script>', inicio);
  const bloque = index.slice(inicio, fin);

  const m = bloque.match(/var CARGA_WATCHDOG_MS = (\d+);/);
  assert.ok(m, 'falta CARGA_WATCHDOG_MS');
  const ms = Number(m[1]);
  assert.ok(ms >= 8000 && ms < 18000, 'el watchdog temprano debe disparar antes del de iniciarApp (18 s)');

  assert.match(bloque, /setTimeout\(function \(\) \{/);
  assert.match(bloque, /'pantalla-carga'/);
  assert.match(bloque, /classList\.contains\('oculto'\)/);
  assert.match(bloque, /'app-lista'/);
  assert.match(bloque, /'login-listo'/);
  assert.match(bloque, /carga-recuperacion/);
  assert.match(bloque, /data-accion="recargar"/);
  assert.match(bloque, /data-accion="limpiar"/);
  assert.match(bloque, /location\.reload\(\)/);
  assert.match(bloque, /caches\.delete\(/);
  assert.match(bloque, /getRegistrations\(/);
  assert.match(bloque, /unregister\(\)/);
  // El aviso tiene estilos propios en la hoja inline del telon.
  assert.match(index, /\.carga-recuperacion \{/);
});
