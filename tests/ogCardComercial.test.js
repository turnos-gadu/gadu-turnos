'use strict';

/**
 * OG comercial 1200×630 de GADU Turnos.
 * Verifica la tarjeta JPG optimizada, los metadatos sociales y el precacheo.
 * Pruebas estáticas: no tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, existsSync, statSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const RUTA_JPG = join(RAIZ, 'og-gadu-turnos.jpg');

const index = leer('index.html');
const reservar = leer('reservar.html');
const sw = leer('sw.js');
const generador = leer('generate-icons.py');

function jpegSize(buf) {
  assert.equal(buf[0], 0xFF, 'magic JPEG 0xFF');
  assert.equal(buf[1], 0xD8, 'magic JPEG 0xD8');
  let i = 2;
  while (i + 3 < buf.length) {
    if (buf[i] !== 0xFF) { i += 1; continue; }
    const marker = buf[i + 1];
    if (marker === 0xFF) { i += 1; continue; }
    if (marker === 0xD8 || marker === 0x01 || (marker >= 0xD0 && marker <= 0xD7)) { i += 2; continue; }
    const largo = buf.readUInt16BE(i + 2);
    if (marker >= 0xC0 && marker <= 0xCF && marker !== 0xC4 && marker !== 0xC8 && marker !== 0xCC) {
      return { width: buf.readUInt16BE(i + 7), height: buf.readUInt16BE(i + 5) };
    }
    i += 2 + largo;
  }
  throw new Error('JPEG sin marcador SOF');
}

test('OG comercial · tarjeta JPG 1200×630 optimizada (< 300 KB)', () => {
  assert.ok(existsSync(RUTA_JPG), 'falta og-gadu-turnos.jpg');
  const buf = readFileSync(RUTA_JPG);
  const bytes = statSync(RUTA_JPG).size;
  assert.deepEqual(jpegSize(buf), { width: 1200, height: 630 });
  assert.ok(bytes > 10 * 1024, `la tarjeta parece vacía (${bytes} bytes)`);
  assert.ok(bytes < 300 * 1024, `la tarjeta supera 300 KB (${bytes} bytes)`);
  assert.equal(buf[buf.length - 2], 0xFF, 'cierre JPEG');
  assert.equal(buf[buf.length - 1], 0xD9, 'cierre JPEG');
});

test('OG comercial · index y reservar usan og:image y twitter:image .jpg?v=9 con summary_large_image', () => {
  for (const [nombre, html] of [['index.html', index], ['reservar.html', reservar]]) {
    assert.match(html, /<meta property="og:image" content="https:\/\/gaduturnos\.vercel\.app\/og-gadu-turnos\.jpg\?v=9">/, nombre + ': og:image');
    assert.match(html, /<meta name="twitter:image" content="https:\/\/gaduturnos\.vercel\.app\/og-gadu-turnos\.jpg\?v=9">/, nombre + ': twitter:image');
    assert.match(html, /<meta property="og:image:type" content="image\/jpeg">/, nombre + ': tipo jpeg');
    assert.match(html, /<meta property="og:image:width" content="1200">/, nombre + ': ancho');
    assert.match(html, /<meta property="og:image:height" content="630">/, nombre + ': alto');
    assert.match(html, /<meta name="twitter:card" content="summary_large_image">/, nombre + ': summary_large_image');
    assert.match(html, /<meta property="og:image:alt"/, nombre + ': og:image:alt');
    assert.match(html, /<meta name="twitter:image:alt"/, nombre + ': twitter:image:alt');
    assert.doesNotMatch(html, /og-gadu-turnos\.png/, nombre + ': no debe quedar referencia a la tarjeta PNG vieja');
  }
});

test('OG comercial · sw.js precachea la tarjeta nueva y sube CACHE a v37', () => {
  assert.match(sw, /const CACHE = 'gadu-turnos-v37';/);
  assert.match(sw, /'og-gadu-turnos\.jpg'/);
  assert.doesNotMatch(sw, /'og-gadu-turnos\.png'/);
});

test('OG comercial · generador reproducible con titular y mockup de agenda/reserva', () => {
  assert.match(generador, /og-gadu-turnos\.jpg/);
  assert.match(generador, /"JPEG"/);
  assert.match(generador, /300 \* 1024/);
  assert.match(generador, /Tu agenda llena\./);
  assert.match(generador, /Sin enredos\./);
  assert.match(generador, /RESERVA ONLINE/);
  assert.match(generador, /Agenda/);
});
