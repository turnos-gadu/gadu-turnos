'use strict';

/**
 * CSP de GADU Turnos: todos los scripts externos deben estar permitidos por
 * script-src y connect-src; también se revisan hojas de estilo e imágenes.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, readdirSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const vercel = JSON.parse(readFileSync(join(RAIZ, 'vercel.json'), 'utf8'));
const csp = vercel.headers
  .find((h) => h.source === '/(.*)').headers
  .find((h) => h.key === 'Content-Security-Policy').value;

function directiva(nombre) {
  const partes = csp.split(';').map((p) => p.trim()).filter(Boolean);
  const encontrada = partes.find((p) => p.split(/\s+/)[0] === nombre);
  return encontrada ? encontrada.split(/\s+/).slice(1) : [];
}

function dominioPermitido(host, directivaCsp) {
  return directivaCsp.some((token) => {
    if (token === "'self'") return false;
    if (token === "https:") return true;
    const limpio = token.replace(/^https?:\/\//, "").replace(/\/$/, "");
    if (limpio.startsWith("*.")) return host.endsWith(limpio.slice(1));
    return host === limpio;
  });
}

function recursos(tipos) {
  const encontrados = [];
  for (const archivo of readdirSync(RAIZ).filter((f) => f.endsWith('.html'))) {
    const html = readFileSync(join(RAIZ, archivo), 'utf8');
    for (const regex of tipos) {
      regex.lastIndex = 0;
      let m;
      while ((m = regex.exec(html))) {
        try {
          const url = new URL(m[1]);
          encontrados.push({ archivo, host: url.hostname });
        } catch (error) { /* ignorar URLs relativas */ }
      }
    }
  }
  return encontrados;
}

const scripts = recursos([/<script\b[^>]*\bsrc\s*=\s*["'](https?:\/\/[^"']+)["']/gi]);
const estilos = recursos([/<link\b[^>]*\brel\s*=\s*["']stylesheet["'][^>]*\bhref\s*=\s*["'](https?:\/\/[^"']+)["']/gi,
  /<link\b[^>]*\bhref\s*=\s*["'](https?:\/\/[^"']+)["'][^>]*\brel\s*=\s*["']stylesheet["']/gi]);
const imagenes = recursos([/<img\b[^>]*\bsrc\s*=\s*["'](https?:\/\/[^"']+)["']/gi]);

test('CSP permite todos los dominios de los <script src> externos', () => {
  assert.ok(scripts.length > 0, 'debe haber scripts externos');
  const scriptSrc = directiva('script-src');
  const connectSrc = directiva('connect-src');
  for (const { archivo, host } of scripts) {
    assert.ok(dominioPermitido(host, scriptSrc), `${archivo}: script-src no permite ${host}`);
    assert.ok(dominioPermitido(host, connectSrc), `${archivo}: connect-src no permite ${host}`);
  }
});

test('CSP permite las hojas de estilo y las imágenes externas usadas', () => {
  const styleSrc = directiva('style-src');
  const imgSrc = directiva('img-src');
  for (const { archivo, host } of estilos) {
    assert.ok(dominioPermitido(host, styleSrc), `${archivo}: style-src no permite ${host}`);
  }
  for (const { archivo, host } of imagenes) {
    assert.ok(dominioPermitido(host, imgSrc), `${archivo}: img-src no permite ${host}`);
  }
});

test('CSP mantiene Sentry ingest, Supabase y los CDN de source maps', () => {
  const connectSrc = directiva('connect-src');
  for (const host of ['cdn.jsdelivr.net', 'cdnjs.cloudflare.com', 'wppleywdprvdlbajeubl.supabase.co', 'example.ingest.sentry.io', 'example.ingest.us.sentry.io']) {
    assert.ok(dominioPermitido(host, connectSrc), `connect-src no permite ${host}`);
  }
});

test('index define el helper $ que usan bóveda y soporte', () => {
  const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
  assert.match(index, /function \$\(id\)\s*\{\s*return document\.getElementById\(id\);\s*\}/);
});
