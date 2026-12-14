'use strict';

/**
 * I131 · Soporte: acciones acotadas auditadas.
 *
 *   · solo write_acotado puede mutar;
 *   · read, finanzas, planes, cobros y dominios desconocidos se rechazan;
 *   · perfil/horarios/reservas no tocan columnas financieras;
 *   · cada cambio deja support_events + auditoria_admin + notificación.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const sql = readFileSync(join(RAIZ, 'supabase', 'sql', 'i131_gadu_soporte_acciones_acotadas.sql'), 'utf8');
const edge = readFileSync(join(RAIZ, 'supabase', 'functions', 'support-session', 'index.ts'), 'utf8');
const consola = readFileSync(join(RAIZ, 'soporte.html'), 'utf8');

test('i131 · sesión write_acotado y whitelist de dominios', () => {
  assert.match(sql, /soporte_aplicar_accion/);
  assert.match(sql, /v_s\.scope <> 'write_acotado'/);
  assert.match(sql, /v_dominio not in \('perfil', 'horarios', 'reservas'\)/);
  assert.match(sql, /solo_lectura/);
  assert.match(sql, /dominio_no_permitido/);
});

test('i131 · bloqueo de finanzas/planes/cobros y borrados', () => {
  assert.match(sql, /solo_lectura/);
  assert.match(sql, /dominio_no_permitido/);
  assert.doesNotMatch(sql, /update public\.(gastos|deudas|pagos_deudas|planes|salones)\s+set\s+.*(price|sena|monto|balance)/i);
  assert.doesNotMatch(sql, /delete from/i);
  assert.doesNotMatch(sql, /drop\s+(table|policy)/i);
});

test('i131 · perfil solo campos públicos, sin plan/cobro', () => {
  assert.match(sql, /'nombre', 'telefono_contacto', 'instagram', 'descripcion', 'direccion', 'bio', 'rubro'/);
  assert.match(sql, /update public\.salones/);
  assert.doesNotMatch(sql, /plan_id\s*=|estado_suscripcion\s*=|suscripcion_desde\s*=/);
});

test('i131 · horarios y reservas acotadas', () => {
  assert.match(sql, /profesional_horarios/);
  assert.match(sql, /miembros_salon/);
  assert.match(sql, /update public\.turnos/);
  assert.match(sql, /status = v_status/);
  assert.match(sql, /lower\(status\) not in \('completed', 'realizado'\)/);
  assert.doesNotMatch(sql, /price\s*=|sena\s*=|metodo_pago\s*=/);
  assert.match(sql, /jsonb_array_length\(v_datos->'horarios'\) > 50/);
});

test('i131 · auditoría, aviso y rechazo auditado', () => {
  assert.match(sql, /insert into public\.support_events/);
  assert.match(sql, /insert into public\.auditoria_admin/);
  assert.match(sql, /insert into public\.notificaciones/);
  assert.match(sql, /accion_bloqueada/);
  assert.match(sql, /motivo', 'sesion_invalida'/);
  assert.match(sql, /Cambio de soporte registrado/);
  assert.doesNotMatch(sql, /notificaciones[\s\S]{0,300}(precio|monto|ganancia|sena)/i);
});

test('edge · action conectada a la RPC de mutación', () => {
  assert.match(edge, /soporte_aplicar_accion/);
  assert.match(edge, /p_dominio: dominio/);
  assert.match(edge, /p_datos: datos/);
  assert.match(edge, /solo_lectura/);
});

test('consola · formularios write y ningún campo financiero', () => {
  assert.match(consola, /id="form-perfil"/);
  assert.match(consola, /id="form-horarios"/);
  assert.match(consola, /id="form-reservas"/);
  assert.match(consola, /id="acciones"/);
  assert.match(consola, /accion: "accion"/);
  assert.doesNotMatch(consola, /id="(gastos|deudas|balance|precio|monto)/i);
});
