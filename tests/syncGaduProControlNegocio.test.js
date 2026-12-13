'use strict';

/**
 * Vínculo salón ↔ negocio de GADU Control (`control_negocio_id`).
 *
 *   · `sync-gadu-pro` lee `salones.control_negocio_id` si la columna existe (i120)
 *     y degrada al SELECT viejo si todavía no se aplicó;
 *   · manda `control_negocio_id` solo si es un UUID válido, con email siempre;
 *   · si Control rechaza el negocio, reintenta una vez por email;
 *   · la selección del salón sigue siendo determinista (owner activa primero,
 *     la más antigua como desempate).
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const edge = readFileSync(
  join(RAIZ, 'supabase', 'functions', 'sync-gadu-pro', 'index.ts'),
  'utf8',
);
const sql = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i120_gadu_control_negocio_id.sql'),
  'utf8',
);
const readme = readFileSync(join(RAIZ, 'README.md'), 'utf8');

const SQL_CODIGO = sql
  .split('\n')
  .filter((linea) => !linea.trim().startsWith('--'))
  .join('\n');

test('control_negocio_id · el salón se lee con la columna y fallback si falta', () => {
  assert.match(edge, /\.select\("id, plan_id, es_fundador, control_negocio_id"\)/);
  assert.match(edge, /\.select\("id, plan_id, es_fundador"\)/);
  assert.match(edge, /control_negocio_id\|42703\|PGRST204\|does not exist/);
});

test('control_negocio_id · solo viaja si es un UUID válido', () => {
  assert.match(edge, /const controlNegocioCrudo =/);
  assert.match(edge, /\.trim\(\)\.toLowerCase\(\)/);
  assert.match(edge, /const controlNegocioId = UUID\.test\(controlNegocioCrudo\)/);
});

test('control_negocio_id · email siempre, negocio condicional', () => {
  assert.match(edge, /email: opciones\.email,/);
  assert.match(edge, /\.\.\.\(opciones\.controlNegocioId/);
  assert.match(edge, /control_negocio_id: opciones\.controlNegocioId/);
});

test('control_negocio_id · rechazo de Control reintenta por email', () => {
  assert.match(edge, /negocio_no_autorizado\|no_autorizado\|sin_permiso/);
  assert.match(edge, /fallback por email/);
  assert.match(edge, /controlNegocioId: null/);
  assert.match(edge, /saltado: negocioIdRechazado \? "negocio_id_rechazado"/);
});

test('control_negocio_id · la selección del salón sigue ordenada', () => {
  assert.match(edge, /\.order\("creado_en", \{ ascending: true \}\)/);
  assert.match(edge, /m\.rol === "owner"/);
  assert.match(edge, /\|\| activas\[0\]/);
});

test('i120 · idempotente, nullable y sin escrituras de plan', () => {
  assert.match(sql, /add column if not exists control_negocio_id uuid/);
  assert.match(sql, /create index if not exists salones_control_negocio_id_idx/);
  assert.match(sql, /where control_negocio_id is not null/);
  assert.match(sql, /comment on column public\.salones\.control_negocio_id/);
  assert.doesNotMatch(SQL_CODIGO, /\bdrop\b/i);
  assert.doesNotMatch(SQL_CODIGO, /\bdelete\b/i);
  assert.doesNotMatch(SQL_CODIGO, /\bupdate\b\s+public\./i);
});

test('README · documenta el mapeo y el fallback', () => {
  assert.match(readme, /control_negocio_id/);
  assert.match(readme, /i120/);
  assert.match(readme, /negocio_id_rechazado/);
});
