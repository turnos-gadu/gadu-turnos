'use strict';

/**
 * Carga · thinking-orbs en el splash de index.html.
 * Pruebas estáticas: verifican cableado y fallback, no navegador real.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, existsSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const index = leer('index.html');
const loader = leer('vendor/thinking-orbs-splash.js');
const sw = leer('sw.js');

test('thinking-orbs instalado como dependencia y engine vendorizado', () => {
  const pkg = JSON.parse(leer('package.json'));
  assert.match(pkg.dependencies['thinking-orbs'], /^0\.3\.1$/);
  assert.ok(existsSync(join(RAIZ, 'vendor', 'thinking-orbs', 'engine.es.js')));
  assert.ok(existsSync(join(RAIZ, 'vendor', 'thinking-orbs.LICENSE.txt')));
  const engine = leer('vendor/thinking-orbs/engine.es.js');
  assert.match(engine, /export\s*\{/);
  assert.match(engine, /resolvePreset|MODE_DRAWS/);
});

test('index.html monta el canvas del orb en #pantalla-carga con fallback spinner', () => {
  assert.match(index, /<canvas[^>]+id="orb-carga"[^>]+class="carga-orb/);
  assert.match(index, /<div[^>]+id="carga-spinner"[^>]+class="carga-spinner/);
  assert.match(index, /<script type="module" src="\/vendor\/thinking-orbs-splash\.js">/);
  assert.match(index, /\.carga-orb\s*\{[^}]*width:\s*64px/);
  assert.match(index, /\.carga-orb\.oculto\s*\{\s*display:\s*none;/);
});

test('el loader usa el engine React-free, con tamaño 64 y estado working', () => {
  assert.match(loader, /import\s*\{[^}]*resolvePreset[^}]*MODE_DRAWS[^}]*\}\s*from\s*['"]\.\/thinking-orbs\/engine\.es\.js['"]/s);
  assert.match(loader, /ORB_STATE\s*=\s*'working'/);
  assert.match(loader, /ORB_SIZE\s*=\s*64/);
  assert.match(loader, /resolvePreset\(ORB_STATE,\s*ORB_SIZE\)/);
  assert.match(loader, /MODE_DRAWS\[preset\.mode\]/);
  assert.match(loader, /getContext\('2d'\)/);
  assert.match(loader, /devicePixelRatio/);
  assert.match(loader, /carga-orb|orb-carga/);
});

test('el loader respeta tema, movimiento reducido y visibilidad del telón', () => {
  assert.match(loader, /data-theme/);
  assert.match(loader, /prefers-reduced-motion:\s*reduce/);
  assert.match(loader, /0\.6/);
  assert.match(loader, /visibilitychange/);
  assert.match(loader, /MutationObserver/);
  assert.match(loader, /classList\.contains\('oculto'\)/);
  assert.match(loader, /requestAnimationFrame/);
});

test('el SW precachea el loader/engine y sube la versión de caché', () => {
  assert.match(sw, /'vendor\/thinking-orbs\/engine\.es\.js'/);
  assert.match(sw, /'vendor\/thinking-orbs-splash\.js'/);
  assert.match(sw, /const CACHE = 'gadu-turnos-v37';/);
});
