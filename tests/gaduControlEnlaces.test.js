'use strict';

/**
 * Enlaces de Ajustes → GADU Control (Landing y Catálogo).
 *
 * Los botones deben abrir el editor de la dueña, no la landing comercial:
 *   · Página Web / Landing → /mi-pagina?origen=turnos
 *   · Catálogo             → /productos?origen=turnos
 *
 * Pasan por /login?origen=turnos&modulo=...&next=... para que:
 *   · con sesión, Control redirija directo al editor;
 *   · sin sesión, el login (Google) vuelva al editor.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const html = readFileSync(join(RAIZ, 'index.html'), 'utf8');

function hrefDe(id) {
  const patron = new RegExp(`id="${id}"[^>]*href="([^"]+)"`);
  const fila = html.match(patron);
  assert.ok(fila, `falta el enlace ${id}`);
  return fila[1];
}

test('Landing · abre /mi-pagina vía login con next', () => {
  const href = hrefDe('gadu-control-landing');
  assert.match(href, /^https:\/\/gaducontrol\.vercel\.app\/login\?/);
  assert.match(href, /modulo=landing/);
  assert.match(href, /next=%2Fmi-pagina%3Forigen%3Dturnos/);
  assert.doesNotMatch(href, /\/inicio/);
});

test('Catálogo · abre /productos vía login con next', () => {
  const href = hrefDe('gadu-control-catalogo');
  assert.match(href, /^https:\/\/gaducontrol\.vercel\.app\/login\?/);
  assert.match(href, /modulo=catalogo/);
  assert.match(href, /next=%2Fproductos/);
  assert.doesNotMatch(href, /\/inicio/);
});

test('gaduControlUrl · agrega next según el módulo pedido', () => {
  assert.match(html, /url\.searchParams\.set\(\s*'next',\s*modulo === 'catalogo' \? '\/productos' : '\/mi-pagina\?origen=turnos'\s*\)/);
  assert.match(html, /url\.searchParams\.set\('modulo', modulo\)/);
  assert.match(html, /const modulo = opcionesActuales\.modulo === 'catalogo' \? 'catalogo' : 'landing';/);
});

test('pintarGaduControl · usa el módulo correcto para cada tarjeta', () => {
  assert.match(html, /landing\.href = gaduControlUrl\(\{ modulo: 'landing' \}\)/);
  assert.match(html, /catalogo\.href = gaduControlUrl\(\{ modulo: 'catalogo' \}\)/);
});
