'use strict';

/**
 * Toast global y aviso de nueva versión no deben quedar por encima de los modales.
 * Pruebas estáticas sobre index.html/styles.css: no tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const styles = readFileSync(join(RAIZ, 'styles.css'), 'utf8');

function bloqueCss(texto, selector) {
  // Solo la regla propia (selector al inicio de línea), no selectores compuestos como :has(...) .sw-update.
  const m = texto.match(new RegExp('(?:^|\\n)[ \\t]*' + selector + '[ \\t]*\\{([^}]*)\\}'));
  assert.ok(m, `falta el bloque CSS ${selector}`);
  return m[1];
}

test('toast-notif · z-index 45 (debajo de modales z-50) y sin el 999999 heredado', () => {
  const bloque = bloqueCss(index, '\\.toast-notif');
  assert.match(bloque, /z-index:\s*45\s*!important/);
  assert.doesNotMatch(bloque, /999999/);
  assert.doesNotMatch(bloque, /display:\s*none/);

  // Los modales de turno siguen en z-50 (el toast queda por debajo).
  assert.match(index, /<div id="appointment-modal" class="[^"]*\bz-50\b/);
  assert.match(styles, /\.z-50\{z-index:50\}/);
  // El bottom-nav sigue en z-40 (el toast queda por encima de él).
  assert.match(bloqueCss(index, '\\.bottom-nav'), /z-index:\s*40;/);
});

test('sw-update · z-index 45 y sin el 95 heredado', () => {
  const bloque = bloqueCss(index, '\\.sw-update');
  assert.match(bloque, /z-index:\s*45;/);
  assert.doesNotMatch(bloque, /z-index:\s*95;/);
  assert.match(bloque, /display:\s*flex/);
  // El aviso desaparece solo por .hidden; la regla :has lo oculta con modal abierto.
  assert.match(index, /\.sw-update\.hidden\s*\{\s*display:\s*none;\s*\}/);
});

test('toast-notif y sw-update se ocultan mientras hay un modal-overlay abierto', () => {
  assert.match(index, /body:has\(\.modal-overlay:not\(\.hidden\)\)\s+\.toast-notif/);
  assert.match(index, /body:has\(\.modal-overlay:not\(\.hidden\)\)\s+\.sw-update/);
  assert.match(index, /body:has\(\.modal-overlay:not\(\.hidden\)\)\s+button\.fab/);
  // La ocultación es condicional (:has), no un display:none permanente.
  assert.doesNotMatch(bloqueCss(index, '\\.toast-notif'), /display:\s*none/);
});

test('no se tocaron los tokens de tema oscuro/claro del toast', () => {
  // Siguen usando las variables de tema; el arreglo es de capa, no de color.
  assert.match(index, /toast\.style\.background = tipo === 'ok' \? 'var\(--ok-bg\)' : 'var\(--danger-bg\)';/);
  assert.match(index, /toast\.style\.color = tipo === 'ok' \? 'var\(--ok-ink\)' : 'var\(--danger-ink\)';/);
});
