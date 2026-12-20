/**
 * Calendario semanal visual · i133/i134/i135 + UI + reserva pública.
 * Pruebas estáticas: no tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const index = leer('index.html');
const reservar = leer('reservar.html');
const i133 = leer('supabase/sql/i133_gadu_calendario_semanal.sql');
const i134 = leer('supabase/sql/i134_gadu_acciones_agenda.sql');
const i135 = leer('supabase/sql/i135_gadu_telefono_normalizacion.sql');
const i136 = leer('supabase/sql/i136_gadu_aprobacion_telefono.sql');

test('i133 · staff solo su miembro, owner todo y publicación explícita', () => {
  assert.match(i133, /create or replace function public\.gadu_guardar_horarios/);
  assert.match(i133, /and m\.user_id = v_uid/);
  assert.match(i133, /public\.gadu_publicar_horario_semanal/);
  assert.match(i133, /set horarios_legacy = false/);
  assert.match(i133, /grant execute on function public\.gadu_publicar_horario_semanal\(uuid, jsonb\) to authenticated/);
  assert.match(i133, /gadu_guardar_bloqueo/);
  assert.match(i133, /gadu_anular_bloqueo/);
  assert.match(i133, /'publicado', \(/);
  assert.match(i133, /m\.horarios_legacy/);
});

test('i134 · No disponible atómico y undo acotado', () => {
  assert.match(i134, /create or replace function public\.gadu_marcar_no_disponible/);
  assert.match(i134, /pg_advisory_xact_lock/);
  assert.match(i134, /insert into public\.profesional_bloqueos/);
  assert.match(i134, /set estado = 'rechazada'/);
  assert.match(i134, /set status = 'cancelled'/);
  assert.match(i134, /create or replace function public\.gadu_deshacer_aprobacion/);
  assert.match(i134, /created_at < now\(\) - interval '2 minutes'/);
  assert.match(i134, /set estado = 'pendiente'/);
  assert.match(i134, /turno_editado/);
  // No debe asignar el auth.uid del aprobador como dueño de clientes/turnos.
  assert.doesNotMatch(i134, /update public\.(clientes|turnos)[\s\S]{0,80}?user_id/);
  assert.doesNotMatch(i134, /v_cliente_user\s*:=\s*v_uid/);
});

test('i135 · normalización de nuevos flujos sin merge destructivo', () => {
  assert.match(i135, /gadu_reserva_solicitud_v2/);
  assert.match(i135, /public\.gadu_normalizar_telefono\(p_cliente_telefono\)/);
  assert.match(i135, /gadu_normalizar_telefono_trigger/);
  assert.match(i135, /create trigger clientes_normaliza_telefono/);
  assert.match(i135, /create trigger solicitudes_normaliza_telefono/);
  assert.doesNotMatch(i135, /delete from public\.clientes/);
  assert.doesNotMatch(i135, /update public\.clientes set user_id/);
});

test('i136 · aprobación normaliza el teléfono y preserva ownership', () => {
  assert.match(i136, /public\.gadu_normalizar_telefono\(c\.telefono\)/);
  assert.match(i136, /public\.gadu_normalizar_telefono\(s\.cliente_telefono\)/);
  assert.match(i136, /values\s*\(s\.salon_id, null, s\.cliente_nombre/);
  assert.match(i136, /update public\.clientes set user_id = null where id = v_cliente;/);
  assert.doesNotMatch(i136, /value\s*\(s\.salon_id, v_uid/);
});

test('index · grilla semanal visual, publicación y staff propio', () => {
  assert.match(index, /const SEMANA_PASO = 15;/);
  assert.match(index, /function prepararGrilla\(horarios\)/);
  assert.match(index, /function leerHorariosGrilla\(\)/);
  assert.match(index, /semana-celda/);
  assert.match(index, /semana-copiar-btn/);
  assert.match(index, /Verde: disponible/);
  assert.match(index, /Amarillo: reservado/);
  assert.match(index, /Rojo: no disponible/);
  assert.match(index, /gadu_publicar_horario_semanal/);
  assert.match(index, /Mi horario/);
  assert.match(index, /if \(esStaff\(\) && miembro\.user_id !== contexto\.userId\)/);
  assert.match(index, /if \(esOwner\(\) \|\| esYo\)/);
});

test('index · aprobar en 1 clic con deshacer y no disponible', () => {
  assert.match(index, /function aprobarSolicitudApp/);
  assert.match(index, /gadu_deshacer_aprobacion/);
  assert.match(index, /gadu_marcar_no_disponible/);
  assert.match(index, /No disponible/);
  assert.match(index, /modal-no-disponible-btn/);
  const inicio = index.indexOf('function aprobarSolicitudApp');
  const fin = index.indexOf('function rechazarSolicitudApp', inicio);
  const aprobar = index.slice(inicio, fin);
  assert.doesNotMatch(aprobar, /pedirConfirmacion/);
});

test('index · agenda con bloqueos rojos y colores semánticos', () => {
  assert.match(index, /fc-bloqueo/);
  assert.match(index, /fc-slot-reservado/);
  assert.match(index, /fc-slot-no-disponible/);
  assert.match(index, /profesional_bloqueos/);
});

test('reservar · oculta profesionales sin horario publicado', () => {
  // I147: el filtro ahora exige publicado === true
  assert.match(reservar, /p\.publicado === true/);
  assert.match(reservar, /PROFESIONALES = lista/);
});

test('tramo 1 · owner tiene acceso directo y la lista muestra estado del horario', () => {
  assert.match(index, /id="mi-horario-ajustes-btn"/);
  assert.match(index, /if \(esStaff\(\) \|\| esOwner\(\)\)/);
  assert.match(index, /function estadoHorarioMiembro\(miembro, horarios\)/);
  assert.match(index, /texto: 'Sin horario publicado'/);
  assert.match(index, /texto: 'Publicado'/);
  assert.match(index, /texto: 'Cerrado'/);
  assert.match(index, /horario-estado/);
  assert.match(index, /horariosSalon === null/);
  assert.match(index, /\.from\('profesional_horarios'\)/);
});

test('index · grilla semanal en móvil (≤640px) sin min-width fijo y con las 7 columnas visibles', () => {
  // El bloque @media de la grilla viene después de las reglas base.
  const inicio = index.indexOf('@media (max-width: 640px) {');
  assert.ok(inicio >= 0, 'falta el @media (max-width: 640px) de la grilla semanal');
  let i = index.indexOf('{', inicio);
  let nivel = 0;
  let fin = -1;
  for (let k = i; k < index.length; k++) {
    if (index[k] === '{') nivel++;
    else if (index[k] === '}') { nivel--; if (nivel === 0) { fin = k + 1; break; } }
  }
  assert.ok(fin > inicio, 'bloque @media sin cierre');
  const movil = index.slice(inicio, fin);

  // En móvil la tabla no exige el ancho mínimo de escritorio y entra en el modal.
  assert.match(movil, /\.semana-grid-wrap\s*\{[^}]*min-width:\s*0;[^}]*\}/);
  assert.match(movil, /\.semana-grid\s*\{[^}]*width:\s*100%;[^}]*min-width:\s*0;[^}]*table-layout:\s*fixed;/s);
  assert.match(movil, /\.semana-grid\s*\{[^}]*border-spacing:\s*2px;/);
  assert.match(movil, /\.semana-grid th\s*\{[^}]*font-size:\s*10px;/);
  assert.match(movil, /\.semana-grid th\.semana-hora\s*\{[^}]*width:\s*34px;/);
  assert.match(movil, /\.semana-grid \.semana-celda\s*\{[^}]*min-height:\s*28px;/);
  assert.match(movil, /\.semana-grid \.semana-celda\.seleccionada::after\s*\{[^}]*line-height:\s*26px;/);

  // La vista de escritorio se conserva: la regla base mantiene el min-width: 640px.
  const baseInicio = index.indexOf('.semana-grid-wrap');
  const base = index.slice(baseInicio, baseInicio + 600);
  assert.match(base, /\.semana-grid\s*\{[^}]*min-width:\s*640px;/);
});
