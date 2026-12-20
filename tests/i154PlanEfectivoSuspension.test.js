'use strict';

/**
 * I154/I155 · P0-1: plan efectivo vs. suspensión del salón.
 *
 * Contrato:
 *   · _saas_plan_efectivo no promueve a Pro por Control si salones.activo=false.
 *   · _gadu_entitlement_pro / gadu_es_pro / mi_entitlement_control respetan activo.
 *   · admin_salones_plan_efectivo delega en _saas_plan_efectivo.
 *   · UI: la suspensión gana sobre una caché de Control que todavía diga Pro.
 *
 * Pruebas estáticas sobre SQL + fixtures JS ejecutados en node:vm.
 * No tocan red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');
const vm = require('node:vm');

const RAIZ = join(__dirname, '..');
const index = readFileSync(join(RAIZ, 'index.html'), 'utf8');
const i154 = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i154_gadu_plan_efectivo_respeta_suspension.sql'),
  'utf8',
).replace(/\r\n/g, '\n');
const i155 = readFileSync(
  join(RAIZ, 'supabase', 'sql', 'i155_gadu_admin_plan_efectivo_unico.sql'),
  'utf8',
).replace(/\r\n/g, '\n');

function bloque(sql, firma, cierre = '$$;') {
  const i = sql.indexOf(firma);
  assert.ok(i >= 0, 'falta ' + firma);
  const f = sql.indexOf(cierre, i + firma.length);
  assert.ok(f > i, 'falta cierre de ' + firma);
  return sql.slice(i, f + cierre.length);
}

function codigo(texto) {
  return texto.split('\n').filter((l) => !l.trim().startsWith('--')).join('\n');
}

test('I154 · _saas_plan_efectivo exige salón activo para promover Pro de Control', () => {
  const fn = codigo(bloque(i154, 'create or replace function public._saas_plan_efectivo(', '$$;'));
  const promo = fn.slice(fn.indexOf('if coalesce(v_fila.activo, true)\n       and v_plan'));
  assert.match(promo, /if coalesce\(v_fila\.activo, true\)\s+and v_plan = 'gratis'\s+and public\._gadu_entitlement_pro\(p_salon\) then/);
  assert.doesNotMatch(fn, /^\s*if v_plan = 'gratis' and public\._gadu_entitlement_pro/m);
  assert.match(fn, /v_plan := 'pro';/);
  assert.match(fn, /v_estado := 'active';/);
  assert.match(fn, /v_motivo := 'control';/);
  assert.match(fn, /security definer/i);
  assert.match(fn, /set search_path = public/i);
});

test('I154 · _gadu_entitlement_pro exige salón activo sin volver a _saas_plan_efectivo', () => {
  const fn = codigo(bloque(i154, 'create or replace function public._gadu_entitlement_pro(', '$$;'));
  assert.match(fn, /join public\.salones s on s\.id = ec\.salon_id/);
  assert.match(fn, /and coalesce\(s\.activo, true\)/);
  assert.match(fn, /and ec\.pro/);
  assert.match(fn, /ec\.valid_until is null or ec\.valid_until > now\(\)/);
  assert.match(fn, /public\._gadu_control_habilitado\(\)/);
  assert.doesNotMatch(fn, /_saas_plan_efectivo\s*\(/);
  assert.match(i154, /revoke all on function public\._gadu_entitlement_pro\(uuid\) from public, anon, authenticated;/);
});

test('I154 · gadu_es_pro devuelve false para salón suspendido y conserva su contrato', () => {
  const fn = codigo(bloque(i154, 'create or replace function public.gadu_es_pro(', '$$;'));
  assert.match(fn, /if exists \(\s*select 1\s+from public\.salones s\s+where s\.id = p_salon\s+and s\.activo is false\s*\) then\s*return false;\s*end if;/);
  assert.match(fn, /from public\._saas_plan_efectivo\(p_salon\) e;/);
  assert.match(fn, /return public\._gadu_entitlement_pro\(p_salon\);/);
  assert.match(i154, /revoke all on function public\.gadu_es_pro\(uuid\) from public, anon, authenticated;/);
});

test('I154 · mi_entitlement_control exige salón activo para pro_efectivo/trial', () => {
  const fn = codigo(bloque(i154, 'create or replace function public.mi_entitlement_control(', '$$;'));
  assert.match(fn, /v_activo\s+boolean := false;/);
  assert.match(fn, /select coalesce\(s\.activo, true\)\s+into v_activo\s+from public\.salones s/);
  assert.match(fn, /v_vigente := coalesce\(v_activo, false\)\s+and coalesce\(v_fila\.pro, false\)\s+and \(v_fila\.valid_until is null or v_fila\.valid_until > now\(\)\)\s+and v_habilitado;/);
  // No se cambia el contrato de grants de la RPC de lectura.
  assert.match(i154, /revoke all on function public\.mi_entitlement_control\(\) from public, anon;/);
  assert.match(i154, /grant execute on function public\.mi_entitlement_control\(\) to authenticated;/);
});

test('I154 · transaccional, idempotente, sin DML destructivo y sin tocar TTL/vinculación', () => {
  const sql = codigo(i154);
  assert.match(sql, /^begin;/m);
  assert.match(sql, /^commit;/m);
  assert.match(sql, /notify pgrst, 'reload schema';/);
  assert.doesNotMatch(sql, /drop\s+function|drop\s+table|delete\s+from|truncate/i);
  assert.doesNotMatch(sql, /update\s+public\.salones|salones\.plan_id\s*=/i);
  // No se agregan reglas de vinculación/TTL a esta migración (siguen como en i115).
  assert.doesNotMatch(sql, /^\s*vinculacion\s*=/im);
  assert.doesNotMatch(sql, /consultado_en\s*=\s*now\(\)/i);
});

test('I155 · admin_salones_plan_efectivo delega en _saas_plan_efectivo y conserva firma/grants', () => {
  const fn = codigo(bloque(i155, 'create or replace function public.admin_salones_plan_efectivo()', '$$;'));
  for (const columna of [
    'salon_id uuid', 'plan_local text', 'es_fundador boolean', 'entitlement_plan text',
    'entitlement_pro boolean', 'entitlement_valid_until timestamptz',
    'entitlement_consultado_en timestamptz', 'source text', 'plan_efectivo text', 'pro boolean',
  ]) {
    assert.ok(fn.includes(columna), 'falta columna de firma: ' + columna);
  }
  assert.match(fn, /if not public\.es_super_admin\(\) then\s*return;\s*end if;/);
  assert.match(fn, /cross join lateral public\._saas_plan_efectivo\(s\.id\) pe/);
  assert.match(fn, /public\._gadu_entitlement_pro\(s\.id\)/);
  assert.match(fn, /when pe\.plan_efectivo = 'gratis' then 'freemium'/);
  assert.match(fn, /when pe\.motivo = 'control' then 'control'/);
  assert.match(fn, /\(pe\.plan_efectivo <> 'gratis'\)/);
  assert.doesNotMatch(fn, /\(e\.pro\b|e\.valid_until > now\(\)/);
  assert.match(i155, /revoke all on function public\.admin_salones_plan_efectivo\(\) from public, anon;/);
  assert.match(i155, /grant execute on function public\.admin_salones_plan_efectivo\(\) to authenticated;/);
  assert.match(i155, /^begin;/m);
  assert.match(i155, /^commit;/m);
  assert.doesNotMatch(codigo(i155), /\binsert into\b|\bupdate\s+public\.|\bdelete from\b|\bdrop\b/i);
});

function funcionJs(nombre) {
  const start = index.indexOf('            function ' + nombre + '(');
  assert.ok(start >= 0, 'falta function ' + nombre);
  const endMarcador = '\n            }\n';
  const end = index.indexOf(endMarcador, start);
  assert.ok(end > start, 'falta cierre de ' + nombre);
  return index.slice(start, end + endMarcador.length);
}

const funcionControl = funcionJs('controlProVigente');
const funcionDias = funcionJs('diasEnPalabras');
const funcionAviso = funcionJs('avisoEstadoPlan');
const funcionGratis = funcionJs('esPlanGratis');

function correrUi(estadoPlan, control, contextoExtra) {
  const ctx = {
    planVigente: {
      disponible: true,
      plan: 'gratis',
      estado: 'active',
      motivo: 'pago_vigente',
      dias: null,
      trialHasta: null,
      venceEn: null,
      ...estadoPlan,
      control: {
        habilitado: true,
        proEfectivo: false,
        pro: false,
        trial: false,
        plan: null,
        ...control,
      },
    },
    contexto: { planId: 'gratis', esFundador: false, ...contextoExtra },
  };
  vm.createContext(ctx);
  vm.runInContext(
    funcionControl + '\n' + funcionDias + '\n' + funcionAviso + '\n' + funcionGratis,
    ctx,
  );
  return {
    controlProVigente: ctx.controlProVigente(),
    esPlanGratis: ctx.esPlanGratis(),
    aviso: ctx.avisoEstadoPlan(),
  };
}

test('UI fixture · suspendido con Control proEfectivo viejo: no cuenta como Pro y muestra suspensión', () => {
  const r = correrUi(
    { estado: 'suspendido', plan: 'gratis', motivo: 'salon_suspendido' },
    { habilitado: true, proEfectivo: true, pro: true, plan: 'pro' },
    { planId: 'gratis' },
  );
  assert.equal(r.controlProVigente, false);
  assert.equal(r.esPlanGratis, true);
  assert.ok(r.aviso && r.aviso.tipo === 'warn');
  assert.match(r.aviso.texto, /suspendido/i);
});

test('UI fixture · activo con Pro de Control: sigue siendo Pro y no muestra aviso de estado', () => {
  const r = correrUi(
    { estado: 'active', plan: 'pro', motivo: 'control' },
    { habilitado: true, proEfectivo: true, pro: true, plan: 'pro' },
    { planId: 'pro' },
  );
  assert.equal(r.controlProVigente, true);
  assert.equal(r.esPlanGratis, false);
  assert.equal(r.aviso, null);
});

test('UI fixture · activo sin Control Pro: gratis normal sin aviso', () => {
  const r = correrUi(
    { estado: 'active', plan: 'gratis', motivo: 'pago_vigente' },
    { habilitado: false, proEfectivo: false, pro: false, plan: null },
    { planId: 'gratis' },
  );
  assert.equal(r.controlProVigente, false);
  assert.equal(r.esPlanGratis, true);
  assert.equal(r.aviso, null);
});
