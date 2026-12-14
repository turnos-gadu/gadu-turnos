'use strict';

/**
 * I132 · Coherencia de revocación de soporte y cierre al salir.
 *
 *   · revocar una solicitud cierra las support_sessions activas;
 *   · mantiene es_owner, SECURITY DEFINER y sin acceso anon;
 *   · aviso al admin sin montos;
 *   · soporte.html intenta cerrar la sesión en pagehide con keepalive,
 *     sin guardar el token en localStorage.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i132_gadu_soporte_revocacion_cascada.sql'), 'utf8');
const consola = readFileSync(join(RAIZ, 'soporte.html'), 'utf8');

test('i132 · revocación en cascada de sesiones activas', () => {
  assert.match(sql, /create or replace function public\.soporte_revocar/);
  assert.match(sql, /from public\.support_sessions/);
  assert.match(sql, /request_id = p_solicitud_id/);
  assert.match(sql, /set closed_at = now\(\)/);
  assert.match(sql, /revoked_at = now\(\)/);
  assert.match(sql, /revoked_by = v_uid/);
  assert.match(sql, /for update/);
  assert.match(sql, /sesiones_cerradas/);
});

test('i132 · mantiene seguridad y permisos de owner', () => {
  assert.match(sql, /security definer/);
  assert.match(sql, /set search_path = public/);
  assert.match(sql, /public\.es_owner\(v_salon\)/);
  assert.match(sql, /revoke all on function public\.soporte_revocar\(uuid, uuid\) from public, anon/);
  assert.match(sql, /grant execute on function public\.soporte_revocar\(uuid, uuid\) to authenticated/);
});

test('i132 · evento y aviso sin montos financieros', () => {
  assert.match(sql, /sesion_revocada_por_solicitud/);
  assert.match(sql, /insert into public\.notificaciones/);
  assert.match(sql, /Sin acceso a balance/);
  assert.doesNotMatch(sql, /\b(precio|monto|ganancia|sena|seña)\b/i);
  assert.doesNotMatch(sql, /update public\.(gastos|deudas|pagos_deudas)/i);
});

test('consola · pagehide cierra con keepalive y sin localStorage', () => {
  assert.match(consola, /window\.addEventListener\("pagehide", cerrarAlSalir\)/);
  assert.match(consola, /function cerrarAlSalir\(\)/);
  assert.match(consola, /keepalive:\s*true/);
  assert.match(consola, /if \(!token \|\| cerrando\) return/);
  assert.doesNotMatch(consola, /localStorage[^\n]*(token|soporte)/i);
});
