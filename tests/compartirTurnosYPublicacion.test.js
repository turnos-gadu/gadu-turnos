'use strict';

/**
 * T1/T2/T4 (GADU Turnos · index.html):
 *   - T1: el SVG del banner de anuncio es un megafono claro (no el icono tipo microfono).
 *   - T2: "Compartir turnos disponibles" junto al link de reservas usa
 *     gadu_reserva_disponibilidad_rango y comparte por navigator.share / wa.me /
 *     portapapeles, con aviso si no hay cupo. Con múltiples servicios con checkboxes.
 *   - T4: guardar perfil con p_horarios null sin publicar horario muestra aviso
 *     explicito en vez de solo "Guardado ✓".
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8').replace(/\r\n/g, '\n');

function entre(texto, desde, hasta) {
  const i = texto.indexOf(desde);
  const f = texto.indexOf(hasta, i + desde.length);
  assert.ok(i >= 0 && f > i, 'no se encontro ' + desde);
  return texto.slice(i, f);
}

test('T1 · el banner de anuncio usa un megafono claro y conserva el cierre', () => {
  const bloque = entre(index, '<div id="anuncio-banner"', '<!-- Agenda: Calendario / Listado -->');
  assert.match(bloque, /<svg class="ads-icono"[^>]*aria-hidden="true">/);
  // Forma de megafono (lucide megaphone).
  assert.match(bloque, /M3 11l18-5v12L3 14v-3z/);
  assert.match(bloque, /M11\.6 16\.8a3 3 0 1 1-5\.8-1\.6/);
  // Ya no esta el icono ambiguo tipo microfono (capsula + pie + base).
  assert.doesNotMatch(bloque, /M7 11V5a4 4 0 0 1 8 0v6/);
  assert.doesNotMatch(bloque, /x1="12" y1="19" x2="12" y2="22"/);
  assert.match(bloque, /id="anuncio-cerrar"[^>]*>×<\/button>/);
});

test('T3 - banner de anuncio: nunca se muestra si el texto esta vacio y el cierre se guarda', () => {
  const cargar = entre(index, 'async function cargarAnuncio() {', 'function reChequearAnuncio() {');
  // El mensaje se lee recortado; un mensaje vacio o solo espacios no se muestra.
  assert.match(cargar, /const mensaje = String\(aviso && aviso\.mensaje \? aviso\.mensaje : ""\)\.trim\(\);/);
  assert.match(cargar, /const vigente = aviso && mensaje &&/);
  assert.match(cargar, /texto\.textContent = mensaje;/);
  assert.doesNotMatch(cargar, /texto\.textContent = aviso\.mensaje;/);
  // Al cerrar se guarda { id, creado_en } en localStorage (sin reloj del cliente)
  // y se oculta el banner.
  assert.match(cargar, /banner\.dataset\.anuncioCreado = aviso\.creado_en \|\| "";/);
  assert.match(cargar, /const estado = \{ id: id, creado_en: creadoEn \};/);
  assert.match(cargar, /anuncioCerradoMemoria = estado;/);
  assert.match(cargar, /localStorage\.setItem\(CLAVE_ANUNCIO, JSON\.stringify\(estado\)\);/);
  assert.match(cargar, /banner\.classList\.add\("hidden"\);/);
  assert.doesNotMatch(cargar, /ts:\s*Date\.now\(\)/);
});

test('T3 - .ads-banner.hidden gana la cascada y tambien se oculta con modal abierto', () => {
  assert.match(index, /\.ads-banner\.hidden\s*\{\s*display:\s*none\s*!important;\s*\}/);
  const regla = entre(index, 'body:has(.modal-overlay:not(.hidden)) button.fab,', '/* La barra de acciones del formulario');
  assert.match(regla, /body:has\(\.modal-overlay:not\(\.hidden\)\) \.ads-banner/);
});

test('T3 - cierre por id + creado_en, sin reloj del cliente, y fallback en memoria', () => {
  const bloque = entre(index, 'const CLAVE_ANUNCIO = "eli_anuncio_oculto";', 'async function cargarAnuncio() {');
  assert.match(bloque, /var anuncioCerradoMemoria = null;/);
  assert.match(bloque, /function leerAnuncioOculto\(\) \{[\s\S]*?if \(anuncioCerradoMemoria\) return anuncioCerradoMemoria;/);
  assert.match(bloque, /function anuncioFueCerrado\(aviso\) \{/);
  assert.match(bloque, /String\(guardado\.id\) !== String\(aviso\.id\)/);
  assert.match(bloque, /String\(guardado\.creado_en\) === String\(aviso\.creado_en \|\| ""\)/);
  assert.doesNotMatch(bloque, /new Date\(/);
  assert.doesNotMatch(bloque, /Date\.now\(\)/);
});

test('T3 - logica de cierre: mismo id+creado_en cerrado; distinto creado_en o id abre; memoria sin storage', () => {
  const bloque = entre(index, 'const CLAVE_ANUNCIO = "eli_anuncio_oculto";', 'async function cargarAnuncio() {');
  const fabrica = new Function('localStorage', bloque + '; return { anuncioFueCerrado: anuncioFueCerrado, leerAnuncioOculto: leerAnuncioOculto, cerrarMemoria: function (estado) { anuncioCerradoMemoria = estado; } };');
  const storageCaido = { getItem: function () { throw new Error('privado'); }, setItem: function () { throw new Error('privado'); }, removeItem: function () { throw new Error('privado'); } };
  const api = fabrica(storageCaido);
  const aviso = { id: 'a', creado_en: '2026-01-01T00:00:00Z' };
  assert.equal(api.anuncioFueCerrado(aviso), false);
  api.cerrarMemoria({ id: 'a', creado_en: '2026-01-01T00:00:00Z' });
  assert.equal(api.anuncioFueCerrado(aviso), true, 'mismo id y creado_en → cerrado');
  assert.equal(api.anuncioFueCerrado({ id: 'a', creado_en: '2026-01-02T00:00:00Z' }), false, 'distinto creado_en → mostrar');
  assert.equal(api.anuncioFueCerrado({ id: 'b', creado_en: '2026-01-01T00:00:00Z' }), false, 'otro id → mostrar');
});

test('T2 · #link-reserva-card tiene checkboxes para servicios y boton Compartir turnos disponibles', () => {
  const card = entre(index, '<div class="link-reserva-card" id="link-reserva-card">', '<div class="sena-config-card"');
  assert.match(card, /id="link-reserva-copiar"[^>]*>Copiar<\/button>/);
  assert.match(card, /id="link-reserva-abrir"/);
  assert.match(card, /id="compartir-turnos-btn"[^>]*>Compartir turnos disponibles<\/button>/);
  assert.match(card, /id="compartir-turnos-estado"[^>]*role="status"/);
  // Ahora usa checkboxes en lugar de select
  assert.match(card, /id="compartir-turnos-servicio-todos"/);
  assert.match(card, /id="compartir-turnos-servicios-lista"/);
  assert.match(card, /<input type="checkbox"/);
  assert.match(card, /Todos los servicios/);
});

test('T2 · pedirDisponibilidadParaCompartir llama la RPC de rango con los parametros correctos', () => {
  const fn = entre(index, 'async function pedirDisponibilidadParaCompartir(servicioId) {', '\n            }\n');
  assert.match(fn, /supabase\.rpc\('gadu_reserva_disponibilidad_rango'/);
  assert.match(fn, /p_salon_id: contexto\.salonId/);
  assert.match(fn, /p_profesional_id: null/);
  assert.match(fn, /p_servicio_id: Number\(servicioId\)/);
  assert.match(fn, /p_desde: todayISO\(\)/);
  assert.match(fn, /p_dias: COMPARTIR_TURNOS_DIAS/);
  assert.match(fn, /if \(error\) throw error;/);
  assert.match(fn, /Array\.isArray\(data\.dias\)/);
});

test('T2 · construirResumenTurnosDisponiblesMulti arma resumen por servicio', () => {
  // Busca la función construirResumenTurnosDisponiblesMulti
  const inicio = index.indexOf('function construirResumenTurnosDisponiblesMulti(');
  const fin = index.indexOf('async function pedirDisponibilidadParaCompartir(', inicio);
  assert.ok(inicio > 0 && fin > inicio, 'no se encontro construirResumenTurnosDisponiblesMulti');
  const fn = index.slice(inicio, fin);
  assert.match(fn, /resultados/);
  assert.match(fn, /nombreSalon/);
  assert.match(fn, /url/);
  assert.match(fn, /d\.ok !== false/);
  assert.match(fn, /Array\.isArray\(d\.slots\)/);
  assert.match(fn, /\/\^\\d\{2\}:\\d\{2\}\$\//);
  // Agrupa por servicio
  assert.match(fn, /r\.servicio && r\.servicio\.nombre/);
  assert.match(fn, /'• ' \+ shortDate\(d\.fecha\)/);
  assert.match(fn, /Reservá acá: ' \+ url/);
  assert.match(fn, /extraDias/);
  assert.match(fn, /Sin cupo: /);
});

test('T2 - compartir usa navigator.share, wa.me y portapapeles, y avisa si no hay cupo (multi-servicio)', () => {
  const fn = entre(index, 'async function compartirTurnos(config) {', 'function pintarLinkReserva() {');
  // Un solo flujo configurable: consulta los servicios activos elegidos.
  assert.match(fn, /serviciosCompartibles\(\)/);
  assert.match(fn, /config\.requierePublicado/);
  assert.match(fn, /Promise\.all\(servicios/);
  assert.match(fn, /pedirDisponibilidadParaCompartir\(s\.id\)/);
  assert.match(fn, /construirResumenTurnosDisponiblesMulti\(/);
  assert.match(fn, /servicio: s, dias: dias/);
  // Los nombres salen de store.servicios por id, no de un <span> del DOM.
  assert.match(fn, /s\.nombre \|\| \('Servicio ' \+ s\.id\)/);
  assert.doesNotMatch(fn, /querySelector\('span'\)/);
  assert.match(fn, /config\.textoNoCupo\(\)/);
  assert.match(fn, /if \(navigator\.share\)/);
  assert.match(fn, /await navigator\.share\(/);
  assert.match(fn, /https:\/\/wa\.me\/\?text=' \+ encodeURIComponent\(texto\)/);
  assert.match(fn, /navigator\.clipboard\.writeText\(texto\)/);
  assert.match(fn, /Resumen compartido\./);
  assert.match(fn, /config\.textoError/);
  // Si el usuario cancela el share no debe seguir al fallback.
  assert.match(fn, /AbortError/);
});

test('T2 - el boton y el pintor usan la configuracion compartida; checkboxes de servicios activos', () => {
  assert.match(index, /if \(compartirTurnosBtn\) compartirTurnosBtn\.addEventListener\('click', function \(\) \{\s*compartirTurnos\(COMPARTIR_TURNOS_UI\.ajustes\);\s*\}\);/);

  const i = index.indexOf('function pintarListaServiciosCompartir(config) {');
  const j = index.indexOf('function construirResumenTurnosDisponiblesMulti(', i);
  assert.ok(i > 0 && j > i, 'no se encontro pintarListaServiciosCompartir');
  const pintar = index.slice(i, j);
  assert.match(pintar, /serviciosCompartibles\(\)/);
  const helper = entre(index, 'function serviciosCompartibles() {', 'function pintarListaServiciosCompartir(config) {');
  assert.match(helper, /store\.servicios/);
  assert.match(helper, /s\.activo !== false/);
  assert.match(pintar, /input\[type="checkbox"\]/);
  assert.match(pintar, /cb\.checked = habia \? previos\.indexOf\(id\) >= 0 : true;/);
  assert.match(pintar, /servicio-item/);
  assert.match(pintar, /config\.listaId/);
  assert.match(pintar, /config\.todosId/);
  assert.match(pintar, /config\.botonId/);
  assert.match(pintar, /config\.estadoId/);
  assert.match(pintar, /config\.idPrefijo \+ id/);
  assert.match(pintar, /boton\.disabled = !servicios\.length/);
  // "Todos los servicios" sincroniza con los checkboxes individuales.
  assert.match(pintar, /todos\.onchange = function \(\)/);
  assert.match(pintar, /cbs\.forEach\(function \(c\) \{ c\.checked = todos\.checked; \}\);/);
  assert.match(pintar, /Array\.prototype\.every\.call\(cbs/);

  // Ambas configuraciones conservan los IDs y los atributos del markup.
  const cfg = entre(index, 'const COMPARTIR_TURNOS_UI = {', 'function serviciosCompartibles() {');
  assert.match(cfg, /ajustes: \{[\s\S]*listaId: 'compartir-turnos-servicios-lista'[\s\S]*todosId: 'compartir-turnos-servicio-todos'[\s\S]*botonId: 'compartir-turnos-btn'[\s\S]*estadoId: 'compartir-turnos-estado'[\s\S]*requierePublicado: false/);
  assert.match(cfg, /modal: \{[\s\S]*listaId: 'profesional-compartir-servicios-lista'[\s\S]*todosId: 'profesional-compartir-servicio-todos'[\s\S]*botonId: 'profesional-compartir-btn'[\s\S]*estadoId: 'profesional-compartir-estado'[\s\S]*requierePublicado: true/);

  const link = entre(index, 'function pintarLinkReserva() {', '\n            }\n');
  assert.match(link, /pintarListaServiciosCompartir\(COMPARTIR_TURNOS_UI\.ajustes\);/);
});

test('T4 - Compartir turnos disponible vive en el modal con checkboxes (multi-servicio)', () => {
  // Verifica que el modal tiene los mismos IDs/atributos que espera la config.
  const modal = entre(index, '<div id="profesional-compartir" style="margin-top:14px">', '<!-- I38');
  assert.match(modal, /id="profesional-compartir-servicio-todos"/);
  assert.match(modal, /id="profesional-compartir-servicios-lista"/);
  assert.match(modal, /id="profesional-compartir-btn"/);
  assert.match(modal, /id="profesional-compartir-estado"/);
  assert.match(modal, /Todos los servicios/);

  // El modal reusa el mismo pintor y el mismo flujo con su propia configuracion.
  const abrir = entre(index, 'async function abrirProfesionalModal(miembro) {', 'async function guardarProfesionalConfig() {');
  assert.match(abrir, /pintarListaServiciosCompartir\(COMPARTIR_TURNOS_UI\.modal\);/);
  assert.match(index, /if \(compartirProfesionalBtn\) compartirProfesionalBtn\.addEventListener\('click', function \(\) \{\s*compartirTurnos\(COMPARTIR_TURNOS_UI\.modal\);\s*\}\);/);

  // La config del modal conserva el snapshot publicado y el recordatorio de inicios.
  const cfg = entre(index, 'const COMPARTIR_TURNOS_UI = {', 'function serviciosCompartibles() {');
  assert.match(cfg, /modal: \{[\s\S]*requierePublicado: true/);
  assert.match(cfg, /casillas marcadas como inicios/);
  assert.match(cfg, /se superponen/);

  const fn = entre(index, 'async function compartirTurnos(config) {', 'function pintarLinkReserva() {');
  assert.match(fn, /if \(!horariosProfesionalCargados\)/);
  assert.match(fn, /hayCambiosHorarioSinPublicar\(\)/);
});

test('T4 · guardar con p_horarios null y sin publicar avisa explicitamente', () => {
  const fn = entre(index, 'async function guardarProfesionalConfig() {', 'async function pintarBloqueosProfesional(');
  assert.match(fn, /const quedaSinPublicar = !publicarHorario &&\s*!\(profesionalEditando && profesionalEditando\.horario_publicado_en\);/);
  assert.match(fn, /'Guardado ✓ · horario sin publicar'/);
  assert.match(fn, /Perfil guardado, pero el horario todavía no está publicado/);
  assert.match(fn, /"Guardar y publicar"/);
  assert.match(fn, /if \(quedaSinPublicar\) \{/);
  assert.match(fn, /mostrarBanner\('Profesional actualizado\.', 'ok'\);/);
  // Se conserva el envío null cuando no se tocó la grilla.
  assert.match(fn, /p_horarios: publicarHorario \? horarios : null/);
});
