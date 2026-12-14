'use strict';

/**
 * I130 · Soporte: sesión real de 15 min, AAL2, aviso y sin balance.
 *
 *   · SQL: sesión ligada a solicitud aprobada, token hash, TTL, revocación;
 *   · Edge: AAL2 fail-closed, super_admins, read/write acotado, sin finanzas;
 *   · frontend: consola de soporte con contador y cierre, dueña revoca;
 *   · index: modo soporte bloquea escrituras y oculta finanzas.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i130_gadu_soporte_sesiones.sql'), 'utf8');
const edge = readFileSync(join(RAIZ, 'supabase', 'functions', 'support-session', 'index.ts'), 'utf8');
const admin = readFileSync(join(RAIZ, 'admin.html'), 'utf8');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const consola = readFileSync(join(RAIZ, 'soporte.html'), 'utf8');
const config = readFileSync(join(RAIZ, 'supabase', 'config.toml'), 'utf8');

test('i130 · tabla de sesión, token hash y expiración de 15 min', () => {
  assert.match(sql, /create table if not exists public\.support_sessions/);
  assert.match(sql, /token_hash\s+text not null unique/);
  assert.match(sql, /now\(\) \+ interval '15 minutes'/);
  assert.match(sql, /s\.expires_at > now\(\)/);
  assert.match(sql, /closed_at\s+timestamptz/);
  assert.match(sql, /revoked_at\s+timestamptz/);
});

test('i130 · RPC de inicio/validación/acción/cierre y permisos', () => {
  assert.match(sql, /soporte_iniciar_sesion/);
  assert.match(sql, /soporte_validar_sesion/);
  assert.match(sql, /soporte_registrar_accion/);
  assert.match(sql, /soporte_cerrar_sesion/);
  assert.match(sql, /soporte_sesiones_activas/);
  assert.match(sql, /soporte_revocar_sesion/);
  assert.match(sql, /auth\.role\(\) <> 'service_role'/);
  assert.match(sql, /grant execute on function public\.soporte_validar_sesion\(text\) to service_role/);
  assert.match(sql, /grant execute on function public\.soporte_sesiones_activas\(uuid\) to authenticated/);
});

test('i130 · solo lectura vs cambios acotados', () => {
  assert.match(sql, /if v_s\.scope = 'read' then raise exception 'solo_lectura'/);
  assert.match(sql, /v_accion not in \('perfil', 'horarios', 'reservas'\)/);
  assert.match(sql, /accion_no_permitida/);
  assert.match(edge, /validacion\.scope !== "write_acotado"/);
  assert.match(edge, /"solo_lectura"/);
});

test('i130 · avisos al entrar/salir y auditoría sin montos', () => {
  assert.match(sql, /'Soporte ingresó al salón'/);
  assert.match(sql, /'Soporte salió del salón'/);
  assert.match(sql, /'Acción de soporte registrada'/);
  assert.match(sql, /insert into public\.notificaciones/);
  assert.match(sql, /insert into public\.auditoria_admin/);
  assert.doesNotMatch(sql, /precio|monto|ganancia|sena|seña/i);
});

test('edge · AAL2 fail-closed y super_admins', () => {
  assert.match(edge, /if \(aal !== "aal2"\)/);
  assert.match(edge, /from\("super_admins"\)/);
  assert.match(edge, /tokenAleatorio\(\)/);
  assert.match(edge, /sha256Hex\(tokenSesion\)/);
  assert.doesNotMatch(edge, /\.from\("(gastos|deudas|pagos_deudas)"\)/);
});

test('admin · abre sesión de 15 min y usa support-session', () => {
  assert.match(admin, /support-session/);
  assert.match(admin, /Abrir sesión 15 min/);
  assert.match(admin, /iniciarContadorSoporte/);
  assert.match(admin, /soporte\.html/);
});

test('consola · contador, cierre y sin finanzas', () => {
  assert.match(consola, /support-session/);
  assert.match(consola, /15:00/);
  assert.match(consola, /pintarReloj/);
  assert.match(consola, /accion: "cerrar"/);
  assert.match(config, /\[functions\.support-session\]/);
  assert.match(config, /verify_jwt = false/);
  assert.doesNotMatch(consola, /id="(gastos|deudas|balance|precio|monto)/i);
});

test('index · dueña revoca sesiones y modo soporte bloquea finanzas', () => {
  assert.match(index, /soporte_sesiones_activas/);
  assert.match(index, /soporte_revocar_sesion/);
  assert.match(index, /function bloqueoSoporte\(\) \{\s*return soporteActivo;/);
  assert.match(index, /body\.modo-soporte \[data-finanzas\]/);
});
