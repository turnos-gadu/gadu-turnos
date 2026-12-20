'use strict';

/**
 * I156 · Soporte: horarios publicados atómicamente (P0-2).
 *
 * Contrato:
 *   · existe `public._soporte_publicar_horarios(uuid, uuid, jsonb)`;
 *   · es `security definer`, `set search_path = public`;
 *   · no tiene grants a public / anon / authenticated;
 *   · `soporte_aplicar_accion` (dominio `horarios`) llama al helper;
 *   · rama `horarios` actualiza `miembros_salon` (`horarios_legacy = false`,
 *     `horario_publicado_en = now()`) además de `profesional_horarios`.
 *
 * Pruebas estáticas sobre SQL: no tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const sql = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i156_gadu_soporte_horarios_publicados.sql'),
  'utf8',
).replace(/\r\n/g, '\n');

const sinComentarios = (texto) => texto.split('\n').filter((l) => !/^\s*--/.test(l)).join('\n');
const normalizar = (texto) => sinComentarios(texto).replace(/\s+/g, ' ').trim();
const N = normalizar(sql);

test('I156 · existe _soporte_publicar_horarios con firma y seguridad esperadas', () => {
  assert.match(N, /create or replace function public\._soporte_publicar_horarios\s*\(\s*p_salon_id\s+uuid\s*,\s*p_miembro_id\s+uuid\s*,\s*p_horarios\s+jsonb\s*\)/);
  assert.match(N, /returns void/);
  assert.match(N, /language plpgsql/);
  assert.match(N, /security definer/);
  assert.match(N, /set search_path = public/);
});

test('I156 · el helper actualiza profesional_horarios y miembros_salon en la misma transacción', () => {
  assert.match(N, /update public\.profesional_horarios/);
  assert.match(N, /set activo = false/);
  assert.match(N, /on conflict \(salon_id, miembro_id, dia_semana, hora_inicio, hora_fin\)/);
  assert.match(N, /update public\.miembros_salon/);
  assert.match(N, /set horarios_legacy = false/);
  assert.match(N, /horario_publicado_en = now\(\)/);
  assert.match(N, /where id = p_miembro_id/);
});

test('I156 · el helper no tiene grants a public / anon / authenticated', () => {
  const helpersGrants = N.match(/revoke all on function public\._soporte_publicar_horarios[\s\S]*?;/);
  assert.ok(helpersGrants, 'falta el revoke del helper');
  assert.match(helpersGrants[0], /from public, anon, authenticated;/);
  assert.doesNotMatch(N, /grant\s+execute\s+on\s+function\s+public\._soporte_publicar_horarios/);
});

test('I156 · soporte_aplicar_accion (dominio horarios) llama al helper y publica', () => {
  assert.match(N, /elsif v_dominio = 'horarios' then/);
  assert.match(N, /perform public\._soporte_publicar_horarios\(v_s\.salon_id, v_miembro, v_datos->'horarios'\);/);
});

test('I156 · soporte_aplicar_accion conserva revoke/grant a service_role', () => {
  assert.match(N, /revoke all on function public\.soporte_aplicar_accion\(uuid, text, text, jsonb\) from public, anon, authenticated;/);
  assert.match(N, /grant execute on function public\.soporte_aplicar_accion\(uuid, text, text, jsonb\) to service_role;/);
});

test('I156 · transaccional, idempotente y sin DML destructivo', () => {
  assert.match(N, /begin;/);
  assert.match(N, /commit;/);
  assert.match(N, /notify pgrst, 'reload schema';/);
  assert.doesNotMatch(N, /drop table|delete from|truncate/i);
});
