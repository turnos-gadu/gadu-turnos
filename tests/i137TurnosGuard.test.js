'use strict';

/**
 * I137 · T-03 · Guard de servidor para turnos manuales y bloqueos.
 * Contrato estático: no ejecuta SQL ni toca Supabase.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i137_gadu_turnos_guard.sql'), 'utf8');
const codigo = sql
  .split('\n')
  .filter((linea) => {
    const limpia = linea.trim();
    return !limpia.startsWith('--') && !limpia.startsWith('*') && !limpia.startsWith('/*');
  })
  .join('\n');

test('I137 · trigger sobre turnos con lock, duración y códigos de error', () => {
  assert.match(sql, /create or replace function public\.gadu_validar_turno_guard\(\)/);
  assert.match(sql, /security definer/);
  assert.match(sql, /set search_path = public/);
  assert.match(sql, /pg_advisory_xact_lock/);
  assert.match(sql, /coalesce\(new\.staff_user_id::text, 'owner'\)/);
  assert.match(sql, /servicios s/);
  assert.match(sql, /duracion_invalida/);
  assert.match(sql, /turno_solapado/);
  assert.match(sql, /turno_bloqueado/);
  assert.match(sql, /turno_fuera_horario/);
  assert.match(sql, /profesional_no_disponible/);
  assert.match(sql, /horarios_legacy/);
});

test('I137 · trigger BEFORE INSERT/UPDATE con campos de agenda', () => {
  assert.match(sql, /drop trigger if exists trg_turnos_guard on public\.turnos/);
  assert.match(sql, /create trigger trg_turnos_guard/);
  assert.match(sql, /before insert or update of appointment_date, appointment_time, staff_user_id, servicio_id, status/);
});

test('I137 · cancelados y updates sin cambio de agenda no revalidan', () => {
  assert.match(sql, /if v_status in \('cancelled', 'cancelado'\) then\s+return new;/);
  assert.match(sql, /old\.appointment_date is not distinct from new\.appointment_date/);
  assert.match(sql, /old\.appointment_time is not distinct from new\.appointment_time/);
  assert.match(sql, /old\.staff_user_id is not distinct from new\.staff_user_id/);
  assert.match(sql, /old\.servicio_id is not distinct from new\.servicio_id/);
});

test('I137 · no agrega trigger sobre profesional_bloqueos ni redefine No disponible', () => {
  assert.doesNotMatch(codigo, /create trigger[\s\S]{0,200}on public\.profesional_bloqueos/i);
  assert.doesNotMatch(codigo, /create or replace function public\.gadu_marcar_no_disponible/i);
  assert.match(sql, /gadu_guardar_bloqueo/);
  assert.match(sql, /turno_solapado/);
});

test('I137 · permisos y preflight', () => {
  assert.match(sql, /revoke all on function public\.gadu_validar_turno_guard\(\) from public, anon, authenticated/);
  assert.match(sql, /grant execute on function public\.gadu_validar_turno_guard\(\) to service_role/);
  assert.match(sql, /revoke all on function public\.gadu_guardar_bloqueo/);
  assert.match(sql, /grant execute on function public\.gadu_guardar_bloqueo\(uuid, date, time, time, text, bigint, boolean\) to authenticated/);
  assert.match(sql, /PREFLIGHT DE LECTURA/);
  assert.match(sql, /turnos_intervalo/);
});
