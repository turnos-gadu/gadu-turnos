'use strict';

/**
 * I128 · bóveda de Finanzas con PIN de 4 dígitos.
 *
 *   · SQL: PIN bcrypt, intentos/bloqueo, sesión atada a auth session, RLS;
 *   · frontend: Finanzas no carga datos antes de desbloquear, no guarda PIN,
 *     auto-lock por inactividad/visibilidad y espacio para biometría.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i128_gadu_vault_finanzas.sql'), 'utf8');

test('i128 · PIN hasheado y validación de 4 dígitos', () => {
  assert.match(sql, /create table if not exists public\.vault_finanzas_config/);
  assert.match(sql, /pin_hash\s+text not null/);
  assert.match(sql, /extensions\.crypt\(p_pin, extensions\.gen_salt\('bf', 12\)\)/);
  assert.match(sql, /p_pin !~ '\^\[0-9\]\{4\}\$'/);
  assert.doesNotMatch(sql, /\bpin\s+text\s+not null/);
});

test('i128 · 5 intentos, bloqueo 15 min y sesión de bóveda con TTL', () => {
  assert.match(sql, /v_intentos >= 5/);
  assert.match(sql, /now\(\) \+ interval '15 minutes'/);
  assert.match(sql, /now\(\) \+ interval '5 minutes'/);
  assert.match(sql, /auth\.jwt\(\) ->> 'session_id'/);
  assert.match(sql, /create or replace function public\.vault_finanzas_activa\(p_salon_id uuid\)/);
});

test('i128 · RLS de finanzas exige owner y bóveda activa', () => {
  assert.match(sql, /drop policy if exists gastos_salon/);
  assert.match(sql, /drop policy if exists deudas_salon/);
  assert.match(sql, /drop policy if exists pagos_salon/);
  assert.match(sql, /public\.es_owner\(salon_id\) and public\.vault_finanzas_activa\(salon_id\)/);
  assert.match(sql, /revoke all on function public\.vault_estado\(uuid\) from public, anon/);
  assert.match(sql, /grant execute on function public\.vault_estado\(uuid\) to authenticated/);
});

test('index · finanzas no se cargan antes del desbloqueo', () => {
  const iBase = index.indexOf('const CLAVES_BASE');
  const iFin = index.indexOf('const CLAVES_FINANZAS');
  assert.ok(iBase > 0 && iFin > 0);
  assert.match(index, /const CLAVES_BASE = \['turnos', 'clientes', 'servicios', 'miembros'\]/);
  assert.match(index, /const CLAVES_FINANZAS = \['gastos', 'deudas', 'pagos_deudas'\]/);
  assert.match(index, /CLAVES_BASE\.map/);
  assert.match(index, /await inicializarVaultFinanzas\(\)/);
});

test('index · bóveda visible, sin PIN local y con auto-lock', () => {
  assert.match(index, /id="vault-overlay"/);
  assert.match(index, /id="vault-pin"/);
  assert.match(index, /vault_configurar_pin/);
  assert.match(index, /vault_desbloquear_pin/);
  assert.match(index, /vault_bloquear/);
  assert.match(index, /vault-bloqueado/);
  assert.match(index, /data-finanzas/);
  assert.match(index, /visibilitychange/);
  assert.match(index, /VAULT_TTL_MS/);
  assert.match(index, /id="vault-biometria"/);
  assert.doesNotMatch(index, /localStorage[^\n]*(vault|pin)/i);
});
