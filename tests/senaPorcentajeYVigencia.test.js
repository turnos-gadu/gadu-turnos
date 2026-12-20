'use strict';

/**
 * I152 · Seña por porcentaje del servicio (tramos 1–3):
 *   - columnas nuevas en salones/solicitudes_reserva;
 *   - helper gadu_sena_efectiva con redondeo SQL y tope;
 *   - gadu_guardar_sena_config_v3 conserva v2;
 *   - gadu_reserva_salon expone sena_tipo/porcentaje/horas y sena_monto por servicio;
 *   - gadu_reserva_solicitud_v2 usa el helper y guarda sena_vence_en;
 *   - index.html: selector tipo + campo porcentaje (y fallback de select);
 *   - reservar.html: nota/monto por servicio usando el dato del servidor.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8').replace(/\r\n/g, '\n');
const reservar = readFileSync(join(RAIZ, 'reservar.html'), 'utf8').replace(/\r\n/g, '\n');
const i152 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i152_gadu_sena_porcentaje_y_vigencia.sql'), 'utf8').replace(/\r\n/g, '\n');
const i114 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i114_gadu_sena_instrucciones.sql'), 'utf8').replace(/\r\n/g, '\n');
const i126 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i126_gadu_atribucion.sql'), 'utf8').replace(/\r\n/g, '\n');

function entre(texto, desde, hasta) {
  const i = texto.indexOf(desde);
  const f = texto.indexOf(hasta, i + desde.length);
  assert.ok(i >= 0 && f > i, 'no se encontro ' + desde);
  return texto.slice(i, f);
}

test('I152 · columnas de seña porcentual y vencimiento con defaults compatibles', () => {
  assert.match(i152, /alter table public\.salones[\s\S]*?sena_online_tipo text not null default 'monto'/);
  assert.match(i152, /add column if not exists sena_online_porcentaje numeric\(5,2\)/);
  assert.match(i152, /add column if not exists sena_online_horas integer not null default 0/);
  assert.match(i152, /alter table public\.solicitudes_reserva[\s\S]*?sena_vence_en timestamptz/);
  assert.match(i152, /salones_sena_online_tipo_check/);
  assert.match(i152, /salones_sena_online_porcentaje_check/);
  assert.match(i152, /salones_sena_online_horas_check/);
  assert.match(i152, /check \(sena_online_tipo in \('monto', 'porcentaje'\)\)/);
  assert.match(i152, /check \(sena_online_horas >= 0 and sena_online_horas <= 168\)/);
  assert.match(i152, /create index if not exists solicitudes_sena_vence_idx/);
});

test('I152 · gadu_sena_efectiva redondea en SQL, topea al precio y hace fallback a monto fijo', () => {
  const fn = entre(i152, 'create or replace function public.gadu_sena_efectiva(', 'comment on function public.gadu_sena_efectiva');
  assert.match(fn, /p_salon_id uuid/);
  assert.match(fn, /p_precio_base integer/);
  assert.match(fn, /security definer/);
  assert.match(fn, /set search_path = public/);
  assert.match(fn, /sena_online_tipo, 'monto'\) = 'porcentaje'/);
  assert.match(fn, /coalesce\(s\.sena_online_porcentaje, 0\) > 0/);
  assert.match(fn, /coalesce\(p_precio_base, 0\) > 0/);
  assert.match(fn, /round\(coalesce\(p_precio_base, 0\) \* s\.sena_online_porcentaje \/ 100\.0\)::integer/);
  assert.match(fn, /least\(/);
  assert.match(fn, /greatest\(/);
  // Fallback fijo cuando el tipo no es porcentaje o el porcentaje es nulo/0.
  assert.match(fn, /greatest\(coalesce\(s\.sena_online_monto, 0\), 0\)/);
  // Tope al precio del servicio.
  assert.match(fn, /least\([\s\S]*?coalesce\(p_precio_base, 0\)[\s\S]*?\)/);
});

test('I152 · gadu_guardar_sena_config_v3 valida y guarda tipo, porcentaje y horas; v2 sigue existiendo', () => {
  const fn = entre(i152, 'create or replace function public.gadu_guardar_sena_config_v3(', 'comment on function public.gadu_guardar_sena_config_v3');
  assert.match(fn, /p_salon_id uuid/);
  assert.match(fn, /p_activa boolean/);
  assert.match(fn, /p_monto integer/);
  assert.match(fn, /p_instrucciones text/);
  assert.match(fn, /p_tipo text default 'monto'/);
  assert.match(fn, /p_porcentaje numeric default null/);
  assert.match(fn, /p_horas integer default null/);
  assert.match(fn, /raise exception 'sin_permisos'/);
  assert.match(fn, /tipo_sena_invalido/);
  assert.match(fn, /porcentaje_invalido/);
  assert.match(fn, /horas_invalidas/);
  assert.match(fn, /sena_online_tipo = v_tipo/);
  assert.match(fn, /sena_online_porcentaje = v_porcentaje/);
  assert.match(fn, /sena_online_horas = coalesce\(v_horas, sena_online_horas\)/);
  assert.match(i152, /revoke all on function public\.gadu_guardar_sena_config_v3\([^)]*\) from public;/);
  assert.match(i152, /grant execute on function public\.gadu_guardar_sena_config_v3\([^)]*\) to authenticated;/);

  // La v2 no se reemplaza en i152 y su definición i114 sigue intacta.
  assert.doesNotMatch(i152, /create or replace function public\.gadu_guardar_sena_config_v2/);
  assert.match(i114, /create or replace function public\.gadu_guardar_sena_config_v2\(/);
});

test('I152 · gadu_reserva_salon agrega config nueva y sena_monto efectivo por servicio sin perder claves', () => {
  const fn = entre(i152, 'create or replace function public.gadu_reserva_salon(', 'comment on function public.gadu_reserva_salon');
  assert.match(fn, /'sena_tipo'/);
  assert.match(fn, /'sena_porcentaje'/);
  assert.match(fn, /'sena_horas'/);
  assert.match(fn, /'requiere_sena'/);
  assert.match(fn, /'sena_monto'/);
  assert.match(fn, /'sena_instrucciones'/);
  assert.match(fn, /'servicios'/);
  assert.match(fn, /'precio', v\.precio_base/);
  assert.match(fn, /'sena_monto', public\.gadu_sena_efectiva\(s\.id, v\.precio_base\)/);
  // Sólo se muestra instrucciones si hay una forma de seña configurada.
  assert.match(fn, /coalesce\(s\.sena_online_tipo, 'monto'\) = 'porcentaje'/);
  assert.match(i152, /grant execute on function public\.gadu_reserva_salon\(text, uuid\) to anon, authenticated;/);
});

test('I152 · gadu_reserva_solicitud_v2 usa el helper, guarda vencimiento y conserva el contrato', () => {
  const fn = entre(i152, 'create or replace function public.gadu_reserva_solicitud_v2(', 'comment on function public.gadu_reserva_solicitud_v2');
  assert.match(fn, /v_sena_monto := public\.gadu_sena_efectiva\(p_salon_id, v_servicio\.precio_base\);/);
  assert.match(fn, /v_requiere_sena := coalesce\(v_salon\.sena_online_activa, false\) and v_sena_monto > 0;/);
  assert.match(fn, /v_sena_estado := case when v_requiere_sena then 'pendiente' else 'no_requiere' end;/);
  assert.match(fn, /v_sena_vence_en := case/);
  assert.match(fn, /now\(\) \+ make_interval\(hours => v_salon\.sena_online_horas\)/);
  assert.match(fn, /requiere_sena, sena_monto, sena_estado, sena_vence_en, estado\)/);
  assert.match(fn, /v_requiere_sena, v_sena_monto, v_sena_estado, v_sena_vence_en, 'pendiente'\)/);
  // Claves de respuesta existentes preservadas.
  for (const clave of ['id', 'estado', 'profesional_id', 'requiere_sena', 'sena_monto', 'sena_estado']) {
    assert.match(fn, new RegExp("'" + clave + "'"));
  }
  assert.match(fn, /'sena_vence_en', v_sena_vence_en/);
  // Sigue insertando snapshots de precio/duración del servicio.
  assert.match(fn, /v_servicio\.precio_base, v_servicio\.duracion_minutos/);
  // No se tocó el wrapper v3.
  assert.doesNotMatch(i152, /create or replace function public\.gadu_reserva_solicitud_v3/);
  assert.match(i126, /public\.gadu_reserva_solicitud_v2\(/);
});

test('I152 · index.html: selector de tipo y campo porcentaje en Ajustes', () => {
  const card = entre(index, '<div class="sena-config-card" id="sena-config-card">', '<div id="panel-servicios">');
  assert.match(card, /<select id="sena-tipo">/);
  assert.match(card, /<option value="monto">Monto fijo<\/option>/);
  assert.match(card, /<option value="porcentaje">Porcentaje del servicio<\/option>/);
  assert.match(card, /id="sena-porcentaje"[^>]*type="number"/);
  assert.match(card, /id="sena-porcentaje"[^>]*max="100"/);
  assert.match(card, /id="sena-monto"/);
});

test('I152 · index.html: fallback de select, contexto y guardado v3', () => {
  assert.match(index, /const CAMPOS_I152 = CAMPOS_I114 \+ ', sena_online_tipo, sena_online_porcentaje, sena_online_horas';/);
  // La primera lectura usa I152 y hay fallback a I114 antes de I111.
  const inicioCarga = index.indexOf('const CAMPOS_I152 =');
  assert.ok(inicioCarga > 0, 'no se encontro CAMPOS_I152');
  const carga = index.slice(inicioCarga, index.indexOf('if (!consultaSalon.error && consultaSalon.data', inicioCarga));
  assert.match(carga, /\.select\(CAMPOS_I152\)/);
  assert.match(carga, /\.select\(CAMPOS_I114\)/);
  assert.ok(carga.indexOf('.select(CAMPOS_I152)') < carga.indexOf('.select(CAMPOS_I114)'));
  assert.ok(carga.indexOf('.select(CAMPOS_I114)') < carga.indexOf('.select(CAMPOS_I111)'));
  assert.match(index, /contexto\.senaTipo = salon\.sena_online_tipo === 'porcentaje' \? 'porcentaje' : 'monto';/);
  assert.match(index, /contexto\.senaPorcentaje = Number\(salon\.sena_online_porcentaje\) \|\| 0;/);
  assert.match(index, /contexto\.senaHoras = Number\(salon\.sena_online_horas\) \|\| 0;/);

  const guardar = entre(index, 'async function guardarSenaConfig() {', 'function mostrarUpsellMultiStaff()');
  assert.match(guardar, /supabase\.rpc\('gadu_guardar_sena_config_v3', \{/);
  assert.match(guardar, /p_tipo: tipo/);
  assert.match(guardar, /p_porcentaje: porcentaje/);
  assert.match(guardar, /p_horas: horas/);
  assert.match(guardar, /contexto\.senaHoras = horas;/);
  assert.match(guardar, /contexto\.senaTipo = tipo;/);
  assert.match(guardar, /contexto\.senaPorcentaje = porcentaje;/);

  const pintar = entre(index, 'function pintarSenaConfig() {', 'async function guardarSenaConfig() {');
  assert.match(pintar, /getElementById\('sena-tipo'\)/);
  assert.match(pintar, /getElementById\('sena-porcentaje'\)/);
  assert.match(pintar, /contexto\.senaTipo === 'porcentaje' \? 'porcentaje' : 'monto'/);
});

test('I152 · reservar.html: la nota de seña usa el monto del servidor y se recalcula al cambiar servicio', () => {
  const fn = entre(reservar, 'function servicioActualReserva() {', 'function sumarDias(');
  assert.match(fn, /servicio\.sena_monto !== undefined/);
  assert.match(fn, /Number\(servicio\.sena_monto\)/);
  assert.match(fn, /SALON\.sena_tipo === 'porcentaje'/);
  assert.match(fn, /SALON\.sena_porcentaje/);
  // No debe recalcular el porcentaje en el navegador.
  assert.doesNotMatch(fn, /precio\s*\*\s*.*porcentaje.*\/\s*100/);
  assert.doesNotMatch(fn, /Math\.round\([\s\S]*?porcentaje[\s\S]*?\)/);

  const marcar = entre(reservar, 'function marcarServicio() {', 'function servicioActualReserva() {');
  assert.match(marcar, /pintarSenaNota\(\);/);
  // Los dos caminos de cambio de servicio pasan por marcarServicio.
  assert.match(reservar, /function elegirServicio\(id\) \{[\s\S]*?marcarServicio\(\);[\s\S]*?pintarDias\(\);/);
  assert.match(reservar, /\$\('reserva-servicio'\)\.addEventListener\('change', function \(\) \{\s*marcarServicio\(\);/);
});
