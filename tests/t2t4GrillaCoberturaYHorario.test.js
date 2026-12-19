'use strict';

/**
 * T2 + T4 · Guardrails de cobertura de la grilla y accesos de horario.
 * Pruebas estáticas + helpers puros de cobertura extraídos de index.html.
 * No tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');

function entre(texto, desde, hasta) {
  const i = texto.indexOf(desde);
  assert.ok(i >= 0, `falta ${desde}`);
  const f = texto.indexOf(hasta, i + desde.length);
  assert.ok(f > i, `falta ${hasta}`);
  return texto.slice(i, f);
}

// —— Helpers reales de cobertura, ejecutados en un sandbox mínimo ——
const inicioHelpers = index.indexOf('            function minutosDeHora(valor) {');
const finHelpers = index.indexOf('            function prepararGrilla(horarios) {', inicioHelpers);
assert.ok(inicioHelpers > 0 && finHelpers > inicioHelpers, 'no se encontraron los helpers de cobertura');
const helpers = index.slice(inicioHelpers, finHelpers);

function contexto(servicios) {
  const ctx = {
    store: { servicios: servicios || [
      { nombre: 'Kapping', duracion_minutos: 120, activo: true },
      { nombre: 'Sotf gel', duracion_minutos: 120, activo: true },
      { nombre: 'Corte', duracion_minutos: 60, activo: true },
      { nombre: 'Apagado', duracion_minutos: 180, activo: false }
    ] }
  };
  vm.createContext(ctx);
  vm.runInContext(
    "const SEMANA_DIAS = [1, 2, 3, 4, 5, 6, 0];\n" +
    "const SEMANA_PASO = 15;\n" +
    "const DIAS_SEMANA = ['Domingo', 'Lunes', 'Martes', 'Miércoles', 'Jueves', 'Viernes', 'Sábado'];\n" +
    helpers,
    ctx
  );
  return ctx;
}

function correr(ctx, expr) {
  return JSON.parse(vm.runInContext('JSON.stringify(' + expr + ')', ctx));
}

test('T2 · cada casilla = 15 min; 8 seguidas = 120 min explicado en la grilla', () => {
  assert.match(index, /Cada casilla son 15 minutos: 8 casillas seguidas = 120 minutos\./);
  assert.match(index, /id="profesional-cobertura"[^>]*role="status"[^>]*aria-live="polite"/);
  assert.match(index, /function actualizarAvisoCobertura\(\)/);
  const nota = entre(index, 'function actualizarNotaGrilla() {', 'function actualizarCeldasGrilla() {');
  assert.match(nota, /actualizarAvisoCobertura\(\);/);
});

test('T2 · bloque continuo máximo: islas de 15 min no alcanzan; contiguas sí', () => {
  const ctx = contexto();
  const islas = correr(ctx, "bloquesContinuosDia([" +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'09:15'}," +
    "{dia_semana:1,hora_inicio:'14:00',hora_fin:'14:15'}," +
    "{dia_semana:1,hora_inicio:'16:00',hora_fin:'16:15'}], 1)");
  assert.deepEqual(islas, [[540, 555], [840, 855], [960, 975]]);

  const contiguas = correr(ctx, "bloquesContinuosDia([" +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'10:00'}," +
    "{dia_semana:1,hora_inicio:'10:00',hora_fin:'11:00'}], 1)");
  assert.deepEqual(contiguas, [[540, 660]]);
  assert.equal(correr(ctx, "maxBloqueContinuoDia([" +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'09:15'}], 1)"), 15);
  assert.equal(correr(ctx, "maxBloqueContinuoGeneral([" +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'11:00'}])"), 120);
});

test('T2 · la cobertura usa la duración máxima de los servicios activos', () => {
  const ctx = contexto();
  const max = correr(ctx, 'duracionMaximaActiva()');
  assert.equal(max.minutos, 120);
  assert.deepEqual(max.nombres, ['Kapping', 'Sotf gel']);
  assert.ok(!max.nombres.includes('Apagado'), 'un servicio inactivo no debe fijar la duración máxima');

  const corta = correr(ctx, 'evaluarCoberturaHorario(' +
    "[{dia_semana:1,hora_inicio:'09:00',hora_fin:'09:15'}," +
    "{dia_semana:1,hora_inicio:'14:00',hora_fin:'14:15'}])");
  assert.equal(corta.minutos, 120);
  assert.equal(corta.dias.length, 1);
  assert.equal(corta.cortos.length, 1);
  assert.equal(corta.cortos[0].max, 15);

  const bien = correr(ctx, 'evaluarCoberturaHorario(' +
    "[{dia_semana:1,hora_inicio:'09:00',hora_fin:'10:00'}," +
    "{dia_semana:1,hora_inicio:'10:00',hora_fin:'11:00'}])");
  assert.equal(bien.cortos.length, 0);
  assert.equal(bien.dias[0].max, 120);

  // Semana vacía = intencionalmente cerrada; no es un error de cobertura.
  const vacia = correr(ctx, 'evaluarCoberturaHorario([])');
  assert.equal(vacia.cortos.length, 0);
  assert.equal(vacia.dias.length, 0);
});

test('T2 · aviso explícito por día y bloqueo antes de publicar una grilla corta', () => {
  const aviso = entre(index, 'function actualizarAvisoCobertura() {', 'function actualizarNotaGrilla() {');
  assert.match(aviso, /Atención: el servicio más largo dura/);
  assert.match(aviso, /detalleDiasCortos\(cob\)/);
  assert.match(aviso, /casillas seguidas por cada inicio/);
  assert.match(aviso, /clase|classList\.add\('alerta'\)/);

  const guardar = entre(index, 'async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');
  assert.match(guardar, /const cobertura = evaluarCoberturaHorario\(horarios\);/);
  assert.match(guardar, /if \(publicarHorario && cobertura\.cortos\.length\) \{/);
  assert.match(guardar, /No se publicó: el servicio más largo dura/);
  assert.match(guardar, /casillas seguidas por cada inicio y volvé a intentar/);
  // No se toca la publicación vacía: sigue pidiendo su confirmación propia.
  assert.match(guardar, /if \(publicarHorario && horarios\.length === 0\)/);
});

test('T2 · Guardado y Publicado dejan de ser limpios si el horario no cubre', () => {
  const guardar = entre(index, 'async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');
  assert.match(guardar, /const coberturaInsuficiente = !publicarHorario && cobertura\.cortos\.length > 0;/);
  assert.match(guardar, /horario publicado sin bloque para/);
  assert.match(guardar, /Perfil guardado, pero el horario publicado no tiene un bloque continuo suficiente/);
  assert.match(guardar, /await renderMiembros\(\);/);
  assert.match(guardar, /horarioPublicadoSerializado = JSON\.stringify\(horarios\);/);

  const estado = entre(index, 'function estadoHorarioMiembro(miembro, horarios) {', 'async function renderMiembros() {');
  assert.match(estado, /falta bloque de ' \+ cobertura\.minutos \+ ' min/);
  assert.match(estado, /clase: 'sin-cupo'/);
  assert.match(estado, /sinCupo \|\| \{ texto: 'Publicado', clase: 'publicado' \}/);
  assert.match(index, /profesional_horarios'\)\s*\n\s*\.select\('miembro_id, dia_semana, hora_inicio, hora_fin, activo'\)/);
  assert.match(index, /\.horario-estado\.sin-cupo::before/);
});

test('T4 · Mi horario está en el menú lateral y abre el modal propio', () => {
  const aside = entre(index, '<aside id="sidebar"', '</aside>');
  assert.match(aside, /<button type="button" class="nav-item" id="nav-mi-horario" aria-controls="profesional-modal">[\s\S]*?Mi horario\s*<\/button>/);
  assert.doesNotMatch(aside, /class="[^"]*nav-ajuste-atajo[^"]*"[^>]*id="nav-mi-horario"/);
  const enganche = entre(index, "const navMiHorarioBtn = document.getElementById('nav-mi-horario');", "const miHorarioAjustesBtn = document.getElementById('mi-horario-ajustes-btn');");
  assert.match(enganche, /navMiHorarioBtn\.addEventListener\('click', function \(\) \{ abrirMiHorarioPropio\(false\); \}\);/);
});

test('T4 · Compartir turnos disponibles vive en el modal y usa el flujo publicado', () => {
  assert.match(index, /id="profesional-compartir-servicio"/);
  assert.match(index, /id="profesional-compartir-btn"[^>]*>Compartir turnos disponibles<\/button>/);
  assert.match(index, /id="profesional-compartir-estado"[^>]*role="status"[^>]*aria-live="polite"/);
  assert.match(index, /Se comparte la disponibilidad ya publicada en la base, no los cambios sin guardar\./);

  const abrir = entre(index, 'async function abrirProfesionalModal(miembro) {', 'async function guardarProfesionalConfig() {');
  assert.match(abrir, /pintarCompartirTurnosServiciosModal\(\);\s*\n\s*abrirModal\(document\.getElementById\('profesional-modal'\)\);/);

  assert.match(index, /function pintarCompartirTurnosServiciosModal\(\)/);
  assert.match(index, /const compartirProfesionalBtn = document\.getElementById\('profesional-compartir-btn'\);\s*\n\s*if \(compartirProfesionalBtn\) compartirProfesionalBtn\.addEventListener\('click', compartirTurnosDesdeModal\);/);

  const fn = entre(index, 'async function compartirTurnosDesdeModal() {', "const compartirProfesionalBtn = document.getElementById('profesional-compartir-btn');");
  assert.match(fn, /hayCambiosHorarioSinPublicar\(\)/);
  assert.match(fn, /await pedirDisponibilidadParaCompartir\(servicioId\)/);
  assert.match(fn, /construirResumenTurnosDisponibles\(dias, nombreServicio, url, contexto\.nombreSalon\)/);
  assert.match(fn, /No hay turnos publicados disponibles en los próximos/);
  assert.match(fn, /bloque continuo suficiente para/);
  assert.match(fn, /casillas seguidas/);
  assert.match(fn, /if \(navigator\.share\)/);
  assert.match(fn, /https:\/\/wa\.me\/\?text=' \+ encodeURIComponent\(texto\)/);
  assert.match(fn, /navigator\.clipboard\.writeText\(texto\)/);
  assert.match(fn, /AbortError/);
});

test('T4 · hay snapshot publicado y no se comparte una grilla editada sin publicar', () => {
  const guardar = entre(index, 'async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');
  assert.match(guardar, /horarioPublicadoSerializado = JSON\.stringify\(horarios\);/);
  const helper = entre(index, 'function hayCambiosHorarioSinPublicar() {', 'function hayDiaExactoModificado() {');
  assert.match(helper, /JSON\.stringify\(leerHorariosGrilla\(\)\) !== horarioPublicadoSerializado/);
  const abrir = entre(index, 'async function abrirProfesionalModal(miembro) {', 'async function guardarProfesionalConfig() {');
  // El snapshot se actualiza al cargar la grilla y al publicar, no al cambiar el borrador.
  assert.match(index, /horarioPublicadoSerializado = JSON\.stringify\(leerHorariosGrilla\(\)\);/);
});
