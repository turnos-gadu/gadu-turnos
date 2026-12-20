'use strict';

/**
 * Branding GADU Turnos: emblema naranja/teal, favicon, PWA, OG y limpieza.
 * No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, existsSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const existe = (ruta) => existsSync(join(RAIZ, ruta));
const pngSize = (ruta) => {
  const b = readFileSync(join(RAIZ, ruta));
  return [b.readUInt32BE(16), b.readUInt32BE(20)];
};

const index = leer('index.html');
const admin = leer('admin.html');
const reservar = leer('reservar.html');
const portal = leer('portal.html');
const soporte = leer('soporte.html');
const sw = leer('sw.js');
const manifest = leer('manifest.json');

test('branding · emblema maestro y derivados existen con dimensiones correctas', () => {
  assert.ok(existe('gadu-turnos-emblem.png'));
  assert.deepEqual(pngSize('gadu-turnos-emblem.png'), [1000, 1000]);
  const esperados = {
    'favicon-16.png': [16, 16],
    'favicon-32.png': [32, 32],
    'apple-touch-icon.png': [180, 180],
    'icon-192.png': [192, 192],
    'icon-512.png': [512, 512],
    'icon-maskable-512.png': [512, 512],
    'og-gadu-turnos.png': [1200, 630]
  };
  Object.entries(esperados).forEach(([archivo, size]) => {
    assert.ok(existe(archivo), `falta ${archivo}`);
    assert.deepEqual(pngSize(archivo), size, `tamaño de ${archivo}`);
  });
});

test('branding · se retiraron los wordmarks y el wordmark viejo quedó archivado', () => {
  assert.equal(existe('logo azul gadu para fondo blanco.png'), false);
  assert.equal(existe('logo blanco gadu para fondo oscuro.png'), false);
  assert.equal(existe('favicon web.png'), false);
  assert.ok(existe('_brand/old/favicon web.png'));
  assert.equal(existe('favicon exagonal.png'), false);
  assert.equal(existe('logo nuevo gadu turnos_transparent.png'), false);
});

test('branding · no quedan referencias viejas en vistas, JS, SW ni manifest', () => {
  const superficies = [index, admin, reservar, portal, soporte, sw, manifest, leer('generate-icons.js')];
  superficies.forEach((texto) => {
    assert.doesNotMatch(texto, /logo azul gadu para fondo blanco|logo blanco gadu para fondo oscuro/);
    assert.doesNotMatch(texto, /favicon web\.png|favicon exagonal\.png|logo nuevo gadu turnos_transparent/);
  });
  assert.match(index, /og-gadu-turnos\.jpg\?v=9/);
  assert.doesNotMatch(index, /icon-512\.png\?v=7/);
});

test('branding · index, reservar, portal, soporte y admin usan el emblema', () => {
  [index, admin, reservar, portal, soporte].forEach((html) => {
    assert.match(html, /gadu-turnos-emblem\.png/);
    assert.match(html, /gadu-emblem-plate/);
  });
  assert.match(index, /summary_large_image/);
  assert.match(reservar, /property="og:image"/);
  assert.match(reservar, /summary_large_image/);
  assert.match(reservar, /og-gadu-turnos\.jpg\?v=9/);
});

test('branding · manifest, SW y generador quedan alineados', () => {
  assert.match(manifest, /favicon-16\.png\?v=8/);
  assert.match(manifest, /icon-maskable-512\.png\?v=8/);
  assert.match(sw, /const CACHE = 'gadu-turnos-v37';/);
  assert.match(sw, /'gadu-turnos-emblem\.png'/);
  assert.match(sw, /'og-gadu-turnos\.jpg'/);
  assert.doesNotMatch(sw, /logo azul gadu|logo blanco gadu/);
  assert.match(leer('generate-icons.py'), /gadu-turnos-emblem\.png/);
  assert.match(leer('generate-icons.py'), /og-gadu-turnos\.jpg/);
  assert.match(leer('generate-icons.js'), /generate-icons\.py/);
});
