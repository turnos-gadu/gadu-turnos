'use strict';

/**
 * P1 · Portal de clienta y atribución ref/UTM.
 *
 *   · portal.html deja de ser un placeholder y usa RPCs propias;
 *   · i125 crea vinculación verificada, mis_turnos y cancelar/reprogramar;
 *   · i126 persiste ref/utm sin romper links viejos;
 *   · reservar.html captura y envía atribución saneada por sessionStorage.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const portal = readFileSync(join(RAIZ, 'portal.html'), 'utf8');
const reservar = readFileSync(join(RAIZ, 'reservar.html'), 'utf8');
const i125 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i125_gadu_portal_clienta.sql'), 'utf8');
const i126 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i126_gadu_atribucion.sql'), 'utf8');

function bloque(texto, desde, hasta) {
  const inicio = texto.indexOf(desde);
  assert.ok(inicio > 0, `falta ${desde}`);
  const fin = texto.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} después de ${desde}`);
  return texto.slice(inicio, fin);
}

const misTurnosSql = bloque(i125, 'create or replace function public.mis_turnos()', 'revoke all on function public.mis_turnos()');

test('portal · login OTP y RPCs propias, sin tablas directas', () => {
  assert.doesNotMatch(portal, /location\.replace\('index\.html'\)/);
  assert.match(portal, /signInWithOtp\(\{ phone: phone \}\)/);
  assert.match(portal, /telefonoE164/);
  assert.match(portal, /verifyOtp\(\{ phone: phone, token: token, type: "sms" \}\)/);
  assert.match(portal, /signInWithOtp\(\{\s*email: email,/);
  assert.match(portal, /emailRedirectTo: window\.location\.origin \+ "\/portal\.html"/);
  assert.match(portal, /rpc\("vincular_mi_cuenta_verificada"\)/);
  assert.match(portal, /rpc\("mis_turnos"\)/);
  assert.match(portal, /rpc\("cancelar_mi_turno"/);
  assert.match(portal, /rpc\("reprogramar_mi_turno"/);
  assert.doesNotMatch(portal, /\.from\(["'](clientes|turnos)["']\)/);
  assert.doesNotMatch(portal, /service_role/i);
  assert.doesNotMatch(portal, /localStorage/);
});

test('i125 · RPCs y políticas con identidad verificada', () => {
  assert.match(i125, /create or replace function public\.gadu_normalizar_telefono/);
  assert.match(i125, /create or replace function public\.vincular_mi_cuenta_verificada\(\)/);
  assert.match(i125, /phone_confirmed_at is not null/);
  assert.match(i125, /email_confirmed_at is not null/);
  assert.match(i125, /create policy clientes_propia/);
  assert.match(i125, /create policy turnos_propia/);
  assert.match(i125, /create or replace function public\.mis_turnos\(\)/);
  assert.match(i125, /create or replace function public\.cancelar_mi_turno\(p_turno_id bigint\)/);
  assert.match(i125, /create or replace function public\.reprogramar_mi_turno\(/);
  assert.match(i125, /grant execute on function public\.mis_turnos\(\) to authenticated/);
  assert.match(i125, /revoke all on function public\.vincular_mi_cuenta\(\) from public, anon, authenticated/);
  assert.doesNotMatch(misTurnosSql, /cliente_telefono|cliente_email|c\.email|c\.telefono/);
});

test('i126 · atribución saneada y v3 compatible', () => {
  assert.match(i126, /add column if not exists atribucion jsonb not null default '\{\}'::jsonb/);
  assert.match(i126, /create or replace function public\.gadu_reserva_solicitud_v3\(/);
  assert.match(i126, /p_atribucion\s+jsonb default '\{\}'::jsonb/);
  assert.match(i126, /public\.gadu_reserva_solicitud_v2\(/);
  assert.match(i126, /jsonb_strip_nulls/);
  assert.match(i126, /\[\^A-Za-z0-9\._~-\]/);
  assert.match(i126, /utm_campaign/);
  assert.match(i126, /grant execute on function public\.gadu_reserva_solicitud_v3/);
});

test('reservar · captura ref/utm en sessionStorage y envía p_atribucion', () => {
  assert.match(reservar, /ATRIBUCION_CAMPOS/);
  assert.match(reservar, /gadu_atribucion:/);
  assert.match(reservar, /sessionStorage\.setItem\(claveAtribucion\(\)/);
  assert.match(reservar, /JSON\.parse\(crudo\)/);
  assert.match(reservar, /capturarAtribucion\(\);/);
  assert.match(reservar, /p_atribucion: capturarAtribucion\(\)/);
  assert.match(reservar, /gadu_reserva_solicitud_v3/);
  assert.match(reservar, /respuesta\.status === 404/);
  assert.match(reservar, /gadu_reserva_solicitud_v2/);
  assert.match(reservar, /href="\/portal\.html"/);
  assert.match(reservar, /utm_source/);
  assert.match(reservar, /utm_campaign/);
  assert.doesNotMatch(reservar, /console\.log\([^)]*atribucion/i);
});

test('reservar · sin parámetros no inventa atribución', () => {
  assert.match(reservar, /return atribucionGuardada\(\);/);
  assert.match(reservar, /return \{\};/);
  assert.match(reservar, /sessionStorage\.removeItem\(claveAtribucion\(\)\)/);
});
