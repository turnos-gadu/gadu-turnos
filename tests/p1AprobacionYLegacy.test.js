'use strict';

/**
 * P1-E · i144 (F-20 + F-08).
 * Pruebas estáticas: no ejecutan SQL ni red.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, readdirSync, statSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');

const i144 = leer('supabase/sql/i144_gadu_aprobacion_y_rpcs_legadas.sql');
const i69 = leer('supabase/sql/i69_solicitudes.sql');
const i71 = leer('supabase/sql/i71_seguridad_final.sql');
const reservar = leer('reservar.html');
const index = leer('index.html');

function slice(texto, desde, hasta) {
  const inicio = texto.indexOf(desde);
  assert.ok(inicio >= 0, `falta ${desde}`);
  const fin = texto.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta}`);
  return texto.slice(inicio, fin);
}

const funcion = slice(i144, 'create or replace function public.solicitud_aprobar(p_id bigint)', 'revoke all on function public.solicitud_aprobar(bigint)');
const sqlSinComentarios = i144
  .split(/\r?\n/)
  .filter((linea) => !/^\s*--/.test(linea))
  .join('\n');

function archivosActivos() {
  const salida = [];
  const visitar = (abs) => {
    for (const nombre of readdirSync(abs)) {
      const ruta = join(abs, nombre);
      const st = statSync(ruta);
      if (st.isDirectory()) visitar(ruta);
      else if (/\.(html|js|ts|mjs|cjs)$/i.test(nombre)) salida.push(ruta);
    }
  };
  for (const raiz of ['api', 'supabase/functions']) visitar(join(RAIZ, raiz));
  for (const html of ['portal.html', 'reservar.html', 'soporte.html', 'admin.html']) salida.push(join(RAIZ, html));
  return salida;
}

test('i144 · una función reemplazada, transacción, notify y F-20 con ownership del destino', () => {
  assert.equal((i144.match(/create or replace function/g) || []).length, 1);
  assert.match(i144, /begin;/);
  assert.match(i144, /commit;/);
  assert.match(i144, /notify pgrst, 'reload schema';/);
  assert.match(funcion, /solicitud_aprobar\(p_id bigint\)[\s\S]*?returns bigint/);
  assert.match(funcion, /security definer/i);
  assert.match(funcion, /set search_path = public/i);
  assert.match(funcion, /v_prof_es_owner boolean := false;/);
  assert.match(funcion, /v_prof_es_owner := \(v_prof\.rol = 'owner'\);/);
  assert.match(funcion, /v_prof_es_owner := true;/);
  assert.match(funcion, /t\.staff_user_id = v_staff\s+or \(v_prof_es_owner and t\.staff_user_id is null\)/);
  assert.doesNotMatch(funcion, /v_es_owner and t\.staff_user_id is null/);
  assert.match(funcion, /if not v_es_owner and v_staff is distinct from auth\.uid\(\) then/);

  // No regresión: la versión i140 (precios, ficha cliente, teléfono, seña) sigue intacta.
  for (const parte of [
    'precio_lista', 'precio_tipo', 'descuento_puntos', 'v_cliente_user',
    'gadu_normalizar_telefono', 'v_sena', 'solicitud_no_pendiente',
    'pg_advisory_xact_lock', 'v_horario_ok'
  ]) {
    assert.ok(funcion.includes(parte), `solicitud_aprobar perdió ${parte}`);
  }
});

test('F-20 · grants, firma y alias aprobar_solicitud preservados', () => {
  assert.match(sqlSinComentarios, /revoke all on function public\.solicitud_aprobar\(bigint\) from public;/);
  assert.match(sqlSinComentarios, /grant execute on function public\.solicitud_aprobar\(bigint\) to authenticated;/);
  assert.doesNotMatch(sqlSinComentarios, /grant execute on function public\.solicitud_aprobar\(bigint\)[^;]*\banon\b/i);
  assert.doesNotMatch(sqlSinComentarios, /create or replace function public\.aprobar_solicitud/i);
  const alias = slice(i69, 'create or replace function public.aprobar_solicitud(', 'revoke all on function public.aprobar_solicitud(');
  assert.match(alias, /public\.solicitud_aprobar/);
});

test('F-08 · revoca EXECUTE a public/anon/authenticated sin tocar service_role ni publicar_turno_liberado', () => {
  assert.match(sqlSinComentarios, /revoke execute on function public\.public_crear_solicitud\(\s*uuid, text, text, date, time, bigint\s*\) from public, anon, authenticated;/);
  assert.match(sqlSinComentarios, /revoke execute on function public\.reservar_turno_liberado\(\s*uuid, text, text, text\s*\) from public, anon, authenticated;/);
  assert.doesNotMatch(sqlSinComentarios, /revoke[^;]*\bservice_role\b/i);
  assert.doesNotMatch(sqlSinComentarios, /grant execute on function public\.(?:public_crear_solicitud|reservar_turno_liberado)/i);
  assert.doesNotMatch(sqlSinComentarios, /drop function/i);
  assert.doesNotMatch(sqlSinComentarios, /(?:revoke|grant)[^;]*\bpublicar_turno_liberado\b/i);

  // El grant histórico a service_role de public_crear_solicitud sigue en su definición.
  assert.match(i71, /grant execute on function public\.public_crear_solicitud\([^)]*\) to anon, authenticated, service_role;/);
});

test('F-08 · frontend activo usa gadu_reserva_solicitud_v2/v3 y no las RPCs legadas', () => {
  assert.match(reservar, /\/rest\/v1\/rpc\/gadu_reserva_solicitud_v3/);
  assert.match(reservar, /\/rest\/v1\/rpc\/gadu_reserva_solicitud_v2/);
  for (const [nombre, texto] of [['reservar.html', reservar], ['index.html', index]]) {
    assert.doesNotMatch(texto, /public_crear_solicitud|reservar_turno_liberado/, `${nombre} no debe llamar RPCs legadas`);
  }
  assert.match(index, /publicar_turno_liberado/);

  const legado = /public_crear_solicitud|reservar_turno_liberado/;
  for (const ruta of archivosActivos()) {
    const texto = readFileSync(ruta, 'utf8');
    assert.doesNotMatch(texto, legado, `${ruta} no debe contener RPCs legadas`);
  }
});
