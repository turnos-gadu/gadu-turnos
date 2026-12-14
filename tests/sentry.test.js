'use strict';

/**
 * Sentry browser: sanitización, DSN fuera del código, CSP y carga local.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, existsSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (f) => readFileSync(join(RAIZ, f), 'utf8');
const init = require(join(RAIZ, 'sentry-init.js'));

test('sanitizeEvent elimina secretos, PII, query strings y datos de formulario', () => {
  const event = {
    user: { email: 'ana@example.com', ip_address: '1.2.3.4', name: 'Ana' },
    request: {
      url: 'https://gaduturnos.vercel.app/reservar?email=ana@example.com&token=abc123',
      headers: {
        Authorization: 'Bearer secreto',
        Cookie: 'sid=1',
        'X-Api-Key': 'clave',
        'User-Agent': 'test-agent'
      },
      data: { telefono: '3547123456' },
      cookies: { sid: '1' },
      query_string: 'token=abc123'
    },
    extra: {
      email: 'ana@example.com',
      telefono: '+54 9 3547 123456',
      nombre: 'Ana',
      token: 'abc123',
      support_code: '123456',
      safe: 'ok'
    },
    breadcrumbs: [{
      category: 'ui.click',
      message: 'click en ana@example.com',
      data: { password: 'secreto', email: 'ana@example.com' }
    }],
    message: 'Error de contacto ana@example.com 3547123456 CUIL 23-30772603-9',
    exception: {
      values: [{
        type: 'Error',
        value: 'fallo para ana@example.com',
        stacktrace: { frames: [{ filename: 'https://gaduturnos.vercel.app/app.js?token=abc123' }] }
      }]
    }
  };

  const clean = init.sanitizeEvent(event);
  const serializado = JSON.stringify(clean);

  assert.equal(clean.user, undefined);
  assert.equal(clean.request.data, undefined);
  assert.equal(clean.request.cookies, undefined);
  assert.equal(clean.request.query_string, undefined);
  assert.doesNotMatch(serializado, /ana@example\.com/);
  assert.doesNotMatch(serializado, /3547123456/);
  assert.doesNotMatch(serializado, /23-30772603-9/);
  assert.doesNotMatch(serializado, /secreto/);
  assert.doesNotMatch(serializado, /abc123/);
  assert.doesNotMatch(serializado, /123456/);
  assert.equal(clean.request.headers.Authorization, undefined);
  assert.equal(clean.request.headers.Cookie, undefined);
  assert.equal(clean.request.headers['X-Api-Key'], undefined);
  assert.equal(clean.extra.email, undefined);
  assert.equal(clean.extra.telefono, undefined);
  assert.equal(clean.extra.nombre, undefined);
  assert.equal(clean.extra.support_code, undefined);
  assert.equal(clean.extra.safe, 'ok');
  assert.equal(clean.breadcrumbs[0].data, undefined);
  assert.doesNotMatch(clean.request.url, /\?/);
  assert.doesNotMatch(clean.breadcrumbs[0].message, /ana@example\.com/);
  assert.doesNotMatch(clean.message, /ana@example\.com/);
  assert.doesNotMatch(clean.exception.values[0].value, /ana@example\.com/);
  assert.doesNotMatch(clean.exception.values[0].stacktrace.frames[0].filename, /\?/);
});

test('beforeBreadcrumb descarta data y redacta mensajes', () => {
  const b = init.sanitizeBreadcrumb({
    category: 'ui.click',
    message: 'email ana@example.com',
    data: { email: 'ana@example.com', token: 'abc' },
    timestamp: 123
  });
  assert.equal(b.data, undefined);
  assert.equal(b.timestamp, 123);
  assert.doesNotMatch(JSON.stringify(b), /ana@example\.com/);
});

test('opciones de Sentry: sin PII, sin tracing y con hooks', () => {
  const opts = init.buildOptions('https://public@example.ingest.sentry.io/1', 'test');
  assert.equal(opts.dsn, 'https://public@example.ingest.sentry.io/1');
  assert.equal(opts.environment, 'test');
  assert.equal(opts.sendDefaultPii, false);
  assert.equal(opts.tracesSampleRate, 0);
  assert.equal(typeof opts.beforeSend, 'function');
  assert.equal(typeof opts.beforeBreadcrumb, 'function');
  const clean = opts.beforeSend({ extra: { email: 'ana@example.com' } });
  assert.equal(clean.extra.email, undefined);
});

test('sin DSN Sentry queda deshabilitado y no llama init', () => {
  let llamado = false;
  const previo = global.Sentry;
  global.Sentry = { init: function () { llamado = true; } };
  try {
    assert.equal(init.initSentry({ dsn: '' }), false);
    assert.equal(init.initSentry({ dsn: '   ' }), false);
    assert.equal(global.Sentry.__inicializado, undefined);
    assert.equal(llamado, false);
  } finally {
    if (previo === undefined) delete global.Sentry; else global.Sentry = previo;
  }
});

test('con DSN llama init con las opciones sanitizadas', () => {
  let capturado = null;
  const previo = global.Sentry;
  global.Sentry = { init: function (opts) { capturado = opts; } };
  try {
    assert.equal(init.initSentry({ dsn: 'https://public@example.ingest.sentry.io/1', environment: 'prod' }), true);
    assert.ok(capturado);
    assert.equal(capturado.sendDefaultPii, false);
    assert.equal(capturado.tracesSampleRate, 0);
  } finally {
    if (previo === undefined) delete global.Sentry; else global.Sentry = previo;
  }
});

test('sentry-config lee SENTRY_DSN en runtime y no expone auth token', () => {
  const handler = require(join(RAIZ, 'api', 'sentry-config.js'));
  const previoDsn = process.env.SENTRY_DSN;
  const previoEnv = process.env.SENTRY_ENVIRONMENT;
  function invocar() {
    const headers = {};
    let body = '';
    const res = {
      setHeader: function (k, v) { headers[k] = v; },
      end: function (b) { body = b; }
    };
    handler({}, res);
    return { headers: headers, body: JSON.parse(body) };
  }
  try {
    delete process.env.SENTRY_DSN;
    process.env.SENTRY_ENVIRONMENT = 'test';
    const vacio = invocar();
    assert.equal(vacio.body.dsn, '');
    assert.equal(vacio.body.environment, 'test');
    assert.equal(vacio.body.authToken, undefined);
    assert.match(vacio.headers['Cache-Control'], /no-store/);

    process.env.SENTRY_DSN = 'https://public@example.ingest.sentry.io/1';
    const conDsn = invocar();
    assert.equal(conDsn.body.dsn, 'https://public@example.ingest.sentry.io/1');
    assert.equal(conDsn.body.authToken, undefined);
  } finally {
    if (previoDsn === undefined) delete process.env.SENTRY_DSN; else process.env.SENTRY_DSN = previoDsn;
    if (previoEnv === undefined) delete process.env.SENTRY_ENVIRONMENT; else process.env.SENTRY_ENVIRONMENT = previoEnv;
  }
});

test('el DSN no está hardcodeado en el init ni se usa SENTRY_AUTH_TOKEN', () => {
  const initSrc = leer('sentry-init.js');
  const apiSrc = leer('api/sentry-config.js');
  assert.doesNotMatch(initSrc, /dsn:\s*["']https:\/\//);
  assert.match(initSrc, /\/api\/sentry-config/);
  assert.doesNotMatch(initSrc, /SENTRY_AUTH_TOKEN/);
  assert.doesNotMatch(apiSrc, /process\.env\.SENTRY_AUTH_TOKEN/);
  assert.doesNotMatch(apiSrc, /https:\/\/[a-f0-9]{16,}@/i);
});

test('Sentry se carga local en las páginas principales y CSP permite ingest', () => {
  for (const f of ['index.html', 'admin.html', 'reservar.html', 'portal.html', 'soporte.html']) {
    const html = leer(f);
    assert.match(html, /\/vendor\/sentry\.browser\.min\.js/);
    assert.match(html, /\/sentry-init\.js/);
  }
  assert.ok(existsSync(join(RAIZ, 'vendor', 'sentry.browser.min.js')));
  assert.ok(existsSync(join(RAIZ, 'sentry-init.js')));
  const vercel = JSON.parse(leer('vercel.json'));
  const header = vercel.headers.find((h) => h.source === '/(.*)').headers
    .find((h) => h.key === 'Content-Security-Policy');
  assert.ok(header, 'falta CSP');
  assert.match(header.value, /connect-src[^;]*https:\/\/\*\.ingest\.sentry\.io/);
  assert.match(header.value, /connect-src[^;]*https:\/\/\*\.ingest\.us\.sentry\.io/);
  assert.match(header.value, /script-src[^;]*'self'/);
});
