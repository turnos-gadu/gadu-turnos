-- ============================================================================
-- GADU TURNOS · I163 · Programación del vencimiento automático de señas
-- ============================================================================
-- Depende de I153 (public.gadu_expirar_senas_vencidas(integer)).
--
-- Qué hace:
--   · verifica que exista la función de barrido de I153;
--   · si pg_cron está habilitada, (re)programa el job "gadu-expirar-senas"
--     cada 10 minutos;
--   · si pg_cron NO está habilitada, NO falla: deja un NOTICE y documenta el
--     fallback (UI + scheduler externo);
--   · NO hace backfill ni toca filas de solicitudes_reserva. Las solicitudes
--     viejas con sena_vence_en NULL siguen sin vencimiento automático.
--
-- Idempotente: se puede ejecutar de nuevo; reemplaza el job si ya existe.
-- Ejecutar a mano en SQL Editor cuando se apruebe (no hay SQL remoto automático).
-- ============================================================================

begin;

do $$
begin
    if to_regprocedure('public.gadu_expirar_senas_vencidas(integer)') is null then
        raise exception 'Falta i153: no existe public.gadu_expirar_senas_vencidas(integer)';
    end if;
end $$;

do $$
begin
    if exists (select 1 from pg_extension where extname = 'pg_cron') then
        if exists (select 1 from cron.job where jobname = 'gadu-expirar-senas') then
            perform cron.unschedule('gadu-expirar-senas');
        end if;

        perform cron.schedule(
            'gadu-expirar-senas',
            '*/10 * * * *',
            'select public.gadu_expirar_senas_vencidas();'
        );
        raise notice 'I163: job gadu-expirar-senas programado cada 10 minutos';
    else
        raise notice 'I163: pg_cron no esta habilitada. El barrido global no quedo programado; usar el fallback documentado.';
    end if;
end $$;

commit;

-- ============================================================================
-- FALLBACK SI pg_cron NO ESTÁ DISPONIBLE EN EL PLAN/ENTORNO
-- ============================================================================
-- 1) Fallback actual en la app (ya existe en index.html):
--    al cargar Solicitudes, un miembro autenticado llama
--       public.gadu_expirar_senas_vencidas_salon(p_salon_id, 50)
--    (solo limpia su salón; no es un barrido global ni corre sin que
--     alguien abra la app).
-- 2) Fallback programado externo (recomendado si no hay pg_cron):
--    ejecutar cada 5–10 minutos desde un scheduler (Supabase Scheduled Edge
--    Function, Vercel Cron o runner) una llamada con service_role a:
--       select public.gadu_expirar_senas_vencidas();
--    El secreto service_role debe quedar SOLO en el scheduler/servidor.
-- 3) Fallback manual:
--       select public.gadu_expirar_senas_vencidas();
--
-- VERIFICACIÓN (solo lectura, después de ejecutar):
--   select extname from pg_extension where extname = 'pg_cron';
--   select jobid, jobname, schedule, command, active
--     from cron.job where jobname = 'gadu-expirar-senas';
--   -- El barrido es idempotente: solo toma estado='pendiente',
--   -- sena_estado='pendiente' y sena_vence_en <= now().
--   -- No hay backfill de sena_vence_en en esta migración.
-- ============================================================================
