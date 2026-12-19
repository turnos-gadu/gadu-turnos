'use strict';

/**
 * Sintaxis de los <script> inline de index.html.
 *
 * Un error de parseo en cualquiera de estos bloques impide que se ejecute todo
 * el arranque (DOMContentLoaded -> iniciarAuth). Los tests estaticos por regex
 * no lo detectan; aqui se compila con node:vm, sin ejecutar nada.
 *
 * Ademas cubre dos regresiones de sintaxis que ya ocurrieron:
 *   - `const limiteEfectivo` dentro del array literal `filas` (pintarMiPlan);
 *   - llave de cierre sobrante antes de `else if (tipo === 'cerrar')`.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');

function scriptsInline() {
  const resultado = [];
  const re = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi;
  let m;
  let n = 0;
  while ((m = re.exec(index))) {
    n++;
    if (/\bsrc\s*=/.test(m[1] || '')) continue;
    resultado.push({ n, code: m[2] });
  }
  return resultado;
}

test('index.html · todos los <script> inline compilan con node:vm (sin ejecutar)', () => {
  const scripts = scriptsInline();
  assert.ok(scripts.length >= 4, 'se esperaban al menos 4 scripts inline, hay ' + scripts.length);
  for (const s of scripts) {
    try {
      new vm.Script(s.code, { filename: 'index.html#inline-' + s.n });
    } catch (error) {
      assert.fail('El script inline #' + s.n + ' tiene error de sintaxis: ' + error.message);
    }
  }
});

test('index.html · limiteEfectivo se declara fuera del array filas (pintarMiPlan)', () => {
  const inicio = index.indexOf('async function pintarMiPlan()');
  assert.ok(inicio > 0, 'no se encontro pintarMiPlan');
  const fin = index.indexOf("const cuerpo = document.getElementById('mi-plan-filas');", inicio);
  assert.ok(fin > inicio, 'no se encontro el cuerpo de la tabla del plan');
  const bloque = index.slice(inicio, fin);
  const iDecl = bloque.indexOf('const limiteEfectivo = controlProVigente()');
  const iFilas = bloque.indexOf('const filas = [');
  const iUso = bloque.indexOf("['Personas activas', nombrePersonas(limiteEfectivo)");
  assert.ok(iDecl > 0, 'falta la declaracion de limiteEfectivo');
  assert.ok(iFilas > 0, 'falta const filas');
  assert.ok(iDecl < iFilas, 'limiteEfectivo debe declararse antes del array filas');
  assert.ok(iUso > iFilas, 'la fila Personas activas sigue dentro del array');
  // No debe quedar una declaracion const dentro del array literal.
  const iFinFilas = bloque.indexOf('];', iFilas);
  const arrayFilas = bloque.slice(iFilas, iFinFilas);
  assert.doesNotMatch(arrayFilas, /\bconst\s+limiteEfectivo\b/);
});

test('index.html · aplicarPresetHorarios conserva semana, todo, cerrar y limpiar', () => {
  const inicio = index.indexOf('function aplicarPresetHorarios(tipo)');
  assert.ok(inicio > 0, 'no se encontro aplicarPresetHorarios');
  const fin = index.indexOf('function copiarDiaGrilla()', inicio);
  assert.ok(fin > inicio, 'no se encontro copiarDiaGrilla');
  const bloque = index.slice(inicio, fin);
  assert.match(bloque, /if \(tipo === 'semana'\) \{/);
  assert.match(bloque, /\} else if \(tipo === 'todo'\) \{/);
  assert.match(bloque, /\} else if \(tipo === 'cerrar'\) \{/);
  // El branch cerrar termina antes de asignar horariosGrilla; limpiar sigue
  // cayendo en el camino vacio (nuevo = todos los dias sin franjas).
  assert.match(bloque, /SEMANA_DIAS\.forEach\(function \(dia\) \{ nuevo\[dia\] = new Set\(\); \}\);\s*\}\s*horariosGrilla = nuevo;/);
  // No hay una llave de cierre suelta antes del else if cerrar.
  assert.doesNotMatch(bloque, /\}\s*\}\s*else if \(tipo === 'cerrar'\)/);
});
