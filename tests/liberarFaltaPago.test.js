'use strict';

/**
 * B1 + E1–E3 (GADU Turnos):
 *   - B1: #exito-wa avisa que se envíe la captura del comprobante (sin adjunto automático).
 *   - E1: migración i150 agrega liberado_en / motivo_liberacion y RPC atómica
 *     gadu_liberar_por_falta_pago (turno -> cancelled; solicitud -> rechazada).
 *   - E2: la RPC no inserta profesional_bloqueos; i149 libera el slot.
 *   - E3: botón con confirmación, badge/filtro derivado del motivo, sin cambiar
 *     ESTADOS_VALIDOS ni las finanzas (status subyacente cancelled).
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const reservar = readFileSync(join(RAIZ, 'reservar.html'), 'utf8');
const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i150_gadu_liberar_por_falta_pago.sql'), 'utf8');
const i149 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i149_gadu_disponibilidad_tramos_fusionados.sql'), 'utf8');

function entre(texto, desde, hasta) {
  const i = texto.indexOf(desde);
  const f = texto.indexOf(hasta, i + desde.length);
  assert.ok(i >= 0 && f > i, 'no se encontro ' + desde);
  return texto.slice(i, f);
}

function sinComentarios(texto) {
  return texto.split('\n').filter(function (linea) { return !linea.trim().startsWith('--'); }).join('\n');
}

test('B1 · tras reservar con seña, exito-wa pide enviar la captura del comprobante', () => {
  const fn = entre(reservar, 'async function enviar(evento) {', '</script>');
  assert.match(fn, /Te envío la captura del comprobante de la seña por WhatsApp\./);
  assert.match(fn, /Enviá la captura del comprobante de la seña por WhatsApp\. El botón de abajo abre el chat; la captura se adjunta manualmente\./);
  assert.match(fn, /enlaceWa\.textContent = requiereSena \? 'Enviar la captura del comprobante por WhatsApp' : 'Abrir WhatsApp';/);
  assert.match(fn, /enlaceWa\.href = 'https:\/\/wa\.me\/' \+ digitos \+ '\?text=' \+ encodeURIComponent\(mensaje\)/);
  // No se promete un adjunto automático por wa.me.
  assert.doesNotMatch(fn, /adjuntad[oa] autom|archivo adjunto autom/);
  // Sin seña, la etiqueta vuelve a la normal.
  assert.match(fn, /: 'Abrir WhatsApp'/);
});

test('E1 · i150 agrega liberado_en y motivo_liberacion a turnos y solicitudes_reserva', () => {
  assert.match(sql, /alter table public\.turnos\s+add column if not exists liberado_en timestamptz,\s+add column if not exists motivo_liberacion text;/);
  assert.match(sql, /alter table public\.solicitudes_reserva\s+add column if not exists liberado_en timestamptz,\s+add column if not exists motivo_liberacion text;/);
  assert.match(sql, /begin;/);
  assert.match(sql, /commit;/);
  assert.match(sql, /notify pgrst, 'reload schema';/);
});

test('E1 · gadu_liberar_por_falta_pago es security definer, usa lock y permisos', () => {
  const fn = sinComentarios(entre(sql, 'create or replace function public.gadu_liberar_por_falta_pago(', 'comment on function public.gadu_liberar_por_falta_pago'));
  assert.match(fn, /p_turno_id\s+bigint default null/);
  assert.match(fn, /p_solicitud_id\s+bigint default null/);
  assert.match(fn, /security definer/);
  assert.match(fn, /set search_path = public/);
  assert.match(fn, /v_uid\s+uuid := auth\.uid\(\)/);
  assert.match(fn, /raise exception 'sin_sesion'/);
  assert.match(fn, /raise exception 'objetivo_invalido'/);
  assert.match(fn, /for update/);
  assert.match(fn, /public\.es_owner\(v_salon\)/);
  assert.match(fn, /staff_user_id is not distinct from v_uid/);
  assert.match(sql, /revoke all on function public\.gadu_liberar_por_falta_pago\(bigint, bigint\) from public, anon;/);
  assert.match(sql, /grant execute on function public\.gadu_liberar_por_falta_pago\(bigint, bigint\) to authenticated;/);
});

test('E1/E2 · liberar turno usa status cancelled + motivo, sin insertar bloqueos', () => {
  const fn = sinComentarios(entre(sql, 'create or replace function public.gadu_liberar_por_falta_pago(', 'comment on function public.gadu_liberar_por_falta_pago'));
  assert.match(fn, /if lower\(coalesce\(v_t\.status, ''\)\) not in\s*\('pending', 'pendiente', 'confirmed', 'confirmado'\) then\s*raise exception 'turno_cerrado';/);
  assert.match(fn, /update public\.turnos\s+set status = 'cancelled',\s+liberado_en = now\(\),\s+motivo_liberacion = 'falta_pago'/);
  // El CHECK de turnos.status no se toca (mantiene cancelled).
  assert.doesNotMatch(sql, /turnos_status_check/);
  // La RPC no debe crear un bloqueo que dejaría el slot ocupado en i149.
  assert.doesNotMatch(fn, /insert into public\.profesional_bloqueos/i);
  assert.doesNotMatch(fn, /gadu_marcar_no_disponible/);
  // i149 sigue excluyendo cancelled → el slot vuelve a la disponibilidad.
  assert.match(i149, /and t\.status not in \('cancelled', 'cancelado'\)/);
});

test('E1 · liberar solicitud pendiente con seña pendiente la pasa a rechazada con motivo', () => {
  const fn = sinComentarios(entre(sql, 'create or replace function public.gadu_liberar_por_falta_pago(', 'comment on function public.gadu_liberar_por_falta_pago'));
  assert.match(fn, /if v_s\.estado <> 'pendiente' then\s*raise exception 'solicitud_no_pendiente';/);
  assert.match(fn, /coalesce\(v_s\.requiere_sena, false\)\s*and coalesce\(v_s\.sena_estado, 'no_requiere'\) = 'pendiente'/);
  assert.match(fn, /raise exception 'sena_no_pendiente'/);
  assert.match(fn, /update public\.solicitudes_reserva\s+set estado = 'rechazada',\s+liberado_en = now\(\),\s+motivo_liberacion = 'falta_pago',\s+actualizado_en = now\(\)/);
  // i149 solo bloquea solicitudes con estado pendiente.
  assert.match(i149, /and sr\.estado = 'pendiente'/);
});

test('E3 · UI deriva "Liberado por falta de pago" sin cambiar ESTADOS_VALIDOS', () => {
  assert.match(index, /const ESTADOS_VALIDOS = \['pending', 'confirmed', 'completed', 'cancelled'\];/);
  const helpers = entre(index, 'function esLiberadoPorFaltaDePago(turno) {', '// P2: el arranque depende de la sesión de Supabase.');
  assert.match(helpers, /normalizarEstado\(turno\.status\) === 'cancelled' && motivo === 'falta_pago'/);
  assert.match(helpers, /return esLiberadoPorFaltaDePago\(turno\) \? 'Liberado por falta de pago' : getStatusText\(turno && turno\.status\);/);
  // fromDb trae liberado_en / motivo_liberacion.
  const fromDb = entre(index, 'function fromDb(r) {', 'function toDb(a) {');
  assert.match(fromDb, /liberadoEn: r\.liberado_en \|\| null/);
  assert.match(fromDb, /motivoLiberacion: r\.motivo_liberacion \|\| ''/);
});

test('E3 · filtro, badge y modal usan el estado derivado', () => {
  assert.match(index, /<option value="liberado_falta_pago">Liberado por falta de pago<\/option>/);
  const filtro = entre(index, "if (filter.status && filter.status !== 'all') {", '// I101 · filtro por clasificación de precio');
  assert.match(filtro, /if \(filter\.status === 'liberado_falta_pago'\) \{\s*appointments = appointments\.filter\(app => esLiberadoPorFaltaDePago\(app\)\);/);
  assert.match(index, /badge\.className = 'badge ' \+ \(liberadoPago \? 'liberado-pago' : appointment\.status\);/);
  assert.match(index, /badgeText\.textContent = etiquetaEstadoTurno\(appointment\);/);
  assert.match(index, /\.badge\.liberado-pago \{/);
  assert.match(index, /id="modal-liberar-impago-btn"/);
  assert.match(index, /document\.getElementById\('modal-status'\)\.textContent = etiquetaEstadoTurno\(appointment\);/);
  assert.match(index, /puedeLiberarImpago = appointment\.status === 'pending' \|\| appointment\.status === 'confirmed';/);
});

test('E3 · botón y funciones de liberación piden confirmación explícita y llaman la RPC', () => {
  assert.match(index, /id="modal-liberar-impago-btn"[^>]*>\s*<i class="fas fa-unlock mr-2" aria-hidden="true"><\/i> Liberar por falta de pago/);

  const turno = entre(index, 'function liberarTurnoPorFaltaDePago(turno) {', 'function liberarSolicitudPorFaltaDePago(sol) {');
  assert.match(turno, /pedirConfirmacion\(\s*'Liberar por falta de pago'/);
  assert.match(turno, /El horario volverá a quedar disponible en la reserva pública/);
  assert.match(turno, /supabase\.rpc\('gadu_liberar_por_falta_pago', \{\s*p_turno_id: turno\.id,\s*p_solicitud_id: null/);
  assert.match(turno, /cerrarModal\(appointmentModal\)/);
  assert.match(turno, /await loadAppointments\(\);/);

  const solicitud = entre(index, 'function liberarSolicitudPorFaltaDePago(sol) {', '// I100 · Liberar un turno como oferta de último minuto');
  assert.match(solicitud, /pedirConfirmacion\(\s*'Liberar por falta de pago'/);
  assert.match(solicitud, /supabase\.rpc\('gadu_liberar_por_falta_pago', \{\s*p_turno_id: null,\s*p_solicitud_id: sol\.id/);
  assert.match(solicitud, /await cargarSolicitudes\(\);/);

  // En la tarjeta de solicitud con seña pendiente está el botón que la libera.
  assert.match(index, /crearNodoSolicitud\('button', 'btn-secondary px-4 py-2 rounded-lg font-medium text-sm', 'Liberar por falta de pago'\)/);
  assert.match(index, /liberarImpago\.addEventListener\('click', function \(\) \{ liberarSolicitudPorFaltaDePago\(sol\); \}\);/);
});


test('E3 · solicitud pendiente muestra alias/instrucciones de la seña antes de confirmar', () => {
  assert.match(index, /function textoAliasSenaSolicitud\(\) \{\s*return String\(contexto\.senaInstrucciones \|\| ''\)\.trim\(\);/);
  const render = entre(index, 'function renderSolicitudesModal() {', 'if (sol.requiere_sena && sol.sena_estado === \'pendiente\') {');
  assert.match(render, /const instruccionesSena = textoAliasSenaSolicitud\(\);/);
  assert.match(render, /Alias\/instrucciones de la seña: ' \+ instruccionesSena/);
  assert.match(render, /El salón no cargó alias ni instrucciones para la seña\./);
  assert.match(render, /bloqueInstrucciones\.style\.whiteSpace = 'pre-line'/);
  assert.match(render, /solicitud-sena-instrucciones/);

  const liberar = entre(index, 'function liberarSolicitudPorFaltaDePago(sol) {', '\n            }\n');
  assert.match(liberar, /const instruccionesSena = textoAliasSenaSolicitud\(\);/);
  assert.match(liberar, /Alias\/instrucciones de la seña: ' \+ instruccionesSena/);
  assert.match(liberar, /El horario volverá a quedar disponible en la reserva pública\./);
});
