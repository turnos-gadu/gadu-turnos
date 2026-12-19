'use strict';

/**
 * I151 · Modo "casilla = inicio de turno" (SQL).
 * Pruebas estáticas: no ejecutan SQL ni red.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, readdirSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const sql = leer('supabase/sql/i151_gadu_casilla_inicio_turno.sql');

function bloque(desde, hasta, texto) {
  const fuente = texto || sql;
  const i = fuente.indexOf(desde);
  assert.ok(i >= 0, 'falta ' + desde);
  const f = fuente.indexOf(hasta, i + desde.length);
  assert.ok(f > i, 'falta ' + hasta);
  return fuente.slice(i, f);
}

function sinComentarios(texto) {
  return texto.split('\n').filter((linea) => !linea.trim().startsWith('--')).join('\n');
}

const disponibilidad = bloque(
  'create or replace function public.gadu_reserva_disponibilidad(',
  'revoke all on function public.gadu_reserva_disponibilidad('
);
const aprobar = bloque(
  'create or replace function public.solicitud_aprobar(',
  'revoke all on function public.solicitud_aprobar('
);
const guardia = bloque(
  'create or replace function public.gadu_validar_turno_guard()',
  'revoke all on function public.gadu_validar_turno_guard()'
);

test('I151 · migración nueva idempotente, sin redefinir la RPC de rango', () => {
  const versiones = readdirSync(join(RAIZ, 'supabase', 'sql'))
    .map((nombre) => Number((nombre.match(/^i(\d+)_/) || [])[1]))
    .filter((n) => Number.isFinite(n));
  assert.ok(versiones.includes(151), 'falta i151_*.sql');
  assert.ok(Math.max(...versiones) >= 151);
  assert.match(sql, /^begin;/m);
  assert.match(sql, /^commit;/m);
  assert.match(sql, /notify pgrst, 'reload schema';/);
  assert.match(sql, /create or replace function public\.gadu_reserva_disponibilidad\(/);
  assert.match(sql, /create or replace function public\.solicitud_aprobar\(/);
  assert.match(sql, /create or replace function public\.gadu_validar_turno_guard\(/);
  assert.doesNotMatch(sql, /create or replace function public\.gadu_reserva_disponibilidad_rango/);
  assert.doesNotMatch(sql, /drop function/i);
});

test('I151 · disponibilidad: cada casilla de 15 min es un inicio, sin exigir duración dentro de la fila', () => {
  const fn = sinComentarios(disponibilidad);
  assert.match(fn, /false as es_legacy/);
  assert.match(fn, /true as es_legacy/);
  assert.match(fn, /partition by h\.miembro_id, h\.es_legacy/);
  assert.match(fn, /interval '15 minutes'/);
  // Alineación del inicio al primer múltiplo de 15 min dentro de la fila.
  assert.match(fn, /make_interval\(mins => \(15 - \(extract\(minute from b\.hora_inicio\)::int % 15\)\) % 15\)/);
  // Filas marcadas: terminan en el minuto anterior a hora_fin (no fin - duración);
  // el legacy conserva la regla vieja.
  assert.match(fn, /case when b\.es_legacy then make_interval\(mins => v_duracion\)\s+else interval '15 minutes'/);
  // Tope medianoche.
  assert.match(fn, /g\.slot_ts \+ make_interval\(mins => v_duracion\) < \(p_fecha \+ 1\)::timestamp/);
  // Se conservan los filtros de conflicto con duración completa.
  assert.match(fn, /from public\.profesional_bloqueos bl/);
  assert.match(fn, /from public\.turnos t/);
  assert.match(fn, /t\.status not in \('cancelled', 'cancelado'\)/);
  assert.match(fn, /from public\.solicitudes_reserva sr/);
  assert.match(fn, /sr\.estado = 'pendiente'/);
  assert.match(fn, /g\.slot_ts\s*< \(p_fecha \+ sr\.hora\)::timestamp/);
  assert.match(fn, /security definer/i);
  assert.match(fn, /set search_path = public/);
});

test('I151 · legacy 09-20 conserva la regla de rango anterior', () => {
  const fn = sinComentarios(disponibilidad);
  assert.match(fn, /where p\.horarios_legacy/);
  assert.match(fn, /time '09:00', time '20:00', true as es_legacy/);
  assert.match(fn, /case when b\.es_legacy then interval '0'/);
  assert.match(fn, /case when b\.es_legacy then make_interval\(mins => v_duracion\)/);
  assert.match(fn, /if v_salon\.activo is not true/);
  assert.match(fn, /m\.horario_publicado_en is not null/);
});

test('I151 · aprobación: hora = casilla de inicio (15 min) y sin cruzar medianoche', () => {
  const fn = sinComentarios(aprobar);
  assert.match(fn, /extract\(second from s\.hora\) = 0/);
  assert.match(fn, /mod\(extract\(minute from s\.hora\)::int, 15\) = 0/);
  assert.match(fn, /s\.hora >= h\.hora_inicio/);
  assert.match(fn, /s\.hora <= h\.hora_fin - interval '15 minutes'/);
  assert.doesNotMatch(fn, /\(s\.hora \+ make_interval\(mins => v_duracion\)\) <= h\.hora_fin/);
  assert.match(fn, /if \(s\.fecha::timestamp \+ s\.hora \+ make_interval\(mins => v_duracion\)\)::date <> s\.fecha then/);
  assert.match(fn, /raise exception 'duracion_invalida'/);
  // No se pierden ownership, locks, sena, bloqueos ni solapes.
  assert.match(fn, /pg_advisory_xact_lock/);
  assert.match(fn, /sena_pendiente/);
  assert.match(fn, /public\.es_owner\(s\.salon_id\)/);
  assert.match(fn, /from public\.profesional_bloqueos bl/);
  assert.match(fn, /horario_ocupado/);
  // Fallback legacy intacto.
  assert.match(fn, /s\.hora >= time '09:00'/);
  assert.match(fn, /\(s\.hora \+ make_interval\(mins => v_duracion\)\) <= time '20:00'/);
});

test('I151 · trigger de turnos: misma regla de inicio, sin perder solapes/bloqueos/duración', () => {
  const fn = sinComentarios(guardia);
  assert.match(fn, /extract\(second from new\.appointment_time\) = 0/);
  assert.match(fn, /mod\(extract\(minute from new\.appointment_time\)::int, 15\) = 0/);
  assert.match(fn, /new\.appointment_time >= h\.hora_inicio/);
  assert.match(fn, /new\.appointment_time <= h\.hora_fin - interval '15 minutes'/);
  assert.match(fn, /v_fin::date <> new\.appointment_date/);
  assert.doesNotMatch(fn, /v_fin::time <= h\.hora_fin/);
  assert.match(fn, /turno_solapado/);
  assert.match(fn, /turno_bloqueado/);
  assert.match(fn, /turno_fuera_horario/);
  assert.match(fn, /new\.appointment_time >= time '09:00'/);
  assert.match(fn, /v_fin::time <= time '20:00'/);
  assert.match(sql, /drop trigger if exists trg_turnos_guard on public\.turnos/);
  assert.match(sql, /create trigger trg_turnos_guard/);
});

test('I151 · grants: disponibilidad anon/authenticated, aprobación authenticated, guard service_role', () => {
  assert.match(sql, /revoke all on function public\.gadu_reserva_disponibilidad\(uuid, uuid, bigint, date\) from public;/);
  assert.match(sql, /grant execute on function public\.gadu_reserva_disponibilidad\(uuid, uuid, bigint, date\) to anon, authenticated;/);
  assert.match(sql, /revoke all on function public\.solicitud_aprobar\(bigint\) from public;/);
  assert.match(sql, /grant execute on function public\.solicitud_aprobar\(bigint\) to authenticated;/);
  assert.match(sql, /revoke all on function public\.gadu_validar_turno_guard\(\) from public, anon, authenticated;/);
  assert.match(sql, /grant execute on function public\.gadu_validar_turno_guard\(\) to service_role;/);
  // No se abren permisos de escritura a anon.
  assert.doesNotMatch(sql, /grant execute on function public\.solicitud_aprobar[^;]*to anon/);
});
