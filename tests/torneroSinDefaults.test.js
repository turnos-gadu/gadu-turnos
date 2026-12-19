/**
 * Tornero · grilla semanal visual sin defaults fantasma.
 *
 * La UI ya no usa filas 09–20 por día: pinta una grilla de 15 minutos,
 * parte de los tramos activos existentes y publica solo lo seleccionado.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const html = readFileSync(join(RAIZ, 'index.html'), 'utf8');

function bloque(desde, hasta) {
  const inicio = html.indexOf(desde);
  assert.ok(inicio > 0, `falta ${desde}`);
  const fin = html.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} despues de ${desde}`);
  return html.slice(inicio, fin);
}

const render = bloque('function pintarHorariosProfesional(horarios) {', 'async function pintarServiciosProfesional(');
const abrir = bloque('async function abrirProfesionalModal(miembro) {', 'async function guardarProfesionalConfig() {');
const guardar = bloque('async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');

test('tornero · grilla semanal sin defaults 09–20', () => {
  assert.match(html, /const SEMANA_PASO = 15;/);
  assert.match(html, /function prepararGrilla\(horarios\)/);
  assert.match(render, /semana-celda/);
  assert.match(render, /Ninguna franja seleccionada: al publicar, esta profesional queda sin horario\./);
  assert.match(html, /function leerHorariosGrilla\(\)/);
  assert.match(html, /Verde: disponible/);
});

test('tornero · copiar día y publicar', () => {
  assert.match(html, /function copiarDiaGrilla\(\)/);
  assert.match(html, /semana-copiar-btn/);
  assert.match(html, /gadu_publicar_horario_semanal/);
  assert.match(html, /function aplicarPresetHorarios\(tipo\)/);
});

test('tornero · si la carga de horarios falla no se puede guardar', () => {
  assert.match(abrir, /horariosProfesionalCargados = false;/);
  assert.match(abrir, /errorHorarios/);
  assert.match(abrir, /pintarHorariosProfesional\(data \|\| \[\]\);/);
  assert.match(abrir, /horariosProfesionalCargados = true;/);

  const guarda = guardar.indexOf('if (!horariosProfesionalCargados)');
  const rpc = guardar.indexOf("supabase.rpc('gadu_guardar_profesional_completo'");
  assert.ok(guarda > 0, 'falta el guard de horariosCargados');
  assert.ok(rpc > guarda, 'el guard debe ejecutarse antes de guardar');
  assert.match(guardar, /No se pudieron cargar los horarios de este profesional/);
});

test('tornero · la grilla no guarda rangos inválidos', () => {
  assert.match(guardar, /const horarios = leerHorariosGrilla\(\);/);
  assert.match(html, /hora_fin: horaDeMinutos\(previo \+ SEMANA_PASO\) \+ ':00'/);
  assert.match(html, /SEMANA_INICIO = 8 \* 60/);
  assert.match(html, /SEMANA_FIN = 24 \* 60/);
});

test('tornero · preset "todo" cubre hasta las 24:00 (mismo día, sin cruzar medianoche)', () => {
  assert.match(html, /data-preset="todo">Todos los días 9–24</);
  const preset = bloque('function aplicarPresetHorarios(tipo) {', 'function copiarDiaGrilla() {');
  assert.match(preset, /marcarDia\(dia, '09:00', '24:00'\)/);
  assert.doesNotMatch(preset, /marcarDia\(dia, '09:00', '20:00'\)/);
});

test('tramo 1 · publicar semana vacía pide confirmación explícita', () => {
  assert.match(guardar, /if \(publicarHorario && horarios\.length === 0\)/);
  assert.match(guardar, /pedirConfirmacion\(/);
  assert.match(guardar, /La agenda quedará cerrada; ¿publicar igual\?/);
  assert.match(guardar, /Publicar semana vacía/);
  assert.match(guardar, /async function ejecutarGuardado\(\)/);
});

test('tramo 1 · preset rápido solo precarga y no autopublica', () => {
  assert.match(html, /id="mi-horario-preset-btn"/);
  assert.match(html, /Usar Lun–Vie 9–18 · Sáb 9–13/);
  assert.match(html, /abrirMiHorarioPropio\(true\)/);
  const helper = bloque('async function abrirMiHorarioPropio(conPreset) {', 'function estadoHorarioMiembro(');
  assert.match(helper, /aplicarPresetHorarios\('semana'\)/);
  assert.doesNotMatch(helper, /gadu_publicar_horario_semanal|gadu_guardar_profesional_completo|guardarProfesionalConfig\(/);
});

test('tramo 2 · owner sin tocar la grilla guarda solo perfil (p_horarios null)', () => {
  assert.match(html, /function hayCambiosHorarioEnGrilla\(\)/);
  assert.match(guardar, /const publicarHorario = esStaff\(\) \|\| hayCambiosHorarioEnGrilla\(\);/);
  assert.match(guardar, /p_horarios: publicarHorario \? horarios : null/);
  assert.match(html, /Guardar perfil/);
  assert.match(html, /Guardar y publicar/);
});
