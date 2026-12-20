-- ============================================================================
-- GADU TURNOS · I157 · Soporte: revocar sesión invalida la solicitud
--
-- P0-2 (alternativa A): al iniciar una sesión de soporte se rechaza si ya
-- existe una sesión previa de esa solicitud revocada (`revoked_at is not
-- null`). Así, tras que la dueña revoca una sesión con
-- `soporte_revocar_sesion`, no se puede abrir otra sobre la misma aprobación
-- hasta que la solicitud expire o sea revocada con `soporte_revocar`.
--
-- No edita i130/i132. Solo redefine `soporte_iniciar_sesion` con la cláusula
-- adicional. Mismos grants y firma.
-- ============================================================================

begin;

-- Pre-check: requiere i130 aplicada.
do $$
begin
    if to_regprocedure('public.soporte_iniciar_sesion(uuid, uuid, text)') is null then
        raise exception 'Falta i130: no existe public.soporte_iniciar_sesion(uuid, uuid, text)';
    end if;
end $$;

create or replace function public.soporte_iniciar_sesion(
    p_admin_id   uuid,
    p_request_id uuid,
    p_token_hash text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_r        record;
    v_id       uuid;
    v_expira   timestamptz := now() + interval '15 minutes';
    v_nombre   text;
begin
    if auth.role() <> 'service_role' then
        if not public.es_super_admin() or auth.uid() is distinct from p_admin_id then
            raise exception 'sin_permisos';
        end if;
    end if;
    if p_token_hash is null or char_length(p_token_hash) < 32 then
        raise exception 'token_invalido';
    end if;

    select r.*, s.nombre as salon_nombre
      into v_r
      from public.support_requests r
      join public.salones s on s.id = r.salon_id
     where r.id = p_request_id
       and r.estado = 'aprobada'
       and r.expires_at > now()
       and r.scope in ('read', 'write_acotado')
       -- I157: si la dueña ya revocó una sesión de esta solicitud, no se abre otra.
       and not exists (
           select 1
             from public.support_sessions ss
            where ss.request_id = p_request_id
              and ss.revoked_at is not null
       )
     for update;

    if not found then raise exception 'solicitud_no_vigente'; end if;

    -- Una sola sesión activa por solicitud.
    update public.support_sessions
       set closed_at = now()
     where request_id = p_request_id and closed_at is null;

    insert into public.support_sessions
        (request_id, salon_id, admin_id, motivo, scope, token_hash, expires_at)
    values
        (p_request_id, v_r.salon_id, p_admin_id, v_r.motivo, v_r.scope, p_token_hash, v_expira)
    returning id into v_id;

    insert into public.support_events
        (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
    values
        (v_r.salon_id, p_admin_id, 'superadmin', 'sesion_iniciada', p_request_id,
         jsonb_build_object('session_id', v_id, 'scope', v_r.scope, 'expira_en', v_expira));

    insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
    values (
        v_r.salon_id, null, 'Soporte ingresó al salón',
        left('Motivo: ' || v_r.motivo || ' · Alcance: ' ||
             case when v_r.scope = 'write_acotado' then 'cambios acotados' else 'solo lectura' end ||
             ' · Vence en 15 minutos. Sin acceso a balance.', 500)
    );

    insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
    values (p_admin_id, v_r.salon_id, 'soporte_sesion_iniciada',
            jsonb_build_object('session_id', v_id, 'request_id', p_request_id,
                               'scope', v_r.scope, 'expira_en', v_expira));

    return jsonb_build_object(
        'ok', true, 'session_id', v_id, 'salon_id', v_r.salon_id,
        'salon', v_r.salon_nombre, 'scope', v_r.scope,
        'motivo', v_r.motivo, 'expira_en', v_expira
    );
end $$;

revoke all on function public.soporte_iniciar_sesion(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.soporte_iniciar_sesion(uuid, uuid, text) to service_role;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- Con una solicitud aprobada y una sesión previa revocada:
--   select public.soporte_iniciar_sesion('<admin>', '<request>', '<hash>');
--   -- debe fallar con 'solicitud_no_vigente'.
-- ============================================================================
