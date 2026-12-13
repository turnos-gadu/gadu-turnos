'use strict';

/**
 * Enlace público de reserva · /reservar/<slug> por defecto.
 *
 *   · `urlReservaSalon()` arma el link limpio cuando hay slug;
 *   · `urlReservaSlug(slug)` permite armarlo para un slug puntual;
 *   · sin slug se conserva el fallback con `salon` en query;
 *   · `reservar.html?slug=` sigue funcionando (compatibilidad de links viejos).
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const html = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const reservar = readFileSync(join(RAIZ, 'reservar.html'), 'utf8');

function bloque(desde, hasta) {
  const inicio = html.indexOf(desde);
  assert.ok(inicio > 0, `falta ${desde}`);
  const fin = html.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} después de ${desde}`);
  return html.slice(inicio, fin);
}

const urls = bloque('function urlReservaSalon() {', 'function pintarLinkReserva() {');

test('urlReservaSalon · usa /reservar/<slug> cuando hay slug', () => {
  assert.match(urls, /const base = window\.location\.origin \+ '\/reservar';/);
  assert.match(urls, /return base \+ '\/' \+ encodeURIComponent\(contexto\.slug\);/);
});

test('urlReservaSlug · arma el link para un slug puntual', () => {
  assert.match(urls, /function urlReservaSlug\(slug\)/);
  assert.match(urls, /return window\.location\.origin \+ '\/reservar\/' \+ encodeURIComponent\(limpio\);/);
  assert.match(urls, /if \(!limpio\) return urlReservaSalon\(\);/);
});

test('fallback sin slug · conserva /reservar.html con salon', () => {
  assert.match(urls, /window\.location\.origin \+ '\/reservar\.html\?salon=' \+ encodeURIComponent\(contexto\.salonId\)/);
  assert.match(urls, /return window\.location\.origin \+ '\/reservar\.html';/);
});

test('index.html · ya no genera enlaces con reservar.html?slug', () => {
  assert.doesNotMatch(html, /reservar\.html\?slug/);
  assert.match(html, /boton\.setAttribute\('href', urlReservaSlug\(limpio\)\);/);
  assert.match(html, /Tu link público de reservas: \/reservar\/' \+ slug/);
});

test('reservar.html · el path manda y rechaza slugs mezclados', () => {
  assert.match(reservar, /return String\(slugDeRuta\(\) \|\| params\.get\('slug'\) \|\| ''\)\.trim\(\);/);
  assert.match(reservar, /rutaSlug\.toLowerCase\(\) !== querySlug\.toLowerCase\(\)/);
  assert.match(reservar, /mezcla dos salones distintos/);
  assert.match(reservar, /var slug = rutaSlug \|\| querySlug;/);
});
