/**
 * GADU TURNOS · I130 · Support session (15 min reales)
 *
 * Acciones:
 *   iniciar  → solo SuperAdmin AAL2 + solicitud aprobada. Devuelve token opaco.
 *   datos    → valida el token en servidor y devuelve solo metadata del salón.
 *   accion   → read bloquea escrituras; write_acotado solo perfil/horarios/reservas.
 *   cerrar   → cierra la sesión y deja aviso al dueño.
 *
 * El token nunca se loguea ni se guarda en claro: la base guarda SHA-256.
 * No se consultan tablas financieras. service_role solo vive acá.
 */

import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const SUPABASE_URL = (Deno.env.get("SUPABASE_URL") || "").replace(/\/+$/, "");
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const PUBLISHABLE_KEY =
  Deno.env.get("SUPABASE_PUBLISHABLE_KEY") ||
  Deno.env.get("SUPABASE_ANON_KEY") ||
  "sb_publishable_Y32sTccT1KPn_rKSgCzpOw_1F3RZvK1";

const ORIGENES_PERMITIDOS = (
  Deno.env.get("ADMIN_ORIGINS") ||
  [
    "https://gaduturnos.vercel.app",
    "https://eli-agenda-nails.vercel.app",
    "https://elinails.github.io",
    "http://localhost:3000",
    "http://localhost:5173",
    "http://127.0.0.1:3080",
  ].join(",")
).split(",").map((x) => x.trim().replace(/\/+$/, "")).filter(Boolean);

const supabaseAdmin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, {
  auth: { persistSession: false, autoRefreshToken: false },
});

function cors(req: Request): Record<string, string> {
  const origen = (req.headers.get("origin") || "").replace(/\/+$/, "");
  const permitido = ORIGENES_PERMITIDOS.includes(origen) ? origen : ORIGENES_PERMITIDOS[0] || "*";
  return {
    "Access-Control-Allow-Origin": permitido,
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
}

function responder(body: unknown, status: number, req: Request): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors(req), "Content-Type": "application/json" },
  });
}

function leerClaim(token: string, nombre: string): unknown {
  try {
    const parte = token.split(".")[1] || "";
    const normal = parte.replace(/-/g, "+").replace(/_/g, "/");
    const padded = normal + "=".repeat((4 - (normal.length % 4)) % 4);
    const json = JSON.parse(atob(padded));
    return json?.[nombre];
  } catch {
    return null;
  }
}

function tokenAleatorio(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return Array.from(bytes).map((b) => b.toString(16).padStart(2, "0")).join("");
}

async function sha256Hex(texto: string): Promise<string> {
  const hash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(texto));
  return Array.from(new Uint8Array(hash)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors(req) });
  if (req.method !== "POST") return responder({ error: "metodo_no_permitido" }, 405, req);

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return responder({ error: "body_invalido" }, 400, req);
  }

  const accion = String(body.accion || "");
  if (!["iniciar", "datos", "accion", "cerrar"].includes(accion)) {
    return responder({ error: "accion_invalida" }, 400, req);
  }

  // Acciones con token no necesitan JWT de admin: el token es la credencial
  // temporal de 15 min. Iniciar sí exige el JWT AAL2 del SuperAdmin.
  try {
    if (accion === "iniciar") {
      const authHeader = req.headers.get("authorization") || "";
      const token = authHeader.replace(/^Bearer\s+/i, "").trim();
      if (!token) return responder({ error: "token_invalido" }, 401, req);

      const supabaseAuth = createClient(SUPABASE_URL, PUBLISHABLE_KEY, {
        global: { headers: { Authorization: `Bearer ${token}` } },
        auth: { persistSession: false, autoRefreshToken: false },
      });

      const { data: userData, error: userError } = await supabaseAuth.auth.getUser(token);
      if (userError || !userData?.user) return responder({ error: "token_invalido" }, 401, req);

      const aal = String(leerClaim(token, "aal") || "").toLowerCase();
      if (aal !== "aal2") return responder({ error: "se_requiere_2fa" }, 403, req);

      const adminId = userData.user.id;
      const { data: superAdmin, error: superError } = await supabaseAdmin
        .from("super_admins").select("user_id").eq("user_id", adminId).maybeSingle();
      if (superError || !superAdmin) return responder({ error: "sin_permisos" }, 403, req);

      const solicitudId = String(body.solicitud_id || "").trim();
      if (!/^[0-9a-f-]{36}$/i.test(solicitudId)) {
        return responder({ error: "solicitud_invalida" }, 400, req);
      }

      const tokenSesion = tokenAleatorio();
      const hash = await sha256Hex(tokenSesion);
      const { data, error } = await supabaseAdmin.rpc("soporte_iniciar_sesion", {
        p_admin_id: adminId,
        p_request_id: solicitudId,
        p_token_hash: hash,
      });
      if (error) {
        console.warn("support-session iniciar:", error.message);
        return responder({ error: error.message.includes("solicitud_no_vigente")
          ? "solicitud_no_vigente" : "no_se_pudo_iniciar" }, 409, req);
      }
      return responder({ ok: true, token: tokenSesion, ...data }, 200, req);
    }

    const tokenSesion = String(body.token || "").trim();
    if (!tokenSesion) return responder({ error: "sesion_invalida" }, 401, req);
    const hash = await sha256Hex(tokenSesion);

    const { data: validacion, error: validacionError } = await supabaseAdmin.rpc(
      "soporte_validar_sesion",
      { p_token_hash: hash },
    );
    if (validacionError || !validacion?.ok) {
      return responder({ error: "sesion_invalida" }, 401, req);
    }

    if (accion === "datos") {
      const [perfil, miembros, turnos, clientes, servicios] = await Promise.all([
        supabaseAdmin.from("salones")
          .select("nombre, telefono_contacto, instagram, descripcion, direccion, bio, rubro")
          .eq("id", validacion.salon_id).maybeSingle(),
        supabaseAdmin.from("miembros_salon")
          .select("id, nombre, rol").eq("salon_id", validacion.salon_id).eq("activo", true),
        supabaseAdmin.from("turnos")
          .select("id, appointment_date, appointment_time, status, service_type")
          .eq("salon_id", validacion.salon_id)
          .order("appointment_date", { ascending: false }).limit(20),
        supabaseAdmin.from("clientes").select("id", { count: "exact", head: true }).eq("salon_id", validacion.salon_id),
        supabaseAdmin.from("servicios").select("id", { count: "exact", head: true }).eq("salon_id", validacion.salon_id),
      ]);
      return responder({
        ok: true,
        salon: validacion.salon,
        salon_id: validacion.salon_id,
        scope: validacion.scope,
        motivo: validacion.motivo,
        expira_en: validacion.expira_en,
        session_id: validacion.session_id,
        solo_lectura: validacion.scope === "read",
        puede_escribir: validacion.scope === "write_acotado",
        perfil: perfil.data || {},
        miembros: miembros.data || [],
        turnos: turnos.data || [],
        resumen: {
          turnos: (turnos.data || []).length,
          clientes: clientes.count || 0,
          servicios: servicios.count || 0,
        },
      }, 200, req);
    }

    if (accion === "accion") {
      const dominio = String(body.dominio || "").trim().toLowerCase();
      const datos = body.datos && typeof body.datos === "object" ? body.datos : {};
      const { data, error } = await supabaseAdmin.rpc("soporte_aplicar_accion", {
        p_session_id: validacion.session_id,
        p_token_hash: hash,
        p_dominio: dominio,
        p_datos: datos,
      });
      if (error) {
        console.warn("support-session accion:", error.message);
        return responder({ error: "accion_no_permitida" }, 403, req);
      }
      if (!data || data.ok !== true) {
        const codigo = (data && data.error) || "accion_no_permitida";
        return responder({ error: codigo }, 403, req);
      }
      return responder({ ok: true, ...data }, 200, req);
    }

    const { data, error } = await supabaseAdmin.rpc("soporte_cerrar_sesion", {
      p_session_id: validacion.session_id,
      p_token_hash: hash,
    });
    if (error) return responder({ error: "no_se_pudo_cerrar" }, 409, req);
    return responder({ ok: true, ...data }, 200, req);
  } catch (error) {
    console.error("support-session:", error instanceof Error ? error.message : error);
    return responder({ error: "error_interno" }, 500, req);
  }
});
