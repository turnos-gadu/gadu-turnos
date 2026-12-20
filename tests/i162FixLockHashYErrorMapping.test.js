'use strict';

/**
 * I162 · Fix del lock hashtextextended + visibilidad de errores al reservar.
 *
 * Cubre:
 *   - la migración i162 reemplaza los casts ::bytea por ::text y usa 0::bigint;
 *   - conserva firmas, SECURITY DEFINER, search_path y grants;
 *   - limpia el bloque duplicado de contadores de i159;
 *   - reservar.html loguea el error real, conserva code/status y mapea
 *     slugs/códigos PostgREST en vez de caer siempre al genérico.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync, readdirSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const reservar = readFileSync(join(RAIZ, 'reservar.html'), 'utf8').replace(/\r\n/g, '\n');
const i162 = readFileSync(join(RAIZ, 'supabase', 'sql', 'i162_gadu_fix_lock_hashtextextended.sql'), 'utf8').replace(/\r\n/g, '\n');
const sqlDir = join(RAIZ, 'supabase', 'sql');

function entre(texto, desde, hasta) {
  const i = texto.indexOf(desde);
  const f = texto.indexOf(hasta, i + desde.length);
  assert.ok(i >= 0 && f > i, 'no se encontro ' + desde);
  return texto.slice(i, f);
}

function funcionesDeI162() {
  const bloques = [];
  const re = /create or replace function public\.([a-z0-9_]+)\(/g;
  let m;
  while ((m = re.exec(i162))) {
    const inicio = m.index;
    const resto = i162.slice(inicio);
    const fin = resto.search(/\nend \$\$;/);
    assert.ok(fin > 0, 'no se encontro end $$; para ' + m[1]);
    bloques.push({ nombre: m[1], texto: resto.slice(0, fin + '\nend $$;'.length) });
  }
  return bloques;
}

test('I162 · reemplaza el cast ::bytea del lock por ::text y usa 0::bigint', () => {
  assert.match(i162, /hashtextextended\(/);
  assert.match(i162, /0::bigint/);
  // Los comentarios de cabecera pueden mencionar el bug; el código no debe repetirlo.
  const sinComentarios = i162.split('\n').filter(function (l) { return !/^\s*--/.test(l); }).join('\n');
  assert.doesNotMatch(sinComentarios, /::bytea/i);
  assert.doesNotMatch(sinComentarios, /hashtextextended\([\s\S]*?::bytea/);
  const bloques = funcionesDeI162();
  assert.equal(bloques.length, 4);
  for (const b of bloques) {
    assert.match(b.texto, /hashtextextended\(/, b.nombre + ' debe tener el lock');
    assert.match(b.texto, /0::bigint/, b.nombre + ' debe usar seed 0::bigint');
    assert.doesNotMatch(b.texto, /::bytea/i, b.nombre + ' no debe usar ::bytea');
  }
});

test('I162 · redefine las 4 funciones vigentes con firma, security definer y search_path', () => {
  const bloques = funcionesDeI162();
  const nombres = bloques.map(function (b) { return b.nombre; }).sort();
  assert.deepEqual(nombres, [
    'gadu_reserva_solicitud_v2',
    'gadu_validar_turno_guard',
    'reprogramar_mi_turno',
    'solicitud_aprobar'
  ]);
  for (const b of bloques) {
    assert.match(b.texto, /language (plpgsql|sql)/);
    assert.match(b.texto, /security definer/);
    assert.match(b.texto, /set search_path = public/);
  }
  assert.match(i162, /grant execute on function public\.gadu_reserva_solicitud_v2\([^)]*\) to anon, authenticated;/);
  assert.match(i162, /grant execute on function public\.gadu_validar_turno_guard\(\) to service_role;/);
  assert.match(i162, /grant execute on function public\.reprogramar_mi_turno\([^)]*\) to authenticated;/);
  assert.match(i162, /grant execute on function public\.solicitud_aprobar\(bigint\) to authenticated;/);
});

test('I162 · mantiene guards de estado, sena y filtros, y limpia el bloque duplicado de i159', () => {
  const v2 = entre(i162, 'create or replace function public.gadu_reserva_solicitud_v2(', 'comment on function public.gadu_reserva_solicitud_v2');
  // Contadores correctos: duplicidad y limite 3 ambos excluyen sena vencida.
  assert.equal((v2.match(/and \(sr\.sena_vence_en is null or sr\.sena_vence_en > now\(\)\);/g) || []).length, 2);
  assert.match(v2, /and sr\.creado_en > now\(\) - interval '24 hours'\s+and \(sr\.sena_vence_en is null or sr\.sena_vence_en > now\(\)\);/);
  assert.equal((v2.match(/raise exception 'solicitud_duplicada'/g) || []).length, 1);
  assert.equal((v2.match(/raise exception 'demasiadas_solicitudes'/g) || []).length, 1);
  // El viejo bloque sin filtro de vencimiento no debe seguir.
  assert.doesNotMatch(v2, /and sr\.estado = 'pendiente';\s*\n\s*if v_cantidad > 0 then\s*\n\s*raise exception 'solicitud_duplicada';\s*\n\s*end if;\s*\n\s*\n\s*if v_cantidad >= 3 then/);
  // v2 sigue usando el helper de sena y guarda snapshot.
  assert.match(v2, /public\.gadu_sena_efectiva\(p_salon_id, v_servicio\.precio_base\)/);
  assert.match(v2, /sena_vence_en := case/);
  assert.match(v2, /insert into public\.solicitudes_reserva[\s\S]*?sena_vence_en/);

  const aprobar = entre(i162, 'create or replace function public.solicitud_aprobar(', 'comment on function public.solicitud_aprobar');
  assert.match(aprobar, /from public\.solicitudes_reserva\s+where id = p_id\s+for update;/);
  assert.match(aprobar, /if s\.estado <> 'pendiente' then\s+raise exception 'solicitud_no_pendiente';/);
  assert.match(aprobar, /raise exception 'sena_pendiente'/);
  assert.match(aprobar, /while id = p_id|where id = p_id/);
  // Restaura la version valida de i151: no debe arrastrar la corrupcion de i158.
  assert.doesNotMatch(aprobar, /horarios_filas|v_turno_conflict/);
  assert.match(aprobar, /insert into public\.turnos[\s\S]*?s\.cliente_nombre[\s\S]*?s\.cliente_telefono/);

  const guard = entre(i162, 'create or replace function public.gadu_validar_turno_guard()', 'create or replace function public.reprogramar_mi_turno(');
  assert.match(guard, /hashtextextended\(/);
  assert.match(guard, /_gadu_lock_profesional_key\(/);
});

test('I162 · conserva grants, no toca estados validos y dispara reload de esquema', () => {
  assert.match(i162, /begin;/);
  assert.match(i162, /revoke all on function public\.gadu_reserva_solicitud_v2\([^)]*\) from public, anon;/);
  assert.match(i162, /revoke all on function public\.solicitud_aprobar\(bigint\) from public;/);
  assert.match(i162, /notify pgrst, 'reload schema';/);
  assert.match(i162, /commit;/);
  assert.doesNotMatch(i162, /ESTADOS_VALIDOS\s*[:=]/);
  assert.doesNotMatch(i162, /insert into public\.profesional_bloqueos/i);
});

test('I162 · reservar.html loguea el error real y conserva code/status de la respuesta', () => {
  assert.match(reservar, /console\.error\('No se pudo enviar la solicitud:', error\);/);
  assert.match(reservar, /mostrarError\(mensajeError\(error && error\.message, error && error\.code\)\);/);
  assert.match(reservar, /var errorEnvio = new Error\(detalle \|\| 'solicitud_fallida'\);/);
  assert.match(reservar, /errorEnvio\.code = \(datos && datos\.code\) \|\| \('HTTP_' \+ respuesta\.status\);/);
  assert.match(reservar, /errorEnvio\.status = respuesta\.status;/);
  assert.doesNotMatch(reservar, /mostrarError\(mensajeError\(error && error\.message\)\);/);
});

test('I162 · mensajeError mapea slugs/códigos y deja ver un código en errores desconocidos', () => {
  const fn = entre(reservar, 'function mensajeError(texto, codigo) {', 'function pintarResumenSolicitud(resumen) {');
  const mensajeError = new Function(fn + '; return mensajeError;')();

  assert.match(mensajeError('sena_vencida'), /venci/);
  assert.match(mensajeError('sena_pendiente'), /pendiente/);
  assert.match(mensajeError('function hashtextextended(bytea, integer) does not exist', '42883'), /código 42883/);
  assert.match(mensajeError('permission denied for function gadu_reserva_solicitud_v3', '42501'), /permisos[\s\S]*42501/);
  assert.match(mensajeError('Could not find the function public.gadu_reserva_solicitud_v3 in the schema cache', 'PGRST202'), /código PGRST202/);
  assert.match(mensajeError('Failed to fetch'), /conectar/);
  assert.match(mensajeError('telefono_invalido'), /WhatsApp válido/);
  const desconocido = mensajeError('error_raro_de_base', 'P0001');
  assert.match(desconocido, /No pudimos enviar la solicitud\. Probá de nuevo\./);
  assert.match(desconocido, /código: P0001/);
  const sinCodigo = mensajeError('algo_sin_codigo');
  assert.match(sinCodigo, /código: algo_sin_codigo/);
});

test('I162 · no queda ninguna migración posterior con hashtextextended(...::bytea)', () => {
  const archivos = readdirSync(sqlDir).filter(function (f) { return /^i\d+_.*\.sql$/.test(f); });
  const conNumero = archivos.map(function (f) { return { f: f, n: Number((f.match(/^i(\d+)/) || [])[1]) }; })
    .filter(function (x) { return Number.isFinite(x.n); });
  const maxN = Math.max.apply(null, conNumero.map(function (x) { return x.n; }));
  assert.ok(maxN >= 162, 'se esperaba i162 o posterior como última migración');
  const posteriores = conNumero.filter(function (x) { return x.n >= 162; });
  for (const x of posteriores) {
    const txt = readFileSync(join(sqlDir, x.f), 'utf8');
    const sinComentarios = txt.split('\n').filter(function (l) { return !/^\s*--/.test(l); }).join('\n');
    assert.doesNotMatch(sinComentarios, /hashtextextended\([\s\S]{0,400}?::bytea/, x.f + ' usa hashtextextended con bytea');
  }
});
