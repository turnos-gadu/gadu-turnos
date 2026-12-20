'use strict';

/**
 * I157 · Soporte: revocar sesión invalida la solicitud (P0-2, alternativa A).
 *
 * Contrato:
 *   · `soporte_iniciar_sesion` rechaza si existe una sesión previa de la
 *     solicitud con `revoked_at is not null`.
 *   · Firma y grants conservados (execute solo para service_role).
 *   · `soporte_revocar` y `soporte_revocar_sesion` siguen existiendo.
 *
 * Pruebas estáticas sobre SQL: no tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const i130 = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i130_gadu_soporte_sesiones.sql'),
  'utf8',
).replace(/\r\n/g, '\n');
const i132 = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i132_gadu_soporte_revocacion_cascada.sql'),
  'utf8',
).replace(/\r\n/g, '\n');
const i157 = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i157_gadu_soporte_revocar_sesion_invalida_solicitud.sql'),
  'utf8',
).replace(/\r\n/g, '\n');

const sinComentarios = (texto) => texto.split('\n').filter((l) => !/^\s*--/.test(l)).join('\n');
const normalizar = (texto) => sinComentarios(texto).replace(/\s+/g, ' ').trim();

const N130 = normalizar(i130);
const N132 = normalizar(i132);
const N157 = normalizar(i157);

test('I157 · existe y es idempotente / transaccional', () => {
  assert.match(N157, /begin;/);
  assert.match(N157, /commit;/);
  assert.match(N157, /notify pgrst, 'reload schema';/);
  assert.doesNotMatch(N157, /drop table|delete from|truncate/i);
});

test('I157 · iniciar_sesion rechaza si existe sesión previa revocada de la solicitud', () => {
  assert.match(N157, /and not exists \(\s*select 1\s+from public\.support_sessions ss\s+where ss\.request_id = p_request_id\s+and ss\.revoked_at is not null\s*\)/);
  assert.match(N157, /if not found then raise exception 'solicitud_no_vigente'; end if;/);
});

test('I157 · iniciar_sesion conserva firma, seguridad y grants', () => {
  assert.match(N157, /\(\s*p_admin_id\s+uuid\s*,\s*p_request_id\s+uuid\s*,\s*p_token_hash\s+text\s*\)/);
  assert.match(N157, /returns jsonb/);
  assert.match(N157, /language plpgsql/);
  assert.match(N157, /security definer/);
  assert.match(N157, /set search_path = public/);
  assert.match(N157, /revoke all on function public\.soporte_iniciar_sesion\(uuid, uuid, text\) from public, anon, authenticated;/);
  assert.match(N157, /grant execute on function public\.soporte_iniciar_sesion\(uuid, uuid, text\) to service_role;/);
});

test('I157 · soporte_revocar y soporte_revocar_sesion siguen existiendo', () => {
  assert.match(N132, /create or replace function public\.soporte_revocar\(/);
  assert.match(N130, /create or replace function public\.soporte_revocar_sesion\(p_session_id uuid\)/);
  assert.match(N130, /grant execute on function public\.soporte_revocar_sesion\(uuid\) to authenticated;/);
});
