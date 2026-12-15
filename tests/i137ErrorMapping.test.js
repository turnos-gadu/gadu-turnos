'use strict';

/**
 * I137 · Mapeo de errores PostgreSQL/Supabase del guard de turnos en la UI.
 * Se extraen las funciones reales de index.html y se ejecutan en Node.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const html = readFileSync(join(RAIZ, 'index.html'), 'utf8');

function extraerFuncion(texto, nombre) {
  const inicio = texto.indexOf(`function ${nombre}(`);
  assert.ok(inicio >= 0, `no se encontró ${nombre}`);
  const llave = texto.indexOf('{', inicio);
  let profundidad = 0;
  let enSimple = false;
  let enDoble = false;
  let escapado = false;
  for (let i = llave; i < texto.length; i++) {
    const c = texto[i];
    const siguiente = texto[i + 1];
    if (escapado) { escapado = false; continue; }
    if (c === '\\') { escapado = true; continue; }
    if (!enDoble && c === "'") { enSimple = !enSimple; continue; }
    if (!enSimple && c === '"') { enDoble = !enDoble; continue; }
    if (enSimple || enDoble) continue;
    if (c === '/' && siguiente === '/') {
      while (i < texto.length && texto[i] !== '\n') i++;
      continue;
    }
    if (c === '{') profundidad++;
    if (c === '}') {
      profundidad--;
      if (profundidad === 0) return texto.slice(inicio, i + 1);
    }
  }
  throw new Error(`no se pudo cerrar ${nombre}`);
}

const helper = extraerFuncion(html, 'mensajeErrorTurnoGuard');
const funcionMensaje = extraerFuncion(html, 'mensajeError');
const evaluar = new Function(`${helper}; return mensajeErrorTurnoGuard;`)();
const mensajeError = new Function('console', `${helper}; ${funcionMensaje}; return mensajeError;`)({ warn: function () {} });

test('I137 UI · mapea los cinco códigos del guard con texto claro', () => {
  const casos = [
    ['turno_solapado', /ocupado/],
    ['turno_bloqueado', /bloqueado/],
    ['turno_fuera_horario', /fuera del horario/],
    ['profesional_no_disponible', /disponible/],
    ['duracion_invalida', /incorrecta/]
  ];
  casos.forEach(([codigo, patron]) => {
    const directo = evaluar({ message: codigo });
    assert.match(directo, patron, `mapeo directo de ${codigo}`);
    const postgrest = evaluar({ message: `P0001: ${codigo}`, code: 'P0001' });
    assert.match(postgrest, patron, `mapeo PostgREST de ${codigo}`);
  });
});

test('I137 UI · mantiene el fallback para errores desconocidos', () => {
  assert.equal(evaluar({ message: 'otro_error' }), '');
  const desconocido = mensajeError({ message: 'otro_error' });
  assert.match(desconocido, /No se pudo guardar/);
});

test('I137 UI · turnos, aprobación y bloqueos usan el mapeo', () => {
  assert.match(html, /function mensajeError\(error\)[\s\S]*?mensajeErrorTurnoGuard\(error\)/);
  assert.match(html, /function mensajeErrorSolicitud\(error\)[\s\S]*?mensajeErrorTurnoGuard\(error\)/);
  assert.match(html, /No se pudo agregar el bloqueo:[\s\S]*?errorEl\.textContent = mensajeError\(error\);/);
});
