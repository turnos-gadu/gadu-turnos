// GADU Turnos — Service Worker
// Red primero; cache como respaldo. Precarga el shell para que la app abra
// sin conexión y para no devolver nunca "undefined" en respondWith (iOS muestra
// "no se puede abrir la página" en ese caso).
// GADU v36: orb animado de carga (thinking-orbs) y shell actualizado.
// GADU v37: tarjeta OG comercial JPG y shell actualizado.
// Subir esta constante cada vez que cambie el shell.
const CACHE = 'gadu-turnos-v37';
// Causa 3 · red colgada: la navegación no espera más de 8 s al servidor; al
// agotarse se aborta el fetch y el catch sirve el respaldo en caché.
const TIMEOUT_NAVEGACION_MS = 8000;
const SHELL = [
    './',
    'index.html',
    'admin.html',
    'reservar.html',
    'portal.html',
    'terminos.html',
    'privacidad.html',
    'cookies.html',
    'aviso-legal.html',
    'legal.css',
    'sentry-init.js',
    'vendor/sentry.browser.min.js',
    'vendor/thinking-orbs/engine.es.js',
    'vendor/thinking-orbs-splash.js',
    'styles.css',
    'gadu-temas.css',
    'gadu-turnos-emblem.png',
    'og-gadu-turnos.jpg',
    'icon-192.png',
    'icon-512.png',
    'apple-touch-icon.png',
    'favicon-32.png',
    'favicon-16.png'
];

// Manifest y estilos estáticos se sirven siempre frescos (no cacheados)
const EXCLUDE_FROM_CACHE = ['manifest.json'];

// Rutas del shell que sí se cachean por navegación (sin query), con su archivo
// de respaldo offline. Cualquier otra navegación NO se cachea: así la caché no
// crece con URLs variables (?slug=, ?origen=, etc.).
const RUTAS_OFFLINE = {
    '/': './',
    '/index.html': 'index.html',
    '/admin.html': 'admin.html',
    '/reservar': 'reservar.html',
    '/reservar.html': 'reservar.html',
    '/portal.html': 'portal.html',
    '/terminos': 'terminos.html',
    '/terminos.html': 'terminos.html',
    '/privacidad': 'privacidad.html',
    '/privacidad.html': 'privacidad.html',
    '/cookies': 'cookies.html',
    '/cookies.html': 'cookies.html',
    '/aviso-legal': 'aviso-legal.html',
    '/aviso-legal.html': 'aviso-legal.html'
};

function rutaOffline(pathname) {
    const limpia = String(pathname || '').replace(/\/+$/, '') || '/';
    if (RUTAS_OFFLINE[limpia]) return RUTAS_OFFLINE[limpia];
    // /reservar/<slug> comparte el shell de reservas.
    if (/^\/reservar\/[^/]+$/.test(limpia)) return 'reservar.html';
    return null;
}

// Solo las rutas exactas del shell se guardan en caché; un slug nuevo no
// debe crear una entrada nueva por cada salón.
function esRutaShellExacta(pathname) {
    const limpia = String(pathname || '').replace(/\/+$/, '') || '/';
    return Object.prototype.hasOwnProperty.call(RUTAS_OFFLINE, limpia);
}

function paginaSinConexion() {
    return new Response(
        '<!doctype html><meta charset="utf-8"><title>Sin conexión</title>' +
        '<body style="font-family:system-ui;padding:2rem;text-align:center">' +
        '<h1>Sin conexión</h1>' +
        '<p>Esta página necesita internet. Abrí la app con conexión al menos una vez.</p></body>',
        { headers: { 'Content-Type': 'text/html; charset=utf-8' } }
    );
}

// I50: permite que la pagina pida activar la version nueva
self.addEventListener('message', function (evento) {
    if (evento.data && evento.data.tipo === 'SKIP_WAITING') self.skipWaiting();
});

self.addEventListener('install', function(evento) {
    // I53: activar la version nueva de inmediato. Antes habia que tocar el
    // banner "Recargar"; si la usuaria lo ignoraba, seguia con el HTML viejo.
    self.skipWaiting();
    evento.waitUntil(
        caches.open(CACHE).then(function(cache) {
            return Promise.all(SHELL.map(function(ruta) {
                return cache.add(new Request(ruta, { cache: 'reload' })).catch(function() { /* seguimos */ });
            }));
        })
    );
});

self.addEventListener('activate', function(evento) {
    evento.waitUntil(
        caches.keys().then(function(claves) {
            return Promise.all(claves.map(function(clave) {
                if (clave !== CACHE) return caches.delete(clave);
            }));
        }).then(function() { return self.clients.claim(); })
    );
});

self.addEventListener('fetch', function(evento) {
    const peticion = evento.request;
    if (peticion.method !== 'GET') return;
    if (peticion.url.indexOf(self.location.origin) !== 0) return;

    const url = new URL(peticion.url);

    // No cachear manifest ni otros archivos en EXCLUDE_FROM_CACHE
    if (EXCLUDE_FROM_CACHE.some(function(path) { return url.pathname.endsWith(path); })) {
        evento.respondWith(fetch(peticion, { cache: 'no-store' }));
        return;
    }

    // Solo se guardan rutas exactas del shell y sin query: la caché no crece
    // por slug ni por URLs variables.
    const respaldoOffline = rutaOffline(url.pathname);
    const sePuedeCachear = esRutaShellExacta(url.pathname) && url.search === '';

    const esNavegacion = peticion.mode === 'navigate';
    const opciones = esNavegacion ? { cache: 'no-store' } : undefined;
    let temporizadorNavegacion = null;
    if (esNavegacion) {
        // Causa 3 · si la red se cuelga, AbortController corta a los 8 s y el
        // catch de abajo cae al respaldo en caché en vez de esperar para siempre.
        const controlador = new AbortController();
        opciones.signal = controlador.signal;
        temporizadorNavegacion = setTimeout(function() { controlador.abort(); }, TIMEOUT_NAVEGACION_MS);
    }
    evento.respondWith(
        fetch(peticion, opciones).then(function(respuesta) {
            if (temporizadorNavegacion) clearTimeout(temporizadorNavegacion);
            if (respuesta && respuesta.ok && sePuedeCachear) {
                const copia = respuesta.clone();
                caches.open(CACHE).then(function(cache) {
                    cache.put(peticion, copia).catch(function() {});
                });
            }
            return respuesta;
        }).catch(function() {
            if (temporizadorNavegacion) clearTimeout(temporizadorNavegacion);
            return caches.match(peticion).then(function(cacheada) {
                if (cacheada) return cacheada;
                if (peticion.mode === 'navigate') {
                    // Fallback honesto: solo las rutas del shell tienen respaldo;
                    // el resto (incluido admin si faltara) ve "Sin conexión",
                    // nunca la landing por error.
                    if (respaldoOffline) {
                        return caches.match(respaldoOffline).then(function(shell) {
                            return shell || paginaSinConexion();
                        });
                    }
                    return paginaSinConexion();
                }
                return Response.error();
            });
        })
    );
});
