-- ============================================================================
-- GADU TURNOS · I132 · Soporte: revocación de solicitud en cascada
--
-- Requiere i129 (solicitudes/códigos), i130 (sesiones) e i131.
--
-- Corrige la coherencia:
--   · al revocar una solicitud, además de cerrar la solicitud se cierran y
--     revocan las support_sessions activas asociadas;
--   · cada sesión cerrada deja support_events, auditoría y aviso al admin;
--   · sigue exigiendo es_owner, SECURITY DEFINER, search_path = public;
--   · no incluye montos, balance, gastos, deudas ni pagos.
--
-- Se hace con create or replace: no modifica i129.
-- ============================================================================

begin;

create or replace function public.soporte_revocar(
    p_solicitud_id uuid default null,
    p_codigo_id    uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid       uuid := auth.uid();
    v_salon     uuid;
    v_sesion    record;
    v_cerradas  integer := 0;
begin
    if v_uid is null then raise exception 'sin_sesion'; end if;
    if p_solicitud_id is null and p_codigo_id is null then raise exception 'sin_recurso'; end if;

    if p_solicitud_id is not null then
        select salon_id into v_salon
          from public.support_requests
         where id = p_solicitud_id and requested_by = v_uid;
        if v_salon is null or not public.es_owner(v_salon) then
            raise exception 'sin_permisos';
        end if;

        update public.support_requests
           set estado = 'revocada', revoked_at = now()
         where id = p_solicitud_id and estado in ('pendiente', 'aprobada');

        insert into public.support_events
            (salon_id, actor_id, actor_rol, accion, support_request_id)
        values
            (v_salon, v_uid, 'owner', 'solicitud_revocada', p_solicitud_id);

        -- Cierre en cascada de las sesiones activas de esa solicitud.
        for v_sesion in
            select id, admin_id
              from public.support_sessions
             where request_id = p_solicitud_id
               and closed_at is null
             for update
        loop
            update public.support_sessions
               set closed_at = now(),
                   revoked_at = now(),
                   revoked_by = v_uid
             where id = v_sesion.id;

            insert into public.support_events
                (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
            values
                (v_salon, v_uid, 'owner', 'sesion_revocada_por_solicitud', p_solicitud_id,
                 jsonb_build_object('session_id', v_sesion.id));

            insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
            values (
                null, v_sesion.admin_id, 'Sesión de soporte revocada',
                left('La dueña revocó la solicitud de soporte y cerró la sesión activa. Sin acceso a balance.', 500)
            );

            v_cerradas := v_cerradas + 1;
        end loop;
    end if;

    if p_codigo_id is not null then
        select salon_id into v_salon from public.support_codes
         where id = p_codigo_id and owner_id = v_uid;
        if v_salon is null or not public.es_owner(v_salon) then
            raise exception 'sin_permisos';
        end if;
        update public.support_codes
           set revoked_at = now()
         where id = p_codigo_id and used_at is null and revoked_at is null;
        insert into public.support_events (salon_id, actor_id, actor_rol, accion, support_code_id)
        values (v_salon, v_uid, 'owner', 'codigo_revocado', p_codigo_id);
    end if;

    return jsonb_build_object('ok', true, 'sesiones_cerradas', v_cerradas);
end $$;

revoke all on function public.soporte_revocar(uuid, uuid) from public, anon;
grant execute on function public.soporte_revocar(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura)
-- ============================================================================
-- 1) La misma firma (uuid, uuid) de i129 fue reemplazada; no se tocaron
--    support_requests ni support_codes.
-- 2) support_sessions se cierra con closed_at/revoked_at/revoked_by.
-- 3) La función sigue siendo SECURITY DEFINER, search_path=public, solo
--    authenticated, y exige es_owner.
-- 4) No hay referencias a balance/gastos/deudas/pagos en notificaciones.
-- ============================================================================
