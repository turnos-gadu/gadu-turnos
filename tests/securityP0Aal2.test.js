'use strict';

/**
 * P0 seguridad: XSS admin, AAL2 real y Edge fail-closed.
 *
 *   · el checklist de perfil usa textContent, no innerHTML con bio;
 *   · admin.html no tiene bypass local de 2FA y no enrola desde AAL1;
 *   · i127 exige aal2 en es_super_admin;
 *   · impersonate/admin-user/admin-backup-trigger rechazan aal !== aal2.
 *
 * Se ejecuta con `node --test "tests/*.test.js"`. No toca red ni base.
 */

const { test } = require('node:test');
const assert = require('node:assert/strict');
const { readFileSync } = require('node:fs');
const { join } = require('node:path');

const RAIZ = join(__dirname, '..');
const leer = (ruta) => readFileSync(join(RAIZ, ruta), 'utf8');
const admin = leer('admin.html');
const i127 = leer('supabase/sql/i127_gadu_admin_aal2.sql');
const edge = {
  impersonate: leer('supabase/functions/impersonate/index.ts'),
  adminUser: leer('supabase/functions/admin-user/index.ts'),
  backup: leer('supabase/functions/admin-backup-trigger/index.ts'),
};

function bloque(texto, desde, hasta) {
  const inicio = texto.indexOf(desde);
  assert.ok(inicio > 0, `falta ${desde}`);
  const fin = texto.indexOf(hasta, inicio + desde.length);
  assert.ok(fin > inicio, `falta ${hasta} después de ${desde}`);
  return texto.slice(inicio, fin);
}

const resolver = bloque(admin, 'async function resolverDosFactores() {', 'async function iniciarEnrolamiento() {');
const enrolar = bloque(admin, 'async function iniciarEnrolamiento() {', 'async function verificarCodigo(codigo) {');

test('admin · el checklist de perfil no inyecta bio/slug con innerHTML', () => {
  assert.match(admin, /li\.textContent = \(r\.ok \? '✓' : '✗'\) \+ ' ' \+ r\.texto;/);
  assert.doesNotMatch(admin, /li\.innerHTML\s*=\s*\(r\.ok/);
  assert.doesNotMatch(admin, /innerHTML\s*=\s*[^;]*s\.bio/);
});

test('admin · sin bypass local de 24 h y AAL2 antes de acciones', () => {
  assert.doesNotMatch(admin, /dosFaVigente/);
  assert.doesNotMatch(admin, /eli_admin_2fa_ok/);
  assert.doesNotMatch(admin, /DOSFA_VIGENCIA_MS/);
  assert.doesNotMatch(admin, /marcarDosFa|limpiarDosFa/);

  const iAal = resolver.indexOf('getAuthenticatorAssuranceLevel');
  const iLista = resolver.indexOf('listFactors');
  assert.ok(iAal > 0 && iLista > iAal, 'AAL debe consultarse antes de listFactors');
  assert.match(resolver, /if \(nivel === 'aal2'\) return true;/);
  assert.match(resolver, /Tu cuenta no tiene un segundo factor/);
  assert.doesNotMatch(resolver, /await iniciarEnrolamiento\(\)/);
});

test('admin · mfa.enroll exige AAL2', () => {
  const iGuard = enrolar.indexOf("if (nivel !== 'aal2')");
  const iEnroll = enrolar.indexOf('mfa.enroll');
  assert.ok(iGuard > 0 && iEnroll > iGuard, 'mfa.enroll debe estar después del guard AAL2');
  assert.match(enrolar, /Necesitás una sesión AAL2 para enrolar/);
});

test('i127 · es_super_admin exige aal2', () => {
  assert.match(i127, /create or replace function public\.es_super_admin_aal2\(\)/);
  assert.match(i127, /auth\.jwt\(\) ->> 'aal'/);
  assert.match(i127, /\) = 'aal2'/);
  assert.match(i127, /create or replace function public\.es_super_admin\(\)/);
  assert.match(i127, /select public\.es_super_admin_aal2\(\);/);
  assert.match(i127, /grant execute on function public\.es_super_admin_aal2\(\) to authenticated/);
});

test('Edge · fail-closed en impersonate, admin-user y backup', () => {
  Object.values(edge).forEach((codigo) => {
    assert.match(codigo, /aal !== "aal2"/);
    assert.doesNotMatch(codigo, /aal === "aal1"/);
    assert.doesNotMatch(codigo, /EXIGIR_2FA/);
    assert.match(codigo, /se_requiere_2fa/);
  });
  assert.match(edge.backup, /function leerClaim\(/);
  assert.match(edge.backup, /leerClaim\(jwt, "aal"\)/);
});
