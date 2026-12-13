'use strict';

/**
 * P0 · precedencia de slug, horarios reales y ownership en aprobación.
 *
 *   · /reservar/<slug> manda sobre ?slug=; si se mezclan, no carga salón;
 *   · i123 elimina el fallback 09–20 salvo legado explícito por profesional;
 *   · i124 revalida horario al aprobar y evita user_id del aprobador;
 *   · tornero deja de prometer el fallback universal.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const reservar = leer('reservar.html');
const index = leer('index.html');
const i123 = leer('supabase/sql/i123_gadu_slots_reales.sql');
const i124 = leer('supabase/sql/i124_gadu_aprobacion_ownership.sql');

test('reservar · path manda y no mezcla slug/salon', () => {
  assert.match(reservar, /return String\(slugDeRuta\(\) \|\| params\.get\('slug'\) \|\| ''\)\.trim\(\);/);
  assert.match(reservar, /if \(rutaSlug && querySlug && rutaSlug\.toLowerCase\(\) !== querySlug\.toLowerCase\(\)\)/);
  assert.match(reservar, /if \(\(rutaSlug \|\| querySlug\) && salonId\)/);
  assert.match(reservar, /mezcla dos salones distintos/);
  assert.match(reservar, /var slug = rutaSlug \|\| querySlug;/);
});

test('i123 · fallback 09–20 solo con horarios_legacy', () => {
  assert.match(i123, /add column if not exists horarios_legacy boolean not null default false/);
  assert.match(i123, /where p\.horarios_legacy[\s\S]*?and not exists/);
  assert.match(i123, /create or replace function public\.gadu_reserva_disponibilidad\(/);
  assert.match(i123, /grant execute on function public\.gadu_reserva_disponibilidad\(uuid, uuid, bigint, date\) to anon, authenticated;/);
  assert.doesNotMatch(i123, /where not exists \(\s*select 1 from public\.profesional_horarios h2/);
});

test('i124 · defaults limpios y aprobación revalida horario', () => {
  assert.match(i124, /alter table public\.clientes alter column user_id set default null;/);
  assert.match(i124, /alter table public\.turnos\s+alter column user_id set default null;/);
  assert.match(i124, /horario_no_disponible/);
  assert.match(i124, /horarios_legacy/);
  assert.match(i124, /v_miembro\s+uuid/);
  assert.match(i124, /m\.user_id = v_cliente_user/);
  assert.match(i124, /update public\.clientes set user_id = null where id = v_cliente;/);
  assert.match(i124, /values\s*\(s\.salon_id, v_cliente_user, v_cliente,/);
});

test('index · el tornero no promete 09–20 universal', () => {
  assert.match(index, /no se ofrecerán horarios hasta que agregues al menos uno/);
  assert.match(index, /fallback explícito/);
  assert.doesNotMatch(index, /si no agregás ninguno, la reserva usa 09:00–20:00 por defecto/);
});
