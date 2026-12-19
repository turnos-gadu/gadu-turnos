'use strict';

/**
 * Accesos directos del menu lateral a Ajustes:
 * Servicios, Miembros del salon e Historial por profesional.
 *
 * Verifica markup, destinos, handler (navega a Ajustes + scroll) y guarda para
 * staff. Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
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

test('index · el sidebar ofrece 3 accesos directos a paneles de Ajustes', () => {
  const aside = entre(index, '<aside id="sidebar"', '</aside>');
  assert.match(aside, /class="sidebar-subnav" id="submenu-ajustes"/);
  assert.equal((aside.match(/class="nav-item nav-subitem nav-ajuste-atajo"/g) || []).length, 3);

  assert.match(aside, /data-ajustes-destino="servicios" aria-controls="panel-servicios"/);
  assert.match(aside, /data-ajustes-destino="miembros" aria-controls="panel-miembros"/);
  assert.match(aside, /data-ajustes-destino="historial" aria-controls="historial-profesional-card"/);
  assert.match(aside, /> Servicios/);
  assert.match(aside, /> Miembros del sal[oó]n/);
  assert.match(aside, /> Historial por profesional/);

  // Los atajos usan nav-item para que el drawer movil se cierre al tocarlos
  // (el listener existente cierra por .nav-item), pero no son data-section.
  assert.doesNotMatch(aside, /nav-ajuste-atajo"[^>]*data-section=/);
});

test('index · los destinos de los accesos existen en la seccion Ajustes', () => {
  const ajustes = entre(index, '<section class="section hidden" data-section="ajustes">', '</section>');
  assert.match(ajustes, /<div id="panel-servicios">/);
  assert.match(ajustes, /<div id="panel-miembros" class="hidden">/);
  assert.match(ajustes, /<div class="historial-profesional" id="historial-profesional-card">/);
  assert.ok(ajustes.indexOf('id="panel-miembros"') < ajustes.indexOf('id="historial-profesional-card"'),
    'el historial debe estar dentro de panel-miembros');
});

test('index · irAAjustes navega a Ajustes, scrollea al panel y marca el atajo activo', () => {
  const mapa = entre(index, 'var AJUSTES_DESTINOS = {', '};');
  assert.match(mapa, /servicios: 'panel-servicios'/);
  assert.match(mapa, /miembros: 'panel-miembros'/);
  assert.match(mapa, /historial: 'historial-profesional-card'/);

  const fn = entre(index, 'function irAAjustes(destino) {', "document.querySelectorAll('.seg [data-view]')");
  assert.match(fn, /if \(!idObjetivo \|\| esStaff\(\)\) return;/);
  assert.match(fn, /mostrarSeccion\('ajustes'\);/);
  assert.match(fn, /document\.getElementById\(idObjetivo\)/);
  assert.match(fn, /objetivo\.scrollIntoView\(\{ behavior: 'smooth', block: 'start' \}\)/);
  assert.match(fn, /boton\.classList\.toggle\('active', esActivo\)/);
  assert.match(fn, /boton\.setAttribute\('aria-current', 'location'\)/);

  const enganche = entre(index, "document.querySelectorAll('.nav-ajuste-atajo').forEach(function(boton) {", "document.querySelectorAll('.seg [data-view]')");
  assert.match(enganche, /boton\.addEventListener\('click'/);
  assert.match(enganche, /irAAjustes\(boton\.getAttribute\('data-ajustes-destino'\)\)/);
});

test('index · staff no ve los accesos directos ni los paneles; la duena si', () => {
  const rol = entre(index, 'function aplicarRol() {', 'async function cargarTodo() {');
  assert.match(rol, /document\.querySelectorAll\('\.nav-ajuste-atajo'\)\.forEach\(function \(boton\) \{\s*boton\.classList\.toggle\('hidden', staff\);/);
  assert.match(rol, /panelServicios\.classList\.toggle\('hidden', staff\)/);
  assert.match(rol, /panelMiembros\.classList\.toggle\('hidden', staff\)/);

  // mostrarSeccion limpia el atajo activo al salir de Ajustes por el menu normal.
  const nav = entre(index, 'function mostrarSeccion(nombre) {', '// ── accesos directos del menú lateral a paneles de Ajustes ──');
  assert.match(nav, /document\.querySelectorAll\('\.nav-ajuste-atajo'\)\.forEach\(function\(atajo\) \{\s*atajo\.classList\.remove\('active'\);/);
});
