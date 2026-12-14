'use strict';

/**
 * I129 · Soporte: solicitudes, códigos, motivo, avisos y solo lectura.
 *
 *   · SQL: motivo 10–200, scope read/write_acotado, códigos hasheados,
 *     expiración, revocación, avisos y RPCs de admin con AAL2;
 *   · frontend: dueña pide/genera/revoca; admin aprueba/valida;
 *   · sin acceso directo por impersonate y sin balance en la UI de soporte.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const admin = readFileSync(join(RAIZ, 'admin.html'), 'utf8');
const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i129_gadu_soporte_solicitudes.sql'), 'utf8');
const edge = readFileSync(join(RAIZ, 'supabase', 'functions', 'impersonate', 'index.ts'), 'utf8');

test('i129 · tablas, motivo 10–200 y alcance read/write_acotado', () => {
  assert.match(sql, /create table if not exists public\.support_requests/);
  assert.match(sql, /create table if not exists public\.support_codes/);
  assert.match(sql, /create table if not exists public\.support_events/);
  assert.match(sql, /char_length\(btrim\(coalesce\(p_motivo, ''\)\)\) between 10 and 200/);
  assert.match(sql, /scope in \('read', 'write_acotado'\)/);
  assert.match(sql, /default 'read'/);
  assert.match(sql, /motivo_invalido/);
});

test('i129 · códigos de un solo uso, hash y expiración de 15 min', () => {
  assert.match(sql, /extensions\.crypt\(v_code, extensions\.gen_salt\('bf', 10\)\)/);
  assert.match(sql, /now\(\) \+ interval '15 minutes'/);
  assert.match(sql, /used_at = now\(\), used_by = v_uid/);
  assert.match(sql, /c\.used_at is null/);
  assert.match(sql, /c\.revoked_at is null/);
});

test('i129 · dueña y SuperAdmin con permisos separados', () => {
  assert.match(sql, /public\.es_owner\(p_salon_id\)/);
  assert.match(sql, /public\.es_super_admin\(\)/);
  assert.match(sql, /create or replace function public\.soporte_solicitar/);
  assert.match(sql, /create or replace function public\.soporte_generar_codigo/);
  assert.match(sql, /create or replace function public\.soporte_revocar/);
  assert.match(sql, /create or replace function public\.soporte_responder/);
  assert.match(sql, /create or replace function public\.soporte_redimir_codigo/);
});

test('i129 · notificaciones y auditoría sin balance', () => {
  assert.match(sql, /insert into public\.notificaciones/);
  assert.match(sql, /insert into public\.support_events/);
  assert.match(sql, /insert into public\.auditoria_admin/);
  assert.doesNotMatch(sql, /insert into public\.notificaciones[\s\S]{0,500}\b(balance|saldo|ganancia|deudas)\b/i);
});

test('index · panel de dueña con solicitud/código/revocación', () => {
  assert.match(index, /id="panel-soporte"/);
  assert.match(index, /soporte_solicitar/);
  assert.match(index, /soporte_generar_codigo/);
  assert.match(index, /soporte_mis_solicitudes/);
  assert.match(index, /soporte_revocar/);
  assert.match(index, /10 a 200 caracteres/);
  assert.match(index, /solo lectura/);
});

test('admin · bandeja y validación de solicitudes/códigos', () => {
  assert.match(admin, /id="panel-soporte-accesos"/);
  assert.match(admin, /soporte_pendientes/);
  assert.match(admin, /soporte_responder/);
  assert.match(admin, /soporte_redimir_codigo/);
  assert.match(admin, /Motivo de la acción \(10 a 200 caracteres\)/);
  assert.doesNotMatch(admin, /functions\.invoke\('impersonate'/);
});

test('edge · impersonación cerrada hasta el tramo de sesión temporal', () => {
  assert.match(edge, /SOPORTE_TEMPORAL_HABILITADO/);
  assert.match(edge, /soporte_temporal_pendiente/);
  assert.match(edge, /SOPORTE_TEMPORAL_HABILITADO"\) === "true"/);
});

test('soporte no incluye números de balance', () => {
  const ini = index.indexOf('id="panel-soporte"');
  const fin = index.indexOf('<div>', ini + 1);
  const panel = index.slice(ini, fin > ini ? fin : ini + 6000);
  assert.doesNotMatch(panel, /\b(balance|saldo|ganancia|gastos|deudas)\b/i);
});
