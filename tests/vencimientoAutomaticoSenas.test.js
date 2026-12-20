'use strict';

/**
 * I153 · Vencimiento automático de señas (tramos 4–5):
 *   - gadu_liberar_impago_core + wrapper gadu_liberar_por_falta_de_pago;
 *   - gadu_expirar_senas_vencidas (service_role/postgres) con FOR UPDATE SKIP LOCKED;
 *   - gadu_expirar_senas_vencidas_salon (red de seguridad acotada para UI);
 *   - locks y guards en gadu_marcar_sena y solicitud_aprobar;
 *   - filtro de seña vencida en gadu_reserva_disponibilidad;
 *   - UI: #sena-horas, sena_vence_en en solicitudes, texto "vence dd/mm hh:mm"
 *     y barrido best-effort al cargar solicitudes;
 *   - el barrido no inserta en profesional_bloqueos ni cambia estados.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8').replace(/\r\n/g, '\n');
const i153 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i153_gadu_vencimiento_automatico_senas.sql'), 'utf8').replace(/\r\n/g, '\n');

function entre(texto, desde, hasta) {
  const i = texto.indexOf(desde);
  const f = texto.indexOf(hasta, i + desde.length);
  assert.ok(i >= 0 && f > i, 'no se encontro ' + desde);
  return texto.slice(i, f);
}

test('I153 · gadu_reserva_disponibilidad ignora solicitudes pendientes con seña vencida', () => {
  const fn = entre(i153, 'create or replace function public.gadu_reserva_disponibilidad(', 'create or replace function public.solicitud_aprobar(');
  assert.match(fn, /and not \(\s*coalesce\(sr\.requiere_sena, false\)\s*and coalesce\(sr\.sena_estado, 'no_requiere'\) = 'pendiente'\s*and sr\.sena_vence_en is not null\s*and sr\.sena_vence_en <= now\(\)\s*\)/);
  // Sigue siendo un filtro dentro del NOT EXISTS de solicitudes que ocupan horario.
  assert.match(fn, /from public\.solicitudes_reserva sr[\s\S]*?and sr\.estado = 'pendiente'[\s\S]*?sena_vence_en <= now\(\)/);
  assert.match(i153, /grant execute on function public\.gadu_reserva_disponibilidad\(uuid, uuid, bigint, date\) to anon, authenticated;/);
});

test('I153 · gadu_liberar_impago_core transiciona sin auth ni bloqueos', () => {
  const fn = entre(i153, 'create or replace function public.gadu_liberar_impago_core(', 'comment on function public.gadu_liberar_impago_core');
  assert.match(fn, /p_turno_id bigint default null/);
  assert.match(fn, /p_solicitud_id bigint default null/);
  assert.match(fn, /security definer/);
  assert.match(fn, /raise exception 'objetivo_invalido'/);
  assert.match(fn, /for update;/);
  assert.match(fn, /raise exception 'turno_cerrado'/);
  assert.match(fn, /set status = 'cancelled',\s+liberado_en = now\(\),\s+motivo_liberacion = 'falta_pago'/);
  assert.match(fn, /raise exception 'solicitud_no_pendiente'/);
  assert.match(fn, /raise exception 'sena_no_pendiente'/);
  assert.match(fn, /set estado = 'rechazada',\s+liberado_en = now\(\),\s+motivo_liberacion = 'falta_pago',\s+actualizado_en = now\(\)/);
  assert.match(fn, /jsonb_build_object\('ok', true, 'tipo', 'turno', 'id', p_turno_id\)/);
  assert.match(fn, /jsonb_build_object\('ok', true, 'tipo', 'solicitud', 'id', p_solicitud_id\)/);
  // El core es interno: no usa auth.uid ni queda expuesto a authenticated.
  assert.doesNotMatch(fn, /auth\.uid\(\)/);
  assert.match(i153, /revoke all on function public\.gadu_liberar_impago_core\(bigint, bigint\) from public, anon, authenticated;/);
  assert.match(i153, /grant execute on function public\.gadu_liberar_impago_core\(bigint, bigint\) to service_role;/);
  assert.doesNotMatch(i153, /insert into public\.profesional_bloqueos/i);
});

test('I153 · gadu_liberar_por_falta_de_pago conserva auth/permisos y delega en el core', () => {
  const fn = entre(i153, 'create or replace function public.gadu_liberar_por_falta_de_pago(', 'comment on function public.gadu_liberar_por_falta_de_pago');
  assert.match(fn, /v_uid\s+uuid := auth\.uid\(\)/);
  assert.match(fn, /raise exception 'sin_sesion'/);
  assert.match(fn, /raise exception 'objetivo_invalido'/);
  assert.match(fn, /raise exception 'sin_permisos'/);
  assert.match(fn, /from public\.turnos t[\s\S]*?for update;/);
  assert.match(fn, /from public\.solicitudes_reserva s[\s\S]*?for update;/);
  assert.match(fn, /return public\.gadu_liberar_impago_core\(p_turno_id, null\);/);
  assert.match(fn, /return public\.gadu_liberar_impago_core\(null, p_solicitud_id\);/);
  assert.match(i153, /revoke all on function public\.gadu_liberar_por_falta_de_pago\(bigint, bigint\) from public, anon;/);
  assert.match(i153, /grant execute on function public\.gadu_liberar_por_falta_de_pago\(bigint, bigint\) to authenticated;/);
});

test('I153 · gadu_expirar_senas_vencidas es global, solo service_role y usa snapshot vencido', () => {
  const fn = entre(i153, 'create or replace function public.gadu_expirar_senas_vencidas(', 'comment on function public.gadu_expirar_senas_vencidas');
  assert.match(fn, /p_limite integer default 200/);
  assert.match(fn, /for update skip locked/);
  assert.match(fn, /sr\.estado = 'pendiente'/);
  assert.match(fn, /coalesce\(sr\.requiere_sena, false\)/);
  assert.match(fn, /coalesce\(sr\.sena_estado, 'no_requiere'\) = 'pendiente'/);
  assert.match(fn, /sr\.sena_vence_en is not null/);
  assert.match(fn, /sr\.sena_vence_en <= now\(\)/);
  assert.match(fn, /perform public\.gadu_liberar_impago_core\(null, v_reg\.id\);/);
  assert.match(fn, /'liberadas', v_liberadas/);
  // No barre turnos abiertos arbitrarios: sólo solicitudes pendientes con seña vencida.
  assert.doesNotMatch(fn, /from public\.turnos/);
  assert.doesNotMatch(fn, /profesional_bloqueos/i);
  assert.match(i153, /revoke all on function public\.gadu_expirar_senas_vencidas\(integer\) from public, anon, authenticated;/);
  assert.match(i153, /grant execute on function public\.gadu_expirar_senas_vencidas\(integer\) to service_role;/);
  assert.doesNotMatch(i153, /grant execute on function public\.gadu_expirar_senas_vencidas\([^)]*\) to (anon|authenticated)/);
});

test('I153 · wrapper de salón para la UI: acotado, con membresía y mismos filtros', () => {
  const fn = entre(i153, 'create or replace function public.gadu_expirar_senas_vencidas_salon(', 'comment on function public.gadu_expirar_senas_vencidas_salon');
  assert.match(fn, /p_salon_id uuid/);
  assert.match(fn, /p_limite integer default 50/);
  assert.match(fn, /if not public\.es_miembro\(p_salon_id\) then\s*raise exception 'sin_permisos';/);
  assert.match(fn, /where sr\.salon_id = p_salon_id/);
  assert.match(fn, /sr\.sena_vence_en <= now\(\)/);
  assert.match(fn, /for update skip locked/);
  assert.match(fn, /perform public\.gadu_liberar_impago_core\(null, v_reg\.id\);/);
  assert.match(i153, /revoke all on function public\.gadu_expirar_senas_vencidas_salon\(uuid, integer\) from public, anon;/);
  assert.match(i153, /grant execute on function public\.gadu_expirar_senas_vencidas_salon\(uuid, integer\) to authenticated;/);
});

test('I153 · gadu_marcar_sena bloquea la fila y no revive solicitudes no pendientes', () => {
  const fn = entre(i153, 'create or replace function public.gadu_marcar_sena(', '-- ----------------------------------------------------------------------------\n-- 1 · gadu_liberar_impago_core');
  assert.match(fn, /from public\.solicitudes_reserva\s+where id = p_solicitud_id\s+for update;/);
  assert.match(fn, /if v_solicitud\.estado <> 'pendiente' then\s*raise exception 'solicitud_no_pendiente';\s*end if;/);
  // Valida estados permitidos y permisos como antes.
  assert.match(fn, /if p_estado not in \('pendiente', 'recibida', 'exenta', 'no_requiere'\) then/);
  assert.match(fn, /if not v_es_owner then/);
  assert.match(fn, /set sena_estado = p_estado/);
  assert.match(i153, /grant execute on function public\.gadu_marcar_sena\(bigint, text\) to authenticated;/);
});

test('I153 · solicitud_aprobar conserva lock y guard de estado pendiente', () => {
  const fn = entre(i153, 'create or replace function public.solicitud_aprobar(p_id bigint)', 'create or replace function public.gadu_marcar_sena(');
  assert.match(fn, /from public\.solicitudes_reserva\s+where id = p_id\s+for update;/);
  assert.match(fn, /if s\.estado <> 'pendiente' then\s*raise exception 'solicitud_no_pendiente';\s*end if;/);
  assert.match(fn, /raise exception 'sena_pendiente'/);
  assert.match(i153, /grant execute on function public\.solicitud_aprobar\(bigint\) to authenticated;/);
});

test('I153 · UI: #sena-horas se muestra, se guarda con v3 y actualiza contexto', () => {
  const card = entre(index, '<div class="sena-config-card" id="sena-config-card">', '<div id="panel-servicios">');
  assert.match(card, /<label for="sena-horas">Vigencia de la seña \(horas\)<\/label>/);
  assert.match(card, /id="sena-horas"[^>]*type="number"/);
  assert.match(card, /id="sena-horas"[^>]*min="0"/);
  assert.match(card, /id="sena-horas"[^>]*max="168"/);
  assert.match(card, /0 = sin vencimiento automático/);

  const guardar = entre(index, 'async function guardarSenaConfig() {', 'function mostrarUpsellMultiStaff()');
  assert.match(guardar, /getElementById\('sena-horas'\)/);
  assert.match(guardar, /p_horas: horas/);
  assert.match(guardar, /contexto\.senaHoras = horas;/);
  assert.match(guardar, /supabase\.rpc\('gadu_guardar_sena_config_v3', \{/);

  const pintar = entre(index, 'function pintarSenaConfig() {', 'async function guardarSenaConfig() {');
  assert.match(pintar, /getElementById\('sena-horas'\)/);
  assert.match(pintar, /horas\.value = String\(Number\(contexto\.senaHoras\) \|\| 0\);/);
  assert.match(pintar, /horas\.disabled = !activa\.checked;/);
});

test('I153 · UI: cargarSolicitudes pide sena_vence_en con fallback y barre su salón sin romper', () => {
  const fn = entre(index, 'async function cargarSolicitudes() {', 'function clienteAmigoSolicitud(sol) {');
  assert.match(fn, /supabase\.rpc\('gadu_expirar_senas_vencidas_salon', \{\s*p_salon_id: contexto\.salonId,\s*p_limite: 50\s*\}\)/);
  assert.match(fn, /catch \(errorBarrido\)/);
  assert.match(fn, /console\.warn\('I153 · barrido de señas vencidas no disponible:'/);
  assert.match(fn, /CAMPOS_SOLICITUD \+ ', sena_vence_en' \+ CAMPOS_SERVICIO/);
  assert.match(fn, /CAMPOS_SOLICITUD \+ CAMPOS_SERVICIO/);
  assert.match(fn, /if \(res\.error\) \{[\s\S]*?res = await supabase[\s\S]*?select\(CAMPOS_SOLICITUD \+ CAMPOS_SERVICIO\)/);
});

test('I153 · UI: la tarjeta de solicitud muestra vence dd/mm hh:mm', () => {
  const helper = entre(index, 'function textoVencimientoSena(iso) {', 'function renderSolicitudesModal() {');
  assert.match(helper, /day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23'/);
  assert.match(helper, /timeZone: 'America\/Argentina\/Buenos_Aires'/);
  assert.match(helper, /return dia \+ '\/' \+ mes \+ ' ' \+ hora \+ ':' \+ minuto;/);

  const render = entre(index, 'function renderSolicitudesModal() {', 'async function abrirSolicitudesModal() {');
  assert.match(render, /sol\.sena_estado === 'pendiente'\s*\? textoVencimientoSena\(sol\.sena_vence_en\)/);
  assert.match(render, /\? ' · vence ' \+ venceSena : ''/);
});

test('I153 · cron.schedule queda sólo como comentario para SQL Editor', () => {
  const lines = i153.split('\n');
  const scheduleLine = lines.find(function (l) { return /cron\.schedule/.test(l); });
  const freqLine = lines.find(function (l) { return /'\*\/10 \* \* \* \*'/.test(l); });
  const callLine = lines.find(function (l) { return /select public\.gadu_expirar_senas_vencidas\(\);/.test(l); });
  assert.ok(scheduleLine, 'falta línea de cron.schedule');
  assert.ok(freqLine, 'falta frecuencia */10 * * * *');
  assert.ok(callLine, 'falta llamada al barrido');
  assert.match(scheduleLine.trim(), /^--/, 'cron.schedule no debe ejecutarse en la migración');
  assert.match(freqLine.trim(), /^--/, 'la frecuencia debe ir comentada');
  assert.match(callLine.trim(), /^--/, 'la llamada debe ir comentada');
  assert.match(i153, /gadu-expirar-senas/);
});
