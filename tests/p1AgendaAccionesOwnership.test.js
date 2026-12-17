'use strict';

/**
 * P1-B · F-12 · i142
 * Ownership/membresía activa en acciones de agenda.
 * Pruebas estáticas: no ejecutan SQL ni red.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const i142 = leer('supabase/sql/i142_gadu_agenda_acciones_ownership.sql');

function slice(texto, desde, hasta) {
  const inicio = texto.indexOf(desde);
  assert.ok(inicio >= 0, `falta ${desde}`);
  const fin = texto.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta}`);
  return texto.slice(inicio, fin);
}

const marcar = slice(i142, 'create or replace function public.gadu_marcar_no_disponible(', 'create or replace function public.gadu_deshacer_aprobacion(');
const deshacer = slice(i142, 'create or replace function public.gadu_deshacer_aprobacion(', 'create or replace function public.solicitud_rechazar(');
const rechazar = slice(i142, 'create or replace function public.solicitud_rechazar(', 'revoke all on function public.gadu_marcar_no_disponible(');

test('i142 · migración idempotente, transacción, notify y funciones mínimas', () => {
  assert.equal((i142.match(/create or replace function/g) || []).length, 3);
  assert.match(i142, /begin;/);
  assert.match(i142, /commit;/);
  assert.match(i142, /notify pgrst, 'reload schema';/);
  assert.match(i142, /create or replace function public\.gadu_marcar_no_disponible\(/);
  assert.match(i142, /create or replace function public\.gadu_deshacer_aprobacion\(/);
  assert.match(i142, /create or replace function public\.solicitud_rechazar\(/);
});

test('F-12 · owner conserva acceso total en las tres acciones', () => {
  assert.match(marcar, /v_es_owner := public\.es_owner\(v_salon\);/);
  assert.match(marcar, /if not v_es_owner and not \(/);
  assert.match(deshacer, /v_es_owner := public\.es_owner\(v_salon\);/);
  assert.match(deshacer, /if not v_es_owner and not \(/);
  assert.match(rechazar, /public\.es_owner\(s\.salon_id\)/);
  assert.doesNotMatch(i142, /coalesce\(m\.activo, true\)/);
});

test('F-12 · staff/profesional propio activo queda autorizado; staff ajeno y ex-empleada no', () => {
  // En las tres acciones la asignación por staff_user_id exige un miembro activo del salón.
  assert.match(marcar, /v_s\.staff_user_id is not distinct from v_uid and exists \([\s\S]*?m\.activo is true/);
  assert.match(marcar, /v_t\.staff_user_id is not distinct from v_uid[\s\S]*?m\.activo is true/);
  assert.match(deshacer, /v_s\.staff_user_id is not distinct from v_uid and exists \([\s\S]*?m\.activo is true/);
  assert.match(rechazar, /s\.staff_user_id is not distinct from v_uid and exists \([\s\S]*?m\.activo is true/);

  // La rama por profesional asignado compara m.id y exige m.user_id = actor + activo.
  assert.match(marcar, /m\.id = v_s\.profesional_id[\s\S]*?m\.user_id = v_uid[\s\S]*?m\.activo is true/);
  assert.match(deshacer, /m\.id = v_s\.profesional_id[\s\S]*?m\.user_id = v_uid[\s\S]*?m\.activo is true/);
  assert.match(rechazar, /m\.id = s\.profesional_id[\s\S]*?m\.user_id = v_uid[\s\S]*?m\.activo is true/);
});

test('F-12 · se preservan FOR UPDATE, firma, grants y alias de rechazo', () => {
  assert.ok((marcar.match(/for update/gi) || []).length >= 3);
  assert.ok((deshacer.match(/for update/gi) || []).length >= 2);
  assert.match(rechazar, /for update/);
  assert.match(i142, /revoke all on function public\.gadu_marcar_no_disponible\(bigint, bigint, text\) from public, anon;/);
  assert.match(i142, /grant execute on function public\.gadu_marcar_no_disponible\(bigint, bigint, text\) to authenticated;/);
  assert.match(i142, /revoke all on function public\.gadu_deshacer_aprobacion\(bigint\) from public, anon;/);
  assert.match(i142, /grant execute on function public\.gadu_deshacer_aprobacion\(bigint\) to authenticated;/);
  assert.match(i142, /grant execute on function public\.solicitud_rechazar\(bigint, text\) to authenticated;/);
  assert.match(rechazar, /v_uid uuid := auth\.uid\(\);/);
  assert.match(i142, /security definer[\s\S]*?set search_path = public/);
});

test('F-12 · hardening de tres valores en solicitud_rechazar de i141', () => {
  // i141 usaba `= v_uid` para staff_user_id; con NULL podía quedar NULL y no rechazar.
  // i142 agrega la versión null-safe sin modificar el archivo i141.
  assert.match(rechazar, /s\.staff_user_id is not distinct from v_uid/);
  assert.match(rechazar, /public\.es_owner\(s\.salon_id\)/);
  assert.match(rechazar, /s\.profesional_id/);
});
