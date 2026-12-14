/*!
 * GADU Turnos · inicialización y sanitización de Sentry (navegador).
 *
 * El bundle local es vendor/sentry.browser.min.js (@sentry/browser 11.27.0).
 * El DSN no se escribe acá: se obtiene de /api/sentry-config, que lo lee de
 * SENTRY_DSN en Vercel. Si no hay DSN, Sentry queda deshabilitado.
 */
(function (root, factory) {
    "use strict";
    var api = factory(root);
    if (typeof module === "object" && module.exports) module.exports = api;
    if (root) root.GaduSentry = api;
})(typeof window !== "undefined" ? window : globalThis, function (root) {
    "use strict";

    var SECRET_KEYS = {
        authorization: 1, auth: 1, cookie: 1, cookies: 1, "set-cookie": 1,
        apikey: 1, api_key: 1, "x-api-key": 1, "x-forwarded-for": 1,
        token: 1, access_token: 1, refresh_token: 1, id_token: 1,
        session: 1, session_id: 1, support_token: 1, support_code: 1,
        support_sid: 1, impersonation: 1, impersonation_token: 1,
        password: 1, pass: 1, pin: 1, secret: 1, client_secret: 1
    };

    var PII_KEYS = {
        email: 1, mail: 1, phone: 1, telefono: 1, telefono_contacto: 1,
        whatsapp: 1, nombre: 1, name: 1, client_name: 1, cliente_nombre: 1,
        dni: 1, cuil: 1, cuit: 1, documento: 1, document: 1,
        direccion: 1, address: 1, motivo: 1, notes: 1, notas: 1,
        code: 1, query_string: 1, ip: 1, ip_address: 1, remote_addr: 1
    };

    var URL_KEYS = { url: 1, uri: 1, filename: 1, abs_path: 1, transaction: 1, referer: 1 };

    var MAX_DEPTH = 8;
    var MAX_TEXT = 1200;

    function redactString(value) {
        var text = String(value == null ? "" : value);
        text = text.replace(/Bearer\s+[A-Za-z0-9._~+/=-]+/gi, "Bearer [redacted]");
        text = text.replace(/\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/g, "[email]");
        text = text.replace(/\b\d{2}-?\d{8}-?\d\b/g, "[cuil]");
        text = text.replace(/\b(?:\+?54\s?9?\s?)?\d{2,4}[\s.-]?\d{6,10}\b/g, "[telefono]");
        text = text.replace(/\b\d{7,8}\b/g, "[documento]");
        text = text.replace(/\b\d{6}\b/g, "[codigo]");
        text = text.replace(
            /\b(token|access_token|refresh_token|id_token|code|pin|password|email|telefono|whatsapp|cuil|cuit|dni|support_code|support_token)\b(\s*[:=]\s*)[^&\s,;]+/gi,
            "$1$2[redacted]"
        );
        if (text.length > MAX_TEXT) text = text.slice(0, MAX_TEXT) + "…";
        return text;
    }

    function sanitizeUrl(value) {
        var text = String(value == null ? "" : value);
        var cut = text.search(/[?#]/);
        if (cut >= 0) text = text.slice(0, cut);
        return redactString(text);
    }

    function isSecretKey(key) {
        return !!SECRET_KEYS[String(key || "").toLowerCase()];
    }

    function isPiiKey(key) {
        return !!PII_KEYS[String(key || "").toLowerCase()];
    }

    function sanitizeValue(value, key, depth, seen) {
        var lower = String(key || "").toLowerCase();
        if (isSecretKey(lower) || isPiiKey(lower)) return undefined;
        if (value == null) return value;
        if (depth > MAX_DEPTH) return "[truncated]";
        if (typeof value === "string") {
            return URL_KEYS[lower] ? sanitizeUrl(value) : redactString(value);
        }
        if (typeof value === "number" || typeof value === "boolean") return value;
        if (typeof value !== "object") return undefined;

        if (seen.indexOf(value) !== -1) return "[circular]";
        seen.push(value);
        try {
            if (Array.isArray(value)) {
                return value.map(function (item) {
                    return sanitizeValue(item, key, depth + 1, seen);
                }).filter(function (item) { return item !== undefined; });
            }
            var clean = {};
            Object.keys(value).forEach(function (k) {
                var sanitized = sanitizeValue(value[k], k, depth + 1, seen);
                if (sanitized !== undefined) clean[k] = sanitized;
            });
            return clean;
        } finally {
            seen.pop();
        }
    }

    function sanitizeBreadcrumb(breadcrumb) {
        if (!breadcrumb || typeof breadcrumb !== "object") return breadcrumb;
        var clean = {};
        if (breadcrumb.timestamp !== undefined) clean.timestamp = breadcrumb.timestamp;
        if (breadcrumb.level !== undefined) clean.level = String(breadcrumb.level);
        if (breadcrumb.category !== undefined) clean.category = redactString(breadcrumb.category);
        if (breadcrumb.type !== undefined) clean.type = String(breadcrumb.type);
        if (breadcrumb.message !== undefined) clean.message = redactString(breadcrumb.message);
        // data se descarta: puede contener formularios, tokens o datos de clientas.
        return clean;
    }

    function sanitizeEvent(event) {
        if (!event || typeof event !== "object") return event;
        var clean = sanitizeValue(event, "", 0, []);
        if (!clean || typeof clean !== "object") return clean;
        delete clean.user;
        if (clean.request && typeof clean.request === "object") {
            delete clean.request.data;
            delete clean.request.cookies;
            if (clean.request.url) clean.request.url = sanitizeUrl(clean.request.url);
            if (clean.request.query_string) delete clean.request.query_string;
        }
        if (Array.isArray(clean.breadcrumbs)) {
            clean.breadcrumbs = clean.breadcrumbs.map(sanitizeBreadcrumb);
        }
        return clean;
    }

    function buildOptions(dsn, environment) {
        return {
            dsn: dsn,
            environment: environment || "production",
            sendDefaultPii: false,
            tracesSampleRate: 0,
            autoSessionTracking: false,
            maxBreadcrumbs: 20,
            beforeSend: function (event) {
                try { return sanitizeEvent(event); } catch (error) { return null; }
            },
            beforeBreadcrumb: function (breadcrumb) {
                try { return sanitizeBreadcrumb(breadcrumb); } catch (error) { return null; }
            }
        };
    }

    function initSentry(config) {
        var sentry = root && root.Sentry;
        if (!sentry || typeof sentry.init !== "function") return false;
        var dsn = config && typeof config.dsn === "string" ? config.dsn.trim() : "";
        if (!dsn) return false;
        try {
            sentry.init(buildOptions(dsn, config.environment));
            return true;
        } catch (error) {
            return false;
        }
    }

    function loadConfig() {
        if (!root || typeof root.fetch !== "function") return Promise.resolve({ dsn: "" });
        return root.fetch("/api/sentry-config", {
            credentials: "same-origin",
            cache: "no-store"
        }).then(function (response) {
            if (!response || !response.ok) return { dsn: "" };
            return response.json().catch(function () { return { dsn: "" }; });
        }).then(function (data) {
            return data && typeof data === "object" ? data : { dsn: "" };
        }).catch(function () {
            return { dsn: "" };
        });
    }

    function boot() {
        return loadConfig().then(function (config) {
            var enabled = config && config.dsn ? initSentry(config) : false;
            if (root) root.__GADU_SENTRY_ENABLED__ = enabled;
            return enabled;
        }).catch(function () {
            if (root) root.__GADU_SENTRY_ENABLED__ = false;
            return false;
        });
    }

    if (typeof document !== "undefined" && typeof window !== "undefined") {
        if (document.readyState === "loading") {
            document.addEventListener("DOMContentLoaded", boot, { once: true });
        } else {
            boot();
        }
    }

    return {
        redactString: redactString,
        sanitizeUrl: sanitizeUrl,
        sanitizeEvent: sanitizeEvent,
        sanitizeBreadcrumb: sanitizeBreadcrumb,
        buildOptions: buildOptions,
        initSentry: initSentry,
        loadConfig: loadConfig,
        boot: boot
    };
});
