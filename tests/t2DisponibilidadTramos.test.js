'use strict';

/**
 * T2/I149 · disponibilidad con tramos fusionados, paso 15 min y badge real.
 * Pruebas estáticas: no ejecutan SQL ni red.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, readdirSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const i149 = leer('supabase/sql/i149_gadu_disponibilidad_tramos_fusionados.sql');
const reservar = leer('reservar.html');

function cuerpoDisponibilidad(sql) {
  const inicio = sql.indexOf('create or replace function public.gadu_reserva_disponibilidad(');
  assert.ok(inicio >= 0, 'falta gadu_reserva_disponibilidad');
  const fin = sql.indexOf('\nend $$;', inicio);
  assert.ok(fin > inicio, 'falta cierre de gadu_reserva_disponibilidad');
  return sql.slice(inicio, fin + '\nend $$;'.length);
}

function sinComentarios(texto) {
  return texto.split('\n').filter((l) => !/^\s*--/.test(l)).join('\n');
}

const fn = cuerpoDisponibilidad(i149);

test('i149 existe y es la migración más nueva', () => {
  const archivos = readdirSync(join(RAIZ, 'supabase', 'sql'));
  const versiones = archivos
    .map((nombre) => Number((nombre.match(/^i(\d+)_/) || [])[1]))
    .filter((n) => Number.isFinite(n));
  assert.ok(versiones.includes(149), 'falta supabase/sql/i149_*.sql');
  assert.ok(Math.max(...versiones) >= 149, 'i149 quedó por detrás de la última migración');
});

test('T2 · i149 fusiona tramos adyacentes/solapados antes de generate_series', () => {
  const codigo = sinComentarios(fn);
  for (const cte of ['horarios_ordenados', 'horarios_saltos', 'horarios_grupos', 'horarios_fusionados']) {
    assert.match(codigo, new RegExp('\\b' + cte + '\\s+as\\s*\\('), 'falta CTE ' + cte);
  }
  assert.match(codigo, /lag\(o\.max_fin_hasta\) over/);
  assert.match(codigo, /sum\(s\.nuevo_grupo\) over/);
  assert.match(codigo, /group by g\.miembro_id, g\.grupo/);
  assert.match(codigo, /join horarios_fusionados h on h\.miembro_id = p\.miembro_id/);
  assert.doesNotMatch(codigo, /join horarios h on h\.miembro_id = p\.miembro_id/);
});

test('T2 · granularidad de slots alineada a 15 min (no 30)', () => {
  const codigo = sinComentarios(fn);
  assert.match(codigo, /interval '15 minutes'/);
  assert.doesNotMatch(codigo, /interval '30 minutes'/);
  assert.match(codigo, /generate_series\(/);
  assert.match(codigo, /make_interval\(mins => v_duracion\)/);
});

test('T2 · conserva contrato, seguridad, filtros y fallback legacy', () => {
  const codigo = sinComentarios(fn);
  assert.match(codigo, /p_salon_id\s+uuid,\s*p_profesional_id\s+uuid,\s*p_servicio_id\s+bigint,\s*p_fecha\s+date/);
  assert.match(codigo, /security definer/i);
  assert.match(codigo, /set search_path = public/i);
  assert.match(codigo, /horarios_legacy/);
  assert.match(codigo, /public\.gadu_es_pro\(s\.id\) or m\.rol = 'owner'/);
  assert.match(codigo, /m\.horario_publicado_en is not null/);
  assert.match(codigo, /profesional_bloqueos/);
  assert.match(codigo, /solicitudes_reserva/);
  assert.match(codigo, /v_cerrado/);
});

test('T2 · i149 es transaccional e idempotente y mantiene grants', () => {
  const sql = sinComentarios(i149);
  assert.match(sql, /^begin;/m);
  assert.match(sql, /^commit;/m);
  assert.match(sql, /notify pgrst, 'reload schema';/);
  assert.match(sql, /revoke all on function public\.gadu_reserva_disponibilidad\(uuid, uuid, bigint, date\) from public;/);
  assert.match(sql, /grant execute on function public\.gadu_reserva_disponibilidad\(uuid, uuid, bigint, date\) to anon, authenticated;/);
  assert.doesNotMatch(sql, /drop function|drop table|delete from|truncate/i);
});

test('T2 · reservar.html no infiere Cerrado hoy de servicios; usa la disponibilidad', () => {
  const inicio = reservar.indexOf('function pintarProfesionales()');
  const fin = reservar.indexOf('function elegirProfesional(', inicio);
  assert.ok(inicio > 0 && fin > inicio, 'falta pintarProfesionales');
  const pintar = reservar.slice(inicio, fin);
  assert.doesNotMatch(pintar, /chip-badge/);
  assert.doesNotMatch(pintar, /Cerrado hoy/);
  assert.doesNotMatch(pintar, /prof\.servicios/);

  assert.match(reservar, /function actualizarBadgeCerradoHoy\(profesionalId, resultadoHoy\)/);
  assert.match(reservar, /resultadoHoy\.cerrado/);
  assert.match(reservar, /resultadoHoy\.slots/);
  assert.match(reservar, /actualizarBadgeCerradoHoy\(profesionalId, resultados\[0\] \|\| null\);/);
  assert.match(reservar, /chip-badge cerrado/);
  assert.match(reservar, /Cerrado hoy/);
});
