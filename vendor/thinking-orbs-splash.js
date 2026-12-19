/* GADU Turnos · splash "thinking orb".
 * Uses the React-free engine entry of thinking-orbs 0.3.1
 * (MIT © Jakub Antalik, https://github.com/Jakubantalik/thinking-orbs).
 * Keeps the static CSS spinner as fallback if this module/canvas fails.
 */
import { resolvePreset, MODE_DRAWS } from './thinking-orbs/engine.es.js';

(function () {
  'use strict';

  var ORB_STATE = 'working';
  var ORB_SIZE = 64;

  function iniciar() {
    var pantalla = document.getElementById('pantalla-carga');
    var canvas = document.getElementById('orb-carga');
    var fallback = document.getElementById('carga-spinner');
    if (!pantalla || !canvas) return;
    if (typeof canvas.getContext !== 'function') return;

    var ctx;
    try { ctx = canvas.getContext('2d'); } catch (error) { ctx = null; }
    if (!ctx) return;

    var preset = resolvePreset(ORB_STATE, ORB_SIZE);
    var draw = MODE_DRAWS[preset.mode];
    if (typeof draw !== 'function') return;

    var dpr = Math.min(2, (typeof window.devicePixelRatio === 'number' && window.devicePixelRatio) || 1);
    canvas.width = Math.round(ORB_SIZE * dpr);
    canvas.height = Math.round(ORB_SIZE * dpr);

    var reduceMotion = window.matchMedia
      ? window.matchMedia('(prefers-reduced-motion: reduce)')
      : null;
    var raf = 0;
    var running = false;

    function esTemaOscuro() {
      // The splash is dark by default; data-theme="light" switches it to light.
      return document.documentElement.dataset.theme !== 'light';
    }

    function dibujar(t) {
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, ORB_SIZE, ORB_SIZE);
      draw(ctx, ORB_SIZE, t, esTemaOscuro(), preset.opts);
    }

    function pintar() {
      try {
        if (reduceMotion && reduceMotion.matches) {
          // Representative static frame (same rule as the React component).
          dibujar(0.6);
          return true;
        }
        dibujar((performance.now() / 1000) * preset.speed);
        return true;
      } catch (error) {
        return false;
      }
    }

    function start() {
      if (running || pantalla.classList.contains('oculto')) return;
      if (reduceMotion && reduceMotion.matches) return;
      running = true;
      var loop = function (now) {
        if (!running) return;
        try {
          dibujar((now / 1000) * preset.speed);
        } catch (error) {
          running = false;
          return;
        }
        raf = requestAnimationFrame(loop);
      };
      raf = requestAnimationFrame(loop);
    }

    function stop() {
      running = false;
      cancelAnimationFrame(raf);
      raf = 0;
    }

    // Pinta un primer cuadro antes de revelar el canvas; si falla, queda el spinner.
    if (!pintar()) return;
    canvas.classList.remove('oculto');
    if (fallback) fallback.classList.add('oculto');

    start();

    // No gastar frames cuando el telón ya no está visible.
    var obsPantalla = new MutationObserver(function () {
      if (pantalla.classList.contains('oculto')) stop();
      else start();
    });
    obsPantalla.observe(pantalla, { attributes: true, attributeFilter: ['class'] });

    // Seguir el tema claro/oscuro en vivo (data-theme en <html>).
    var obsTema = new MutationObserver(function () {
      if (!running) pintar();
    });
    obsTema.observe(document.documentElement, { attributes: true, attributeFilter: ['data-theme'] });

    document.addEventListener('visibilitychange', function () {
      if (document.hidden) stop();
      else start();
    });

    if (reduceMotion) {
      var onMotion = function (event) {
        if (event.matches) { stop(); pintar(); }
        else start();
      };
      if (typeof reduceMotion.addEventListener === 'function') {
        reduceMotion.addEventListener('change', onMotion);
      } else if (typeof reduceMotion.addListener === 'function') {
        reduceMotion.addListener(onMotion);
      }
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', iniciar, { once: true });
  } else {
    iniciar();
  }
})();
