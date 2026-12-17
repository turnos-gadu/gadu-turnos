'use strict';

/**
 * Lote P0 F-01/F-02/F-03/F-05/F-06.
 * Pruebas estáticas: no ejecutan SQL ni red.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const index = leer('index.html');
const admin = leer('admin.html');
const i139 = leer('supabase/sql/i139_gadu_vault_lockout_persistente.sql');
const i140 = leer('supabase/sql/i140_gadu_precios_staff_y_aprobacion.sql');

function slice(texto, desde, hasta) {
  const inicio = texto.indexOf(desde);
  assert.ok(inicio >= 0, `falta ${desde}`);
  const fin = texto.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta}`);
  return texto.slice(inicio, fin);
}

test('F-01 · i139 devuelve JSON y persiste intentos/lock sin raise posterior', () => {
  assert.match(i139, /begin;/);
  assert.match(i139, /commit;/);
  assert.match(i139, /notify pgrst, 'reload schema';/);
  const fn = slice(i139, 'create or replace function public.vault_desbloquear_pin', 'comment on function public.vault_desbloquear_pin');
  assert.match(fn, /'ok', false/);
  assert.match(fn, /'motivo', 'pin_invalido'/);
  assert.match(fn, /'intentos_restantes'/);
  assert.match(fn, /'motivo', 'vault_bloqueada'/);
  assert.match(fn, /'bloqueada_hasta'/);
  assert.match(fn, /failed_attempts = v_intentos/);
  assert.match(fn, /locked_until = v_bloqueada_hasta/);
  assert.doesNotMatch(fn, /raise exception '(?:pin_invalido|vault_bloqueada)'/);
  assert.match(i139, /revoke all on function public\.vault_desbloquear_pin\(uuid, text\) from public, anon;/);
  assert.match(i139, /grant execute on function public\.vault_desbloquear_pin\(uuid, text\) to authenticated;/);
});

test('F-01 · frontend exige ok:true y contempla bloqueo/intentos', () => {
  const fn = slice(index, 'async function enviarVaultPin(', "document.addEventListener('visibilitychange', function () {");
  assert.match(fn, /res\.data && res\.data\.ok === true/);
  assert.match(fn, /datoVault\.expira_en/);
  assert.match(fn, /datoVault\.motivo === 'vault_bloqueada'/);
  assert.match(fn, /bloqueada_hasta/);
  assert.match(fn, /error\.detalle\.intentos_restantes/);
});

test('F-02 · solicitud_aprobar completa precio_lista y precio_tipo', () => {
  const fn = slice(i140, 'create or replace function public.solicitud_aprobar', 'revoke all on function public.solicitud_aprobar');
  assert.match(fn, /appointment_date, appointment_time, price, precio_lista, precio_tipo/);
  assert.match(fn, /descuento_puntos, sena, notes, status, staff_user_id/);
  assert.match(fn, /coalesce\(s\.servicio_precio, 0\), coalesce\(s\.servicio_precio, 0\), 'lista'/);
  assert.match(i140, /revoke all on function public\.solicitud_aprobar\(bigint\) from public;/);
  assert.match(i140, /grant execute on function public\.solicitud_aprobar\(bigint\) to authenticated;/);
});

test('F-03 · guard endurece precios/descuentos de staff y conserva owner/admin y refund', () => {
  const fn = slice(i140, 'create or replace function public.trg_turno_precio_guard', 'drop trigger if exists trg_turno_precio_guard');
  assert.match(fn, /v_es_staff/);
  assert.match(fn, /v_precio_catalogo/);
  assert.match(fn, /from public\.servicios v/);
  assert.match(fn, /s\.estado = 'pendiente'/);
  assert.match(fn, /coalesce\(s\.servicio_precio, 0\) = coalesce\(new\.precio_lista, 0\)/);
  assert.match(fn, /coalesce\(new\.descuento_puntos, 0\) <> 0/);
  assert.match(fn, /from public\.movimientos_puntos m/);
  assert.match(fn, /v_refund/);
  assert.match(fn, /v_admin := public\.es_super_admin\(\)/);
  assert.match(fn, /v_es_owner := public\.es_owner\(new\.salon_id\)/);
  assert.match(i140, /drop trigger if exists trg_turno_precio_guard on public\.turnos;/);
  assert.match(i140, /create trigger trg_turno_precio_guard/);
  assert.match(i140, /notify pgrst, 'reload schema';/);
});

test('F-05 · support popup abre sin noopener y anula opener tras comprobar ventana', () => {
  const fn = slice(admin, 'async function iniciarSesionSoporte(', 'async function redimirCodigoSoporte(');
  assert.match(fn, /var ventana = window\.open\(url\.href, '_blank'\);/);
  assert.match(fn, /ventana\.opener = null/);
  assert.doesNotMatch(fn, /window\.open\(url\.href, '_blank', 'noopener,noreferrer'\)/);
  assert.match(fn, /if \(!ventana\)/);
});

test('F-06 · reset de cuenta, paletas, sync, epoch y llamadas en login/logout', () => {
  assert.match(index, /let cuentaEpoch = 0;/);
  const reset = slice(index, 'function reiniciarEstadoCuenta() {', 'function entitlementVencido(');
  assert.match(reset, /cuentaEpoch \+= 1/);
  assert.match(reset, /planVigente\.control = \{/);
  assert.match(reset, /planProPaletas = false/);
  assert.match(reset, /planPaletasResuelto = false/);
  assert.match(reset, /paletasConcedidas\.clear\(\)/);
  assert.match(reset, /syncGaduProHecho = false/);
  assert.match(reset, /ultimoSyncForzado = 0/);
  assert.match(reset, /ultimaRevalidacionFoco = 0/);
  assert.match(reset, /vaultResetLocal\(\)/);

  const inicio = slice(index, 'async function iniciarApp(session) {', '// I51');
  assert.match(inicio, /reiniciarEstadoCuenta\(\);/);
  assert.match(inicio, /const epochInicio = cuentaEpoch;/);
  assert.match(inicio, /epochInicio !== cuentaEpoch/);
  assert.match(inicio, /if \(epochInicio !== cuentaEpoch\) return;/);

  const logout = slice(index, "logoutBtn.addEventListener('click'", 'async function evaluarMigracion()');
  assert.match(logout, /reiniciarEstadoCuenta\(\);/);
  assert.match(logout, /cache = \[\]/);

  const planFn = slice(index, 'async function cargarPlanEfectivo(forzar) {', '// I115');
  assert.match(planFn, /epochPlan/);
  assert.match(planFn, /epochPlan !== cuentaEpoch/);

  const entitlementFn = slice(index, 'async function cargarEntitlementControl(forzar) {', 'I119');
  assert.match(entitlementFn, /epochEntitlement/);
  assert.match(entitlementFn, /epochEntitlement !== cuentaEpoch/);

  const paletasFn = slice(index, 'async function cargarPaletasDesbloqueadas() {', 'function paletaActual()');
  assert.match(paletasFn, /epochPaletas/);
  assert.match(paletasFn, /epochPaletas !== cuentaEpoch/);

  const syncFn = slice(index, 'async function sincronizarGaduPro(forzar) {', 'function actualizarBloqueosPro()');
  assert.match(syncFn, /epochSync/);
  assert.match(syncFn, /epochSync !== cuentaEpoch/);

  // El guard viejo no debe quedar fuera de iniciarApp (p. ej. en el handler de respaldo).
  assert.doesNotMatch(index, /No se pudo generar el respaldo[\s\S]{0,200}epochInicio/);
});
