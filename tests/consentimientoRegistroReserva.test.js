'use strict';

/**
 * Consentimiento expreso en registro y reserva.
 *
 *   · checkbox sin premarcar;
 *   · enlaces a términos y privacidad;
 *   · registro (email/Google) bloqueado si no se acepta;
 *   · reserva bloqueada antes de llamar a la RPC si no se acepta.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const reservar = readFileSync(join(RAIZ, 'reservar.html'), 'utf8');

test('registro · checkbox obligatorio, sin premarcar y con enlaces', () => {
  const tag = index.match(/<input[^>]*id="auth-legal-acepto"[^>]*>/);
  assert.ok(tag, 'falta checkbox de registro');
  assert.match(tag[0], /type="checkbox"/);
  assert.doesNotMatch(tag[0], /\bchecked\b/);
  assert.match(index, /Para crear una cuenta, acepto los <a href="\/terminos"/);
  assert.match(index, /<a href="\/privacidad"[^>]*>política de privacidad<\/a>/);
});

test('registro · validación bloquea email y Google sin aceptación', () => {
  assert.match(index, /function validarAceptacionRegistro\(\)/);
  assert.match(index, /if \(!authLegalAcepto \|\| !authLegalAcepto\.checked\)/);
  assert.match(index, /Para registrarte tenés que aceptar los términos y la política de privacidad\./);
  const calls = index.match(/if \(!validarAceptacionRegistro\(\)\) return;/g) || [];
  assert.ok(calls.length >= 2, 'debe validar registro por email y Google');
});

test('reserva · checkbox obligatorio, sin premarcar y con enlaces', () => {
  const tag = reservar.match(/<input[^>]*id="reserva-acepto"[^>]*>/);
  assert.ok(tag, 'falta checkbox de reserva');
  assert.match(tag[0], /type="checkbox"/);
  assert.match(tag[0], /\brequired\b/);
  assert.doesNotMatch(tag[0], /\bchecked\b/);
  assert.match(reservar, /Acepto los <a href="\/terminos"[^>]*>términos y condiciones<\/a>/);
  assert.match(reservar, /<a href="\/privacidad"[^>]*>política de privacidad<\/a>/);
});

test('reserva · la validación ocurre antes de enviar la solicitud', () => {
  assert.match(reservar, /var acepto = \$\('reserva-acepto'\);/);
  assert.match(reservar, /if \(!acepto \|\| !acepto\.checked\)/);
  const iError = reservar.indexOf('Marcá la aceptación de los términos y la política de privacidad');
  const iRpc = reservar.indexOf("gadu_reserva_solicitud_v3");
  assert.ok(iError > 0 && iError < iRpc, 'la validación debe ejecutarse antes de la RPC');
});
