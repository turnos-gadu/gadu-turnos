'use strict';

/**
 * I138 · horario publicado explícito.
 * Pruebas estáticas: no tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const i138 = leer('supabase/sql/i138_gadu_horario_publicado.sql');
const index = leer('index.html');
const reservar = leer('reservar.html');

function bloque(texto, desde, hasta) {
  const inicio = texto.indexOf(desde);
  assert.ok(inicio >= 0, `falta ${desde}`);
  const fin = texto.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} después de ${desde}`);
  return texto.slice(inicio, fin);
}

const disponibilidad = bloque(
  i138,
  'create or replace function public.gadu_reserva_disponibilidad(',
  'comment on function public.gadu_reserva_disponibilidad('
);
const publicar = bloque(
  i138,
  'create or replace function public.gadu_publicar_horario_semanal(',
  'revoke all on function public.gadu_publicar_horario_semanal('
);
const salon = bloque(
  i138,
  'create or replace function public.gadu_reserva_salon(',
  'revoke all on function public.gadu_reserva_salon('
);
const completo = bloque(
  i138,
  'create or replace function public.gadu_guardar_profesional_completo(',
  'revoke all on function public.gadu_guardar_profesional_completo('
);

test('i138 · columna, backfill seguro e idempotencia', () => {
  assert.match(i138, /add column if not exists horario_publicado_en timestamptz;/i);
  assert.match(i138, /comment on column public\.miembros_salon\.horario_publicado_en/);
  const backfill = bloque(i138, 'update public.miembros_salon m', 'create or replace function public.gadu_reserva_disponibilidad(');
  assert.match(backfill, /set horario_publicado_en = now\(\)/i);
  assert.match(backfill, /where m\.horario_publicado_en is null/);
  assert.match(backfill, /coalesce\(m\.horarios_legacy, false\)/);
  assert.match(backfill, /from public\.profesional_horarios h[\s\S]*?where h\.miembro_id = m\.id[\s\S]*?and h\.salon_id = m\.salon_id/);
  assert.match(i138, /begin;/);
  assert.match(i138, /commit;/);
  assert.match(i138, /notify pgrst, 'reload schema';/);
  // No se toca la lógica de permisos ni de guardado de horarios de i133.
  assert.doesNotMatch(i138, /create or replace function public\.gadu_guardar_horarios/);
});

test('i138 · semana vacía publicada queda configurada y cerrada', () => {
  assert.match(publicar, /perform public\.gadu_guardar_horarios\(p_miembro_id, p_horarios\);/);
  assert.match(publicar, /set horarios_legacy = false,\s*horario_publicado_en = now\(\)/);
  assert.match(disponibilidad, /and m\.horario_publicado_en is not null\s*\) into v_configurado;/);
  assert.match(disponibilidad, /'configurado', v_configurado,\s*'cerrado', true,\s*'motivo', 'fecha_pasada'/);
  assert.match(disponibilidad, /v_cerrado := v_configurado\s+and not exists/);
  assert.match(disponibilidad, /fallback legado 09-20 sigue siendo agenda abierta/);
  assert.match(disponibilidad, /coalesce\(m\.horarios_legacy, false\)\s+and not exists[\s\S]*?from public\.profesional_horarios h2/);
  assert.match(salon, /'publicado', \(m\.horario_publicado_en is not null\)/);
});

test('i138 · profesional nuevo sin filas no queda publicado', () => {
  // El backfill sólo toca miembros con filas o con legado explícito.
  const backfillInicio = i138.indexOf('update public.miembros_salon m');
  const backfillFin = i138.indexOf('create or replace function public.gadu_reserva_disponibilidad(', backfillInicio);
  const backfill = i138.slice(backfillInicio, backfillFin);
  assert.doesNotMatch(backfill, /set horario_publicado_en = now\(\)[\s\S]*?where true/);
  assert.match(backfill, /where m\.horario_publicado_en is null/);
  assert.match(disponibilidad, /m\.horario_publicado_en is not null/);
  assert.doesNotMatch(salon, /exists \([\s\S]*?public\.profesional_horarios h[\s\S]*?'publicado'/);
});

test('T-07 · editar sólo perfil no apaga legacy ni marca publicado', () => {
  assert.match(completo, /if v_salon is null or not public\.es_owner\(v_salon\) then/);
  const inicioIf = completo.indexOf('if p_horarios is not null then');
  const setLegacy = completo.indexOf('set horarios_legacy = false');
  const setFlag = completo.indexOf('horario_publicado_en = now()');
  const finIf = completo.indexOf('end if;', inicioIf);
  assert.ok(inicioIf > 0, 'falta el branch p_horarios is not null');
  assert.ok(setLegacy > inicioIf && setLegacy < finIf, 'horarios_legacy se toca fuera del branch de publicación');
  assert.ok(setFlag > inicioIf && setFlag < finIf, 'el flag se toca fuera del branch de publicación');
  assert.match(completo, /-- I138[^\n]*p_horarios NULL = solo perfil\/servicios/);
  assert.match(completo, /perform public\.gadu_guardar_servicios_profesional\(/);
});

test('T-07 · UI owner envía p_horarios NULL cuando no toca la grilla', () => {
  assert.match(index, /function hayCambiosHorarioEnGrilla\(\)/);
  assert.match(index, /const publicarHorario = esStaff\(\) \|\| hayCambiosHorarioEnGrilla\(\);/);
  assert.match(index, /p_horarios: publicarHorario \? horarios : null/);
  assert.match(index, /Guardar perfil/);
  assert.match(index, /Guardar y publicar/);
});

test('i138 · staff y owner conservan sus permisos', () => {
  assert.match(publicar, /perform public\.gadu_guardar_horarios\(p_miembro_id, p_horarios\);/);
  assert.match(completo, /public\.es_owner\(v_salon\)/);
  assert.match(completo, /perform public\.gadu_guardar_horarios\([\s\S]*?p_miembro_id, p_horarios/);
  assert.match(i138, /grant execute on function public\.gadu_publicar_horario_semanal\(uuid, jsonb\) to authenticated;/);
  assert.match(i138, /grant execute on function public\.gadu_guardar_profesional_completo\([^;]*\) to authenticated;/);
  assert.doesNotMatch(i138, /grant execute on function public\.gadu_publicar_horario_semanal[^;]*to anon/);
  assert.match(i138, /revoke all on function public\.gadu_publicar_horario_semanal\(uuid, jsonb\) from public, anon;/);
});

test('i138 · frontend usa el flag y mantiene fallback si todavía no se aplicó', () => {
  assert.match(index, /hasOwnProperty\.call\(miembro, 'horario_publicado_en'\)/);
  assert.match(index, /if \(!miembro\.horario_publicado_en\) return \{ texto: 'Sin horario publicado'/);
  assert.match(index, /Compatibilidad mientras i138 no esté aplicada/);
  assert.match(index, /horarios_legacy === true/);
  assert.match(index, /select\('id, user_id, email, nombre, rol, activo, telefono_publico, telefono_publico_visible, color_agenda, horarios_legacy, horario_publicado_en'\)/);
});

test('T-12 · reservar prioriza cerrado y avisa si no hay profesionales publicados', () => {
  assert.match(reservar, /id="profesional-aviso"/);
  assert.match(reservar, /profesionales con horarios publicados/);
  assert.match(reservar, /if \(!PROFESIONALES\.length\)/);
  const inicio = reservar.indexOf('function pintarHoras(');
  const fin = reservar.indexOf('function elegirHora(', inicio);
  const horas = reservar.slice(inicio, fin);
  const cerrado = horas.indexOf('aviso.textContent = cerrado');
  const noConfig = horas.indexOf('!configurado');
  assert.ok(cerrado >= 0 && noConfig > cerrado, 'cerrado debe evaluarse antes de !configurado');
});
