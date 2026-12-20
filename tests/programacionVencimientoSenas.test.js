'use strict';

/**
 * Tramo 3 · Programación del vencimiento automático de señas (I163).
 *
 * Verifica el script/documentación idempotente, el uso condicional de pg_cron,
 * que no haga backfill destructivo y que el fallback de la UI siga presente.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i163_gadu_programar_vencimiento_senas.sql'), 'utf8').replace(/\r\n/g, '\n');
// Quita el prefijo de comentario de cada línea para validar también la documentación a través de saltos de línea.
const flat = sql.replace(/^\s*--\s?/gm, ' ').replace(/\s+/g, ' ');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');

test('I163 · exige i153 y programa el job solo si pg_cron está disponible', () => {
  assert.match(flat, /to_regprocedure\('public\.gadu_expirar_senas_vencidas\(integer\)'\)/);
  assert.match(flat, /pg_extension where extname = 'pg_cron'/);
  // Si ya existe el job, lo reemplaza (idempotente) antes de schedulear.
  assert.match(flat, /if exists \(select 1 from cron\.job where jobname = 'gadu-expirar-senas'\) then perform cron\.unschedule\('gadu-expirar-senas'\);/);
  assert.match(flat, /cron\.schedule\(\s*'gadu-expirar-senas',\s*'\*\/10 \* \* \* \*',\s*'select public\.gadu_expirar_senas_vencidas\(\);'\s*\)/);
  // Sin pg_cron: NO falla, deja aviso para usar el fallback.
  assert.match(flat, /raise notice 'I163: pg_cron no esta habilitada\./);
});

test('I163 · no hace backfill ni DML destructivo sobre solicitudes viejas', () => {
  assert.doesNotMatch(sql, /\b(delete\s+from|truncate|drop\s+table)\b/i);
  assert.doesNotMatch(sql, /\bupdate\s+public\.solicitudes_reserva\b/i);
  assert.doesNotMatch(sql, /\binsert\s+into\s+public\.solicitudes_reserva\b/i);
  assert.doesNotMatch(sql, /\balter\s+table\s+public\.solicitudes_reserva\b/i);
  assert.match(sql, /No hay backfill de sena_vence_en en esta migración\./i);
});

test('I163 · documenta fallback UI, scheduler externo con service_role y verificación', () => {
  assert.match(flat, /public\.gadu_expirar_senas_vencidas_salon\(p_salon_id, 50\)/);
  assert.match(flat, /Supabase Scheduled Edge Function, Vercel Cron o runner/);
  assert.match(flat, /select public\.gadu_expirar_senas_vencidas\(\);/);
  assert.match(flat, /El secreto service_role debe quedar SOLO en el scheduler\/servidor\./);
  assert.match(flat, /from cron\.job where jobname = 'gadu-expirar-senas'/);
});

test('fallback UI · index.html sigue llamando gadu_expirar_senas_vencidas_salon al cargar solicitudes', () => {
  assert.match(index, /supabase\.rpc\('gadu_expirar_senas_vencidas_salon', \{[\s\S]*?p_salon_id: contexto\.salonId,[\s\S]*?p_limite: 50[\s\S]*?\}\);/);
  assert.match(index, /cargandoSolicitudes = true;[\s\S]*?gadu_expirar_senas_vencidas_salon/);
});
