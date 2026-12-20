'use strict';

/**
 * T2 + T4 · Modo "casilla = inicio de turno" y accesos de horario.
 * Pruebas estáticas + helpers puros extraídos de index.html.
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

// —— Helpers reales de inicio/aviso, ejecutados en un sandbox mínimo ——
const inicioHelpers = index.indexOf('            function minutosDeHora(valor) {');
const finHelpers = index.indexOf('            function prepararGrilla(horarios) {', inicioHelpers);
assert.ok(inicioHelpers > 0 && finHelpers > inicioHelpers, 'no se encontraron los helpers de inicio');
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

test('T2 · la ayuda dice que cada casilla marcada es un posible inicio de turno', () => {
  assert.match(index, /Cada casilla marcada es un posible inicio de turno\./);
  assert.match(index, /El turno ocupa la duración del servicio/);
  assert.doesNotMatch(index, /Cada casilla son 15 minutos: 8 casillas seguidas = 120 minutos\./);
  assert.match(index, /id="profesional-cobertura"[^>]*role="status"[^>]*aria-live="polite"/);
  assert.match(index, /function actualizarAvisoCobertura\(\)/);
  const nota = entre(index, 'function actualizarNotaGrilla() {', 'function actualizarCeldasGrilla() {');
  assert.match(nota, /actualizarAvisoCobertura\(\);/);
});

test('T2 · cada casilla marcada genera un inicio; las contiguas no se pierden', () => {
  const ctx = contexto();
  const islas = correr(ctx, "iniciosMarcadosDia([" +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'09:15'}," +
    "{dia_semana:1,hora_inicio:'14:00',hora_fin:'14:15'}," +
    "{dia_semana:1,hora_inicio:'16:00',hora_fin:'16:15'}], 1)");
  assert.deepEqual(islas, [540, 840, 960]);

  // Cuatro casillas contiguas (fila fusionada de 60 min) = cuatro inicios.
  const contiguas = correr(ctx, "iniciosMarcadosDia([" +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'10:00'}], 1)");
  assert.deepEqual(contiguas, [540, 555, 570, 585]);

  // Ocho casillas contiguas (120 min) = ocho inicios alternativos.
  const ocho = correr(ctx, "iniciosMarcadosDia([" +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'11:00'}], 1)");
  assert.deepEqual(ocho, [540, 555, 570, 585, 600, 615, 630, 645]);

  // Una fila con minutos no alineados se alinea al primer múltiplo de 15.
  const desalineada = correr(ctx, "iniciosMarcadosDia([" +
    "{dia_semana:1,hora_inicio:'09:05',hora_fin:'09:50'}], 1)");
  assert.deepEqual(desalineada, [555, 570]);
});

test('T2 · usa la duración máxima activa y evalúa inicios puros (paridad)', () => {
  const ctx = contexto();
  const max = correr(ctx, 'duracionMaximaActiva()');
  assert.equal(max.minutos, 120);
  assert.deepEqual(max.nombres, ['Kapping', 'Sotf gel']);
  assert.ok(!max.nombres.includes('Apagado'), 'un servicio inactivo no debe fijar la duración máxima');

  const DUR120 = "{minutos:120,nombres:['Kapping','Sotf gel']}";
  // Lejos: 09:00, 11:00, 13:00 y 15:00 con 120 min no se solapan.
  const lejos = correr(ctx, 'evaluarIniciosHorario([' +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'09:15'}," +
    "{dia_semana:1,hora_inicio:'11:00',hora_fin:'11:15'}," +
    "{dia_semana:1,hora_inicio:'13:00',hora_fin:'13:15'}," +
    "{dia_semana:1,hora_inicio:'15:00',hora_fin:'15:15'}], " + DUR120 + ', 15)');
  assert.equal(lejos.duracion.minutos, 120);
  assert.equal(lejos.dias.length, 1);
  assert.equal(lejos.dias[0].inicios.length, 4);
  assert.equal(lejos.haySolapes, false);

  // Cuatro casillas contiguas (fila de 60 min): 4 inicios alternativos que se superponen con 120 min.
  const cerca = correr(ctx, 'evaluarIniciosHorario([' +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'10:00'}], " + DUR120 + ', 15)');
  assert.equal(cerca.dias[0].inicios.length, 4);
  assert.equal(cerca.dias[0].solapa, true);
  assert.equal(cerca.haySolapes, true);

  // Ocho casillas contiguas (120 min) con duración 120: también se superponen.
  const ocho = correr(ctx, 'evaluarIniciosHorario([' +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'11:00'}], " + DUR120 + ', 15)');
  assert.equal(ocho.dias[0].inicios.length, 8);
  assert.equal(ocho.dias[0].solapa, true);

  const vacia = correr(ctx, 'evaluarIniciosHorario([], ' + DUR120 + ', 15)');
  assert.equal(vacia.dias.length, 0);
  assert.equal(vacia.haySolapes, false);

  // Tope medianoche: de 21:30 a 24:00 con 120 min quedan 21:30 y 21:45;
  // 22:00 terminaría justo a medianoche y tampoco se ofrece.
  const medianoche = correr(ctx, 'evaluarIniciosHorario([' +
    "{dia_semana:1,hora_inicio:'21:30',hora_fin:'24:00'}], " + DUR120 + ', 15)');
  assert.deepEqual(medianoche.dias[0].inicios, [1290, 1305]);

  // Inactivos: la fila inactiva no aporta inicios.
  const inactivos = correr(ctx, 'evaluarIniciosHorario([' +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'10:00',activo:false}," +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'10:00',activo:true}], " + DUR120 + ', 15)');
  assert.deepEqual(inactivos.dias[0].inicios, [540, 555, 570, 585]);

  // Puro: con store vacío da el mismo resultado que con servicios cargados.
  const ctxVacio = contexto([]);
  const sinStore = correr(ctxVacio, 'evaluarIniciosHorario([' +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'10:00'}], " + DUR120 + ', 15)');
  assert.deepEqual(sinStore.dias[0].inicios, cerca.dias[0].inicios);
  assert.equal(sinStore.duracion.minutos, 120);
});

test('T2 · textoAvisoInicios es puro: clase aviso/ok y null sin días', () => {
  const ctx = contexto();
  const aviso = correr(ctx, 'textoAvisoInicios(evaluarIniciosHorario([' +
    "{dia_semana:1,hora_inicio:'09:00',hora_fin:'10:00'}], {minutos:120,nombres:['Kapping']}, 15))");
  assert.equal(aviso.clase, 'aviso');
  assert.match(aviso.texto, /Inicios marcados: /);
  assert.match(aviso.texto, /Cada casilla es un posible inicio de turno\./);
  assert.match(aviso.texto, /Hay inicios a menos de 120 min entre sí: se superponen y solo se podrá reservar uno por vez\./);

  const ok = correr(ctx, "textoAvisoInicios({duracion:{minutos:60,nombres:['Corte']},dias:[{dia:1,inicios:[540,600],solapa:false}],haySolapes:false})");
  assert.equal(ok.clase, 'ok');
  assert.match(ok.texto, /El servicio más largo dura 60 min \(Corte\)\./);

  const vacio = correr(ctx, "textoAvisoInicios({duracion:{minutos:0,nombres:[]},dias:[],haySolapes:false})");
  assert.equal(vacio, null);
});

test('T2 · el aviso suave muestra inicios y solapes, sin bloquear la publicación', () => {
  const aviso = entre(index, 'function textoAvisoInicios(evaluacion) {', 'function resumenDuracionMaxima(cob) {');
  assert.match(aviso, /Inicios marcados: /);
  assert.match(aviso, /Cada casilla es un posible inicio de turno\./);
  assert.match(aviso, /Hay inicios a menos de /);
  assert.match(aviso, /se superponen y solo se podrá reservar uno por vez\./);
  assert.match(aviso, /clase: 'aviso'/);
  assert.match(index, /\.cobertura-aviso\.aviso \{/);

  // Las funciones puras quedan documentadas con JSDoc.
  assert.match(index, /@typedef \{Object\} EvaluacionInicios/);
  assert.match(index, /@param \{DuracionMaximaServicio\} duracion/);
  assert.match(index, /@returns \{EvaluacionInicios\}/);
  assert.match(index, /@returns \{\{texto: string, clase: 'ok'\|'aviso'\}\|null\}/);

  // actualizarAvisoCobertura solo orquesta datos puros y pinta el resultado.
  const render = entre(index, 'function actualizarAvisoCobertura() {', 'function actualizarNotaGrilla() {');
  assert.match(render, /evaluarIniciosHorario\(leerHorariosGrilla\(\), duracionMaximaActiva\(\), SEMANA_PASO\)/);
  assert.match(render, /textoAvisoInicios\(evaluacion\)/);
  assert.match(render, /pintura\.texto/);
  assert.match(render, /pintura\.clase/);
  assert.doesNotMatch(render, /Inicios marcados:/);
  assert.doesNotMatch(render, /se superponen/);

  const guardar = entre(index, 'async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');
  assert.doesNotMatch(guardar, /evaluarCoberturaHorario/);
  assert.doesNotMatch(guardar, /cobertura\.cortos/);
  assert.doesNotMatch(guardar, /No se publicó: el servicio más largo dura/);
  // La publicación vacía conserva su confirmación propia.
  assert.match(guardar, /if \(publicarHorario && horarios\.length === 0\)/);
  assert.match(index, /id="profesional-cobertura"[^>]*class="cobertura-aviso hidden"/);
});

test('T2 · el estado Publicado y el guardado ya no castigan bloques cortos', () => {
  const guardar = entre(index, 'async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');
  assert.doesNotMatch(guardar, /coberturaInsuficiente/);
  assert.doesNotMatch(guardar, /horario publicado sin bloque/);
  assert.doesNotMatch(guardar, /bloque continuo suficiente/);
  assert.match(guardar, /await renderMiembros\(\);/);
  assert.match(guardar, /horarioPublicadoSerializado = JSON\.stringify\(horarios\);/);

  const estado = entre(index, 'function estadoHorarioMiembro(miembro, horarios) {', 'async function renderMiembros() {');
  assert.doesNotMatch(estado, /sinCupo|sin-cupo|falta bloque/);
  assert.match(estado, /if \(activas\) return \{ texto: 'Publicado', clase: 'publicado' \};/);
  assert.doesNotMatch(index, /\.horario-estado\.sin-cupo::before/);
  assert.match(index, /profesional_horarios'\)\s*\n\s*\.select\('miembro_id, dia_semana, hora_inicio, hora_fin, activo'\)/);
});

test('T4 · Mi horario está en el menú lateral y abre el modal propio', () => {
  const aside = entre(index, '<aside id="sidebar"', '</aside>');
  assert.match(aside, /<button type="button" class="nav-item" id="nav-mi-horario" aria-controls="profesional-modal">[\s\S]*?Mi horario\s*<\/button>/);
  assert.doesNotMatch(aside, /class="[^"]*nav-ajuste-atajo[^"]*"[^>]*id="nav-mi-horario"/);
  const enganche = entre(index, "const navMiHorarioBtn = document.getElementById('nav-mi-horario');", "const miHorarioAjustesBtn = document.getElementById('mi-horario-ajustes-btn');");
  assert.match(enganche, /navMiHorarioBtn\.addEventListener\('click', function \(\) \{ abrirMiHorarioPropio\(false\); \}\);/);
});

test('T4 · Compartir turnos disponibles vive en el modal y usa el flujo publicado', () => {
  assert.match(index, /id="profesional-compartir-servicio-todos"/);
  assert.match(index, /id="profesional-compartir-servicios-lista"/);
  assert.match(index, /id="profesional-compartir-btn"[^>]*>Compartir turnos disponibles<\/button>/);
  assert.match(index, /id="profesional-compartir-estado"[^>]*role="status"[^>]*aria-live="polite"/);
  assert.match(index, /Se comparte la disponibilidad ya publicada en la base, no los cambios sin guardar\./);

  const abrir = entre(index, 'async function abrirProfesionalModal(miembro) {', 'async function guardarProfesionalConfig() {');
  assert.match(abrir, /pintarListaServiciosCompartir\(COMPARTIR_TURNOS_UI\.modal\);\s*\n\s*abrirModal\(document\.getElementById\('profesional-modal'\)\);/);

  assert.match(index, /function pintarListaServiciosCompartir\(config\)/);
  assert.match(index, /if \(compartirProfesionalBtn\) compartirProfesionalBtn\.addEventListener\('click', function \(\) \{\s*compartirTurnos\(COMPARTIR_TURNOS_UI\.modal\);\s*\}\);/);

  const fn = entre(index, 'async function compartirTurnos(config) {', 'function pintarLinkReserva() {');
  assert.match(fn, /hayCambiosHorarioSinPublicar\(\)/);
  assert.match(fn, /Promise\.all\(servicios/);
  assert.match(fn, /pedirDisponibilidadParaCompartir\(s\.id\)/);
  assert.match(fn, /construirResumenTurnosDisponiblesMulti\(resultados, contexto\.nombreSalon, url\)/);
  assert.match(fn, /config\.textoNoCupo\(\)/);
  assert.doesNotMatch(fn, /bloque continuo suficiente/);
  assert.match(fn, /if \(navigator\.share\)/);
  assert.match(fn, /https:\/\/wa\.me\/\?text=' \+ encodeURIComponent\(texto\)/);
  assert.match(fn, /navigator\.clipboard\.writeText\(texto\)/);
  assert.match(fn, /AbortError/);

  // Los textos del modal viven en su configuracion, no duplicados en el flujo.
  const cfg = entre(index, 'const COMPARTIR_TURNOS_UI = {', 'function serviciosCompartibles() {');
  assert.match(cfg, /No hay turnos publicados disponibles en los próximos/);
  assert.match(cfg, /casillas marcadas como inicios/);
  assert.match(cfg, /se superponen/);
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
