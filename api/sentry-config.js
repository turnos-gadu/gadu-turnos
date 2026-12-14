/**
 * GADU Turnos · configuración pública de Sentry.
 *
 * El DSN se lee de una variable de entorno de Vercel en runtime y se devuelve
 * al navegador. No se hardcodea en el repo y no se expone SENTRY_AUTH_TOKEN.
 *
 * Variable esperada en Vercel:
 *   SENTRY_DSN = https://<public-key>@<org>.ingest.sentry.io/<project>
 *   (opcional) SENTRY_ENVIRONMENT
 *
 * Si la variable no existe, devuelve dsn vacío y el frontend queda sin Sentry.
 */

module.exports = function sentryConfig(req, res) {
  var dsn = String(process.env.SENTRY_DSN || "").trim();
  var environment = String(
    process.env.SENTRY_ENVIRONMENT ||
    process.env.VERCEL_ENV ||
    "production"
  ).trim();

  res.setHeader("Cache-Control", "no-store, max-age=0");
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.statusCode = 200;
  res.end(JSON.stringify({
    dsn: dsn,
    environment: environment
  }));
};
