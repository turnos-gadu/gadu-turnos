'use strict';

/**
 * Tramo 1 legales · Páginas base y enlaces.
 *
 * Verifica que los cuatro documentos existan, no estén noindex y que las
 * páginas públicas/operativas enlacen a las rutas limpias. También controla
 * que el contenido refleje el funcionamiento real: bóveda, soporte 15 min,
 * AAL2, cookies/PWA y atribución.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, existsSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (f) => readFileSync(join(RAIZ, f), 'utf8');
const paginas = ['terminos.html', 'privacidad.html', 'cookies.html', 'aviso-legal.html'];
const docs = Object.fromEntries(paginas.map((p) => [p, leer(p)]));
const index = leer('index.html');
const reservar = leer('reservar.html');
const portal = leer('portal.html');
const admin = leer('admin.html');
const soporte = leer('soporte.html');
const vercel = JSON.parse(leer('vercel.json'));
const sw = leer('sw.js');

test('existen los 4 documentos legales y son indexables', () => {
  for (const p of paginas) {
    assert.ok(existsSync(join(RAIZ, p)), `falta ${p}`);
    assert.match(docs[p], /<html lang="es">/);
    assert.match(docs[p], /<meta name="viewport"/);
    assert.match(docs[p], /<link rel="canonical"/);
    assert.doesNotMatch(docs[p], /<meta name="robots" content="noindex/i);
  }
});

test('términos reflejan bóveda, soporte, AAL2 y GADU Control', () => {
  const t = docs['terminos.html'];
  assert.match(t, /PIN de <strong>4 dígitos<\/strong>/);
  assert.match(t, /5 intentos fallidos/);
  assert.match(t, /15 minutos/);
  assert.match(t, /5 minutos/);
  assert.match(t, /GADU Control/);
  assert.match(t, /AAL2/);
  assert.match(t, /perfil, horarios y reservas/i);
  assert.match(t, /no cifra los datos en reposo/i);
});

test('privacidad incluye datos, soporte, logs y atribución', () => {
  const p = docs['privacidad.html'];
  assert.match(p, /nombre, WhatsApp/i);
  assert.match(p, /IP, user-agent/i);
  assert.match(p, /ref.*utm_source/is);
  assert.match(p, /soporte/i);
  assert.match(p, /no un cifrado de datos en reposo/i);
  assert.match(p, /Ley 25\.326/);
  assert.match(p, /Supabase/);
  assert.match(p, /GADU Control/);
});

test('cookies cubre localStorage, sessionStorage, PWA y terceros', () => {
  const c = docs['cookies.html'];
  assert.match(c, /localStorage/);
  assert.match(c, /sessionStorage/);
  assert.match(c, /Service Worker/);
  assert.match(c, /gadu_atribucion/);
  assert.match(c, /ref/);
  assert.match(c, /UTM/);
  assert.match(c, /no usa cookies publicitarias propias/i);
  assert.match(c, /GADU Control/);
});

test('aviso legal contiene titularidad, IP y límites', () => {
  const a = docs['aviso-legal.html'];
  assert.match(a, /Titularidad/);
  assert.match(a, /Propiedad intelectual/);
  assert.match(a, /Aviso legal/);
  assert.match(a, /responsabilidad/i);
  assert.match(a, /Franco Sebastián Maldonado \(GADU Holding apps\)/);
});

test('datos legales oficiales completos y sin placeholders', () => {
  for (const [nombre, html] of Object.entries(docs)) {
    assert.doesNotMatch(html, /\[A COMPLETAR/, `queda placeholder en ${nombre}`);
    assert.doesNotMatch(html, /\bCUIT\b/, `no debe figurar CUIT en ${nombre}`);
    assert.match(html, /Franco Sebastián Maldonado/);
    assert.match(html, /GADU Holding apps/);
    assert.match(html, /23-30772603-9/);
    assert.match(html, /Lima 766, Alta Gracia, Córdoba, Argentina/);
    assert.match(html, /francofsm84@gmail\.com/);
  }
});

test('legales informan el monitoreo técnico de errores con Sentry', () => {
  const p = docs['privacidad.html'];
  assert.match(p, /Sentry \(Functional Software, Inc\.\)/);
  assert.match(p, /sendDefaultPii: false/);
  assert.match(p, /seguimiento automático de sesiones/);
  assert.match(p, /sanitiza credenciales, tokens, cookies, datos de formularios/);
  assert.match(p, /información de red como la IP/);
  assert.match(p, /Versión 1\.1/);

  const c = docs['cookies.html'];
  assert.match(c, /Sentry \(Functional Software, Inc\.\)/);
  assert.match(c, /No usa cookies publicitarias ni rastreo comportamental\/marketing/);
  assert.match(c, /registro técnico puntual/);
  assert.match(c, /no se usa para publicidad ni para construir perfiles de comportamiento/);

  const t = docs['terminos.html'];
  assert.match(t, /monitoreo técnico de errores mediante Sentry \(Functional Software, Inc\.\)/);
  assert.match(t, /seguridad, el mantenimiento y la continuidad operativa/);

  const a = docs['aviso-legal.html'];
  assert.match(a, /monitoreo técnico de errores con Sentry \(Functional Software, Inc\.\)/);
});

test('las 5 páginas enlazan a las 4 rutas legales', () => {
  for (const html of [index, reservar, portal, admin, soporte]) {
    for (const ruta of ['/terminos', '/privacidad', '/cookies', '/aviso-legal']) {
      assert.match(html, new RegExp(`href="${ruta}"`));
    }
  }
});

test('vercel reescribe las rutas legales limpias', () => {
  const fuentes = vercel.rewrites.map((r) => r.source);
  for (const ruta of ['/terminos', '/privacidad', '/cookies', '/aviso-legal']) {
    assert.ok(fuentes.includes(ruta), `falta rewrite ${ruta}`);
  }
});

test('SW v33 cachea los documentos y sus rutas offline', () => {
  assert.match(sw, /const CACHE = 'gadu-turnos-v35'/);
  for (const archivo of ['terminos.html', 'privacidad.html', 'cookies.html', 'aviso-legal.html', 'legal.css']) {
    assert.match(sw, new RegExp(archivo.replace('.', '\\.')));
  }
  for (const ruta of ['/terminos', '/privacidad', '/cookies', '/aviso-legal']) {
    assert.match(sw, new RegExp(`'${ruta}':`));
  }
});

test('las páginas legales no incluyen balance ni datos financieros', () => {
  const terminos = docs['terminos.html'];
  const privacidad = docs['privacidad.html'];
  // Pueden nombrar "balances" para explicar el bloqueo, pero no mostrar montos.
  assert.doesNotMatch(terminos, /\$\s?\d/);
  assert.doesNotMatch(privacidad, /\$\s?\d/);
});
