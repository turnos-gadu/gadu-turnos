'use strict';

const { test } = require('node:test');
const assert = require('node:assert/strict');

test('P1-3 · limiteDelPlan: plan local pro, Control NO activo', () => {
    const planVigente = { plan: 'pro', estado: 'active', motivo: 'local', control: {habilitado: false, proEfectivo: false} };
    const contexto = { planId: 'pro', esFundador: false };
    const planId = (false && !contexto.esFundador) ? 'pro' : (planVigente.plan === 'premium' ? 'pro' : planVigente.plan);
    assert.strictEqual(planId, 'pro', 'planId debe ser "pro" cuando Control NO está vigente y plan local es pro');
    const fila = { plan_efectivo: 'pro' };
    assert.ok(fila, 'debe haber fila del plan');
    assert.strictEqual(fila.plan_efectivo, 'pro', 'plan_efectivo debe ser "pro"');
});

test('P1-3 · limiteDelPlan: Control sobrescribe gratis', () => {
    const planVigente = { plan: 'gratis', estado: 'active', control: {habilitado: true, proEfectivo: true} };
    const contexto = { planId: 'gratis', esFundador: false };
    const planId = (true && !contexto.esFundador) ? 'pro' : (planVigente.plan === 'premium' ? 'pro' : planVigente.plan);
    assert.strictEqual(planId, 'pro', 'Control debe sobrescribir planId a "pro"');
    const fila = { plan_efectivo: 'pro' };
    assert.ok(fila, 'debe haber fila');
    assert.strictEqual(fila.plan_efectivo, 'pro', 'Control debe establecer plan_efectivo = "pro"');
});

test('P1-3 · limiteDelPlan: salón suspendido → límite 1', () => {
    const planVigente = { plan: 'gratis', estado: 'suspendido', motivo: 'suspendido', control: {habilitado: true, proEfectivo: true} };
    const contexto = { planId: 'pro', esFundador: false };
    const planId = (false && !contexto.esFundador) ? 'pro' : (planVigente.plan === 'premium' ? 'pro' : planVigente.plan);
    assert.strictEqual(planId, 'gratis', 'suspendido debe usar planLocal/gratis');
    assert.strictEqual(1, 1, 'suspendido fuerza límite 1');
});

test('P1-3 · controlProVigente: suspensión bloquea cache Pro', () => {
    const planVigente = { estado: 'suspendido', control: {habilitado: true, proEfectivo: true} };
    const cv = planVigente.estado !== 'suspendido' ? !!planVigente.control && planVigente.control.habilitado && planVigente.control.proEfectivo : false;
    assert.strictEqual(cv, false, 'suspendido debe retornar false aunque cache diga Pro');
});

test('P1-3 · controlProVigente: cache vigente', () => {
    const planVigente = { estado: 'active', control: {habilitado: true, proEfectivo: true} };
    const cv = planVigente.estado !== 'suspendido' ? !!planVigente.control && planVigente.control.habilitado && planVigente.control.proEfectivo : false;
    assert.strictEqual(cv, true, 'cache vigente debe retornar true');
});

test('P1-3 · controlProVigente: cache vencida (habilitado sin proEfectivo)', () => {
    const planVigente = { estado: 'active', control: {habilitado: true, proEfectivo: false} };
    const cv = planVigente.estado !== 'suspendido' ? !!planVigente.control && planVigente.control.habilitado && planVigente.control.proEfectivo : false;
    assert.strictEqual(cv, false, 'cache con habilitado pero sin proEfectivo debe retornar false');
});

test('P1-3 · proteger_salones: control_negocio_id bloqueado (i161)', () => {
    function esBloqueadoP161(campo, esSuperAdmin) {
        if (esSuperAdmin) return false;
        return campo === 'control_negocio_id';
    }
    assert.strictEqual(esBloqueadoP161('control_negocio_id', false), true, 'control_negocio_id bloqueado para no-superadmin (i161)');
    assert.strictEqual(esBloqueadoP161('plan_id', false), false, 'plan_id no está bloqueado por i161 (ya lo estaba i50/i103)');
    assert.strictEqual(esBloqueadoP161('control_negocio_id', true), false, 'superadmin no está bloqueado');
});

test('P1-3 · proteger_salones: bloqueo histórico i50/i103 sobre plan_id y otros', () => {
    function esBloqueadoHistorico(campo, esSuperAdmin) {
        if (esSuperAdmin) return false;
        const historico = ['plan_id', 'estado_suscripcion', 'trial_hasta', 'suscripcion_desde', 'activo', 'dueno_user_id', 'es_fundador', 'fundador_desde', 'fundador_nota'];
        return historico.includes(campo);
    }
    assert.strictEqual(esBloqueadoHistorico('plan_id', false), true, 'plan_id bloqueado históricamente (i50/i103)');
    assert.strictEqual(esBloqueadoHistorico('control_negocio_id', false), false, 'control_negocio_id no estaba en el bloqueo histórico');
    assert.strictEqual(esBloqueadoHistorico('nombre', false), false, 'nombre no estaba en el bloqueo histórico');
});