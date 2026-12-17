'use strict';

/**
 * P1-A · i141
 * F-10: disponibilidad/v2 solo consideran profesionales publicados.
 * F-11: rechazo solo por owner o staff/profesional asignado activo.
 * Pruebas estáticas: no ejecutan SQL ni red.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const i141 = leer('supabase/sql/i141_gadu_agenda_visibilidad_ownership.sql');
const i69 = leer('supabase/sql/i69_solicitudes.sql');

function slice(texto, desde, hasta) {
  const inicio = texto.indexOf(desde);
  assert.ok(inicio >= 0, `falta ${desde}`);
  const fin = texto.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta}`);
  return texto.slice(inicio, fin);
}

const disponibilidad = slice(i141, 'create or replace function public.gadu_reserva_disponibilidad(', 'create or replace function public.gadu_reserva_solicitud_v2(');
const solicitudV2 = slice(i141, 'create or replace function public.gadu_reserva_solicitud_v2(', 'create or replace function public.solicitud_rechazar(');
const rechazar = slice(i141, 'create or replace function public.solicitud_rechazar(', 'revoke all on function public.gadu_reserva_disponibilidad(');

test('i141 · tres funciones, transacción, notify y grafo de permisos', () => {
  assert.equal((i141.match(/create or replace function/g) || []).length, 3);
  assert.match(i141, /begin;/);
  assert.match(i141, /commit;/);
  assert.match(i141, /notify pgrst, 'reload schema';/);
  assert.match(i141, /revoke all on function public\.gadu_reserva_disponibilidad\(uuid, uuid, bigint, date\) from public;/);
  assert.match(i141, /grant execute on function public\.gadu_reserva_disponibilidad\(uuid, uuid, bigint, date\) to anon, authenticated;/);
  assert.match(i141, /revoke all on function public\.gadu_reserva_solicitud_v2\([^)]*\) from public;/);
  assert.match(i141, /grant execute on function public\.gadu_reserva_solicitud_v2\([^)]*\) to anon, authenticated;/);
  assert.match(i141, /revoke all on function public\.solicitud_rechazar\(bigint, text\) from public;/);
  assert.match(i141, /grant execute on function public\.solicitud_rechazar\(bigint, text\) to authenticated;/);
  assert.doesNotMatch(i141, /create or replace function public\.gadu_publicar_horario_semanal/);
  assert.doesNotMatch(i141, /create or replace function public\.gadu_guardar_profesional_completo/);
});

test('F-10 · disponibilidad filtra publicados pero conserva cerrados y fallback legacy', () => {
  assert.match(disponibilidad, /security definer[\s\S]*?set search_path = public/);
  const cte = slice(disponibilidad, 'with profesionales as (', '),');
  assert.match(cte, /and m\.horario_publicado_en is not null/);
  assert.ok(cte.indexOf('m.horario_publicado_en is not null') > cte.indexOf('m.rol = \'owner\''));
  assert.doesNotMatch(cte, /profesional_horarios/);
  assert.doesNotMatch(cte, /not exists/);
  assert.match(disponibilidad, /select p\.miembro_id, time '09:00', time '20:00'/);
  assert.match(disponibilidad, /where p\.horarios_legacy[\s\S]*?and not exists/);
  assert.match(disponibilidad, /v_configurado boolean := false/);
  assert.match(disponibilidad, /and m\.horario_publicado_en is not null[\s\S]*?into v_configurado/);
});

test('F-10 · solicitud_v2 no elige un profesional no publicado', () => {
  const seleccion = slice(solicitudV2, 'select m.id, m.user_id, m.rol', 'if not found then');
  assert.match(seleccion, /and m\.horario_publicado_en is not null/);
  assert.match(seleccion, /and m\.activo/);
  assert.match(seleccion, /and m\.user_id is not null/);
  assert.match(solicitudV2, /if not found then[\s\S]*?profesional_no_disponible/);
});

test('F-11 · rechazo exige owner o asignado con membresía activa', () => {
  assert.match(rechazar, /security definer[\s\S]*?set search_path = public/);
  assert.match(rechazar, /if v_uid is null then[\s\S]*?sin_sesion/);
  assert.match(rechazar, /for update/);
  assert.match(rechazar, /public\.es_owner\(s\.salon_id\)/);
  assert.match(rechazar, /s\.staff_user_id = v_uid/);
  assert.match(rechazar, /m\.user_id = v_uid/);
  assert.match(rechazar, /m\.activo is true/);
  assert.match(rechazar, /m\.id = s\.profesional_id/);
  assert.doesNotMatch(rechazar, /es_miembro\(s\.salon_id\)/);
  assert.doesNotMatch(rechazar, /coalesce\(m\.activo, true\)/);
  assert.match(rechazar, /s\.estado <> 'pendiente'/);
  assert.match(rechazar, /update public\.solicitudes_reserva/);
  // El alias histórico debe seguir existiendo y delegando en solicitud_rechazar.
  const alias = slice(i69, 'create or replace function public.rechazar_solicitud(', 'revoke all on function public.rechazar_solicitud(');
  assert.match(alias, /public\.solicitud_rechazar/);
});
