'use strict';

/**
 * P1-C · F-15 · portal.html
 * La fecha/hora de mis_turnos es hora de pared de Argentina (UTC-3 fijo).
 * El formateo no debe depender de la zona local del navegador.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const { spawnSync } = require('node:child_process');

const RAIZ = join(__dirname, '..');
const portal = readFileSync(join(RAIZ, 'portal.html'), 'utf8');

function extraerFuncion() {
  const inicio = portal.indexOf('      function fechaLegible(fecha, hora) {');
  assert.ok(inicio >= 0, 'falta fechaLegible en portal.html');
  const fin = portal.indexOf('      function estadoClase(estado) {', inicio);
  assert.ok(fin > inicio, 'falta el cierre de fechaLegible');
  return portal.slice(inicio, fin);
}

test('F-15/T-01 · portal interpreta fecha+hora con la zona IANA y sin offset fijo', () => {
  const fn = extraerFuncion();
  // T-01: se elimina el offset fijo -03:00; el instante se resuelve vía IANA.
  assert.doesNotMatch(fn, /-03:00/);
  assert.match(fn, /timeZone: "America\/Argentina\/Buenos_Aires"/);
  assert.match(fn, /Intl\.DateTimeFormat\(/);
  assert.doesNotMatch(fn, /new Date\(String\(fecha\) \+ "T" \+ String\(hora \|\| "00:00"\)\);/);
});

test('F-15 · misma fecha/hora en UTC, Los Ángeles, Madrid y Tokio sin corrimiento', () => {
  const fn = extraerFuncion();
  const casos = [
    { fecha: '2026-12-17', hora: '23:30', dia: '17', mes: 'dic', abbr: 'jue', horaEsperada: '23:30' },
    { fecha: '2026-12-17', hora: '23:30:00', dia: '17', mes: 'dic', abbr: 'jue', horaEsperada: '23:30' },
    { fecha: '2026-12-17', hora: '00:15', dia: '17', mes: 'dic', abbr: 'jue', horaEsperada: '00:15' },
    { fecha: '2027-01-01', hora: '09:05', dia: '01', mes: 'ene', abbr: 'vie', horaEsperada: '09:05' }
  ];
  const zonas = ['UTC', 'America/Los_Angeles', 'Europe/Madrid', 'Asia/Tokyo'];

  for (const tz of zonas) {
    const script = [
      fn,
      `var casos = ${JSON.stringify(casos)};`,
      'console.log(JSON.stringify({ tz: Intl.DateTimeFormat().resolvedOptions().timeZone, out: casos.map(function (c) { return fechaLegible(c.fecha, c.hora); }) }));'
    ].join('\n');
    const r = spawnSync(process.execPath, ['-e', script], {
      env: { ...process.env, TZ: tz },
      encoding: 'utf8'
    });
    assert.equal(r.status, 0, `TZ=${tz} falló: ${r.stderr || r.stdout}`);
    const data = JSON.parse(r.stdout.trim());
    assert.equal(data.tz, tz, `el subproceso no tomó TZ=${tz}`);

    casos.forEach((c, i) => {
      const texto = data.out[i];
      const lower = texto.toLowerCase();
      assert.ok(texto.includes(c.dia), `${tz}: día incorrecto para ${c.fecha} ${c.hora}: ${texto}`);
      assert.ok(lower.includes(c.mes), `${tz}: mes incorrecto para ${c.fecha} ${c.hora}: ${texto}`);
      assert.ok(lower.includes(c.abbr), `${tz}: día de semana incorrecto para ${c.fecha}: ${texto}`);
      assert.ok(texto.includes(c.horaEsperada), `${tz}: hora incorrecta para ${c.fecha} ${c.hora}: ${texto}`);
    });
  }
});
