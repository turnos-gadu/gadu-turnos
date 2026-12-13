'use strict';

/**
 * Tramos A+B+C · /reservar/<slug>.
 *
 *   · `vercel.json` reescribe /reservar/:slug (y con barra final) a reservar.html;
 *   · `reservar.html` lee el slug del path cuando no viene por query y usa
 *     assets absolutos para que /reservar/<slug> no rompa CSS/logos;
 *   · `sw.js` v27 mapea /reservar/<slug> al shell de reservas para el fallback
 *     offline, pero NO cachea una entrada por slug.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const html = readFileSync(join(RAIZ, 'reservar.html'), 'utf8');
const sw = readFileSync(join(RAIZ, 'sw.js'), 'utf8');
const vercel = JSON.parse(readFileSync(join(RAIZ, 'vercel.json'), 'utf8'));

test('vercel.json · reescribe /reservar y /reservar/:slug a reservar.html', () => {
  assert.ok(Array.isArray(vercel.rewrites), 'falta rewrites');
  const destinos = vercel.rewrites.map((r) => `${r.source} -> ${r.destination}`);
  assert.ok(destinos.includes('/reservar -> /reservar.html'), destinos.join(' | '));
  assert.ok(destinos.includes('/reservar/ -> /reservar.html'), destinos.join(' | '));
  assert.ok(destinos.includes('/reservar/:slug -> /reservar.html'), destinos.join(' | '));
  assert.ok(destinos.includes('/reservar/:slug/ -> /reservar.html'), destinos.join(' | '));
});

test('reservar.html · acepta slug por path y mantiene el query', () => {
  assert.match(html, /function slugDeRuta\(\)/);
  assert.ok(html.includes('/^\\/reservar\\/([^/]+)\\/?$/'), 'falta el regex de path');
  assert.match(html, /decodeURIComponent\(m\[1\]\)/);
  assert.match(html, /function slugReserva\(\)/);
  assert.match(html, /slugDeRuta\(\) \|\| params\.get\('slug'\)/);
  assert.match(html, /var slug = rutaSlug \|\| querySlug;/);
  assert.match(html, /return slugReserva\(\) \|\| 'default';/);
});

test('reservar.html · assets absolutos para /reservar/<slug>', () => {
  assert.match(html, /href="\/gadu-temas\.css"/);
  assert.match(html, /href="\/index\.html"/);
  assert.match(html, /src="\/logo azul gadu para fondo blanco\.png"/);
  assert.match(html, /src="\/logo blanco gadu para fondo oscuro\.png"/);
  assert.match(html, /logoEl\.src = '\/icon-192\.png';/);
  assert.doesNotMatch(html, /href="gadu-temas\.css"/);
  assert.doesNotMatch(html, /href="index\.html"/);
});

test('sw.js · /reservar/<slug> y /reservar caen al shell de reservas', () => {
  assert.match(sw, /const CACHE = 'gadu-turnos-v31';/);
  assert.doesNotMatch(sw, /gadu-turnos-v30/);
  assert.ok(sw.includes('/^\\/reservar\\/[^/]+$/'), 'falta el prefijo /reservar/<slug>');
  assert.match(sw, /return 'reservar\.html';/);
});

test('sw.js · precachea portal.html y el shell base /reservar', () => {
  assert.match(sw, /'portal\.html'/);
  assert.match(sw, /'\/portal\.html': 'portal\.html'/);
  assert.match(sw, /'\/reservar': 'reservar\.html'/);
});

test('sw.js · no cachea una entrada por slug', () => {
  assert.match(sw, /function esRutaShellExacta\(pathname\)/);
  assert.match(sw, /hasOwnProperty\.call\(RUTAS_OFFLINE, limpia\)/);
  assert.match(sw, /const sePuedeCachear = esRutaShellExacta\(url\.pathname\) && url\.search === '';/);
});
