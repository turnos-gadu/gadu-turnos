'use strict';

/**
 * Consentimiento expreso en registro y reserva.
 *
 *   · checkbox sin premarcar;
 *   · enlaces a términos y privacidad;
 *   · alta (email o Google) bloqueada si no se acepta;
 *   · login normal (email o Google) NO exige el checkbox de alta;
 *   · reserva bloqueada antes de llamar a la RPC si no se acepta.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const reservar = readFileSync(join(RAIZ, 'reservar.html'), 'utf8');

function entre(texto, desde, hasta) {
  const i = texto.indexOf(desde);
  assert.ok(i >= 0, 'no se encontro ' + desde);
  const f = texto.indexOf(hasta, i + desde.length);
  assert.ok(f > i, 'no se encontro ' + hasta);
  return texto.slice(i, f);
}

test('registro · checkbox obligatorio, sin premarcar y con enlaces', () => {
  const tag = index.match(/<input[^>]*id="auth-legal-acepto"[^>]*>/);
  assert.ok(tag, 'falta checkbox de registro');
  assert.match(tag[0], /type="checkbox"/);
  assert.doesNotMatch(tag[0], /\bchecked\b/);
  assert.match(index, /Para crear una cuenta nueva con email o Google, acepto los <a href="\/terminos"/);
  assert.match(index, /<a href="\/privacidad"[^>]*>política de privacidad<\/a>/);
  // Hay un botón separado para el alta con Google.
  assert.match(index, /id="google-signup-btn"/);
  assert.match(index, /Crear cuenta con Google/);
});

test('registro · validación bloquea email y Google alta, pero no el login normal', () => {
  assert.match(index, /function validarAceptacionRegistro\(\)/);
  assert.match(index, /if \(!authLegalAcepto \|\| !authLegalAcepto\.checked\)/);
  assert.match(index, /Para registrarte tenés que aceptar los términos y la política de privacidad\./);

  // Alta por email: valida aceptación y luego llama a signUp.
  const signupEmail = entre(index, "emailSignupBtn.addEventListener('click'", "logoutBtn.addEventListener('click'");
  assert.match(signupEmail, /if \(!validarAceptacionRegistro\(\)\) return;/);
  assert.match(signupEmail, /supabase\.auth\.signUp/);

  // Alta por Google: botón propio, valida aceptación y usa el mismo OAuth.
  const signupGoogle = entre(index, "googleSignupBtn.addEventListener('click'", '// ─────────────────────────────────────────────────────────────\n            // Login / registro con email');
  assert.match(signupGoogle, /flagsApp\.registro_abierto/);
  assert.match(signupGoogle, /if \(!validarAceptacionRegistro\(\)\) return;/);
  assert.match(signupGoogle, /iniciarConGoogle\(\)/);

  // Login normal con Google: botón de login, sin validar el checkbox de alta.
  assert.match(index, /googleLoginBtn\.addEventListener\('click', iniciarConGoogle\);/);
  const oauth = entre(index, 'async function iniciarConGoogle()', "googleLoginBtn.addEventListener('click', iniciarConGoogle)");
  assert.doesNotMatch(oauth, /validarAceptacionRegistro/);
  assert.match(oauth, /signInWithOAuth/);

  // Login normal con email/password: tampoco exige el checkbox de alta.
  const loginEmail = entre(index, "emailAuthForm.addEventListener('submit'", "emailSignupBtn.addEventListener('click'");
  assert.doesNotMatch(loginEmail, /validarAceptacionRegistro/);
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
