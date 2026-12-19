'use strict';

/**
 * T1/T2/T4 (GADU Turnos · index.html):
 *   - T1: el SVG del banner de anuncio es un megafono claro (no el icono tipo microfono).
 *   - T2: "Compartir turnos disponibles" junto al link de reservas usa
 *     gadu_reserva_disponibilidad_rango y comparte por navigator.share / wa.me /
 *     portapapeles, con aviso si no hay cupo.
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
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');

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
  assert.match(cargar, /const vigente = aviso \&\& mensaje \&\&/);
  assert.match(cargar, /texto\.textContent = mensaje;/);
  assert.doesNotMatch(cargar, /texto\.textContent = aviso\.mensaje;/);
  // Al cerrar se guarda el cierre en localStorage y se oculta el banner.
  assert.match(cargar, /localStorage\.setItem\(CLAVE_ANUNCIO, JSON\.stringify\(\{ id: id, ts: Date\.now\(\) \}\)\);/);
  assert.match(cargar, /banner\.classList\.add\("hidden"\);/);
});
test('T2 · #link-reserva-card tiene selector de servicio y boton Compartir turnos disponibles', () => {
  const card = entre(index, '<div class="link-reserva-card" id="link-reserva-card">', '<div class="sena-config-card"');
  assert.match(card, /id="link-reserva-copiar"[^>]*>Copiar<\/button>/);
  assert.match(card, /id="link-reserva-abrir"/);
  assert.match(card, /<select id="compartir-turnos-servicio"/);
  assert.match(card, /id="compartir-turnos-btn"[^>]*>Compartir turnos disponibles<\/button>/);
  assert.match(card, /id="compartir-turnos-estado"[^>]*role="status"/);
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

test('T2 · el resumen lista los dias con cupo, horas y link de reservas', () => {
  const fn = entre(index, 'function construirResumenTurnosDisponibles(', 'async function pedirDisponibilidadParaCompartir');
  assert.match(fn, /d\.ok !== false/);
  assert.match(fn, /Array\.isArray\(d\.slots\)/);
  assert.match(fn, /\/\^\\d\{2\}:\\d\{2\}\$\//);
  assert.match(fn, /shortDate\(d\.fecha\)/);
  assert.match(fn, /'• ' \+ shortDate\(d\.fecha\)/);
  assert.match(fn, /Servicio: ' \+ \(nombreServicio \|\| 'Servicio'\)/);
  assert.match(fn, /Reservá acá: ' \+ url/);
  assert.match(fn, /if \(!lineas\.length\) return '';/);
});

test('T2 · compartir usa navigator.share, wa.me y portapapeles, y avisa si no hay cupo', () => {
  const fn = entre(index, 'async function compartirTurnosDisponibles() {', 'function pintarLinkReserva() {');
  assert.match(fn, /await pedirDisponibilidadParaCompartir\(servicioId\)/);
  assert.match(fn, /construirResumenTurnosDisponibles\(dias, nombreServicio, url, contexto\.nombreSalon\)/);
  assert.match(fn, /No hay turnos disponibles en los próximos ' \+/);
  assert.match(fn, /if \(navigator\.share\)/);
  assert.match(fn, /await navigator\.share\(/);
  assert.match(fn, /https:\/\/wa\.me\/\?text=' \+ encodeURIComponent\(texto\)/);
  assert.match(fn, /navigator\.clipboard\.writeText\(texto\)/);
  assert.match(fn, /Resumen compartido\./);
  assert.match(fn, /No se pudo consultar la disponibilidad/);
  // Si el usuario cancela el share no debe seguir al fallback.
  assert.match(fn, /AbortError/);
});

test('T2 · el boton queda enganchado y el selector se repuebla con servicios activos', () => {
  assert.match(index, /if \(compartirTurnosBtn\) compartirTurnosBtn\.addEventListener\('click', compartirTurnosDisponibles\);/);

  const pintar = entre(index, 'function pintarCompartirTurnosServicios() {', 'function construirResumenTurnosDisponibles(');
  assert.match(pintar, /store\.servicios/);
  assert.match(pintar, /s\.activo !== false/);
  assert.match(pintar, /select\.appendChild\(opt\)/);
  assert.match(pintar, /compartir-turnos-btn/);
  assert.match(pintar, /boton\.disabled = !servicios\.length/);

  const link = entre(index, 'function pintarLinkReserva() {', '\n            }\n');
  assert.match(link, /pintarCompartirTurnosServicios\(\);/);
  assert.match(index, /pintarCompartirTurnosServicios\(\);\s*\n\s*\}\s*\n\s*\/\/ ── I69/);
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
