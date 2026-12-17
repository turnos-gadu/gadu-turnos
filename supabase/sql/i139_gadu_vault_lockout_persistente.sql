-- ============================================================================
-- GADU TURNOS · I139 · Bóveda: persistir intentos fallidos y bloqueo
--
-- Problema (F-01):
--   i128 hacía UPDATE de failed_attempts/locked_until y luego `raise exception`
--   en la misma sentencia. PostgreSQL revierte la escritura al propagar la
--   excepción, así que el contador y el lock de 15 min nunca persistían.
--
-- Solución:
--   Devolver JSON estructurado en los resultados esperados de PIN/bloqueo.
--   Las únicas excepciones que quedan son errores previos a escribir:
--   sesión, permisos, formato o bóveda inexistente.
--
-- Contrato de vault_desbloquear_pin:
--   éxito        → { ok:true, expira_en }
--   PIN incorrecto → { ok:false, motivo:'pin_invalido', intentos_restantes }
--   bloqueada     → { ok:false, motivo:'vault_bloqueada', bloqueada_hasta }
--
-- Idempotente: CREATE OR REPLACE + mismos grants; no modifica tablas.
-- ============================================================================

begin;

create or replace function public.vault_desbloquear_pin(p_salon_id uuid, p_pin text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_uid      uuid := auth.uid();
    v_session  text := nullif(auth.jwt() ->> 'session_id', '');
    v_cfg      record;
    v_intentos integer;
    v_expira   timestamptz;
    v_bloqueada_hasta timestamptz;
begin
    if v_uid is null or v_session is null then
        raise exception 'sin_sesion';
    end if;
    if not public.es_owner(p_salon_id) then
        raise exception 'sin_permisos';
    end if;
    if p_pin is null or p_pin !~ '^[0-9]{4}$' then
        raise exception 'pin_invalido_formato';
    end if;

    select * into v_cfg
      from public.vault_finanzas_config c
     where c.user_id = v_uid and c.salon_id = p_salon_id
     for update;

    if not found then
        raise exception 'vault_no_configurada';
    end if;

    if v_cfg.locked_until is not null and v_cfg.locked_until > now() then
        return jsonb_build_object(
            'ok', false,
            'motivo', 'vault_bloqueada',
            'bloqueada_hasta', v_cfg.locked_until,
            'intentos_restantes', 0
        );
    end if;

    if extensions.crypt(p_pin, v_cfg.pin_hash) <> v_cfg.pin_hash then
        v_intentos := coalesce(v_cfg.failed_attempts, 0) + 1;
        if v_intentos >= 5 then
            v_bloqueada_hasta := now() + interval '15 minutes';
            update public.vault_finanzas_config
               set failed_attempts = 0,
                   locked_until = v_bloqueada_hasta,
                   updated_at = now()
             where user_id = v_uid and salon_id = p_salon_id;
            return jsonb_build_object(
                'ok', false,
                'motivo', 'vault_bloqueada',
                'bloqueada_hasta', v_bloqueada_hasta,
                'intentos_restantes', 0
            );
        else
            update public.vault_finanzas_config
               set failed_attempts = v_intentos,
                   updated_at = now()
             where user_id = v_uid and salon_id = p_salon_id;
            return jsonb_build_object(
                'ok', false,
                'motivo', 'pin_invalido',
                'intentos_restantes', greatest(0, 5 - v_intentos)
            );
        end if;
    end if;

    update public.vault_finanzas_config
       set failed_attempts = 0,
           locked_until = null,
           updated_at = now()
     where user_id = v_uid and salon_id = p_salon_id;

    v_expira := now() + interval '5 minutes';

    insert into public.vault_finanzas_sessions
        (user_id, salon_id, auth_session_id, expires_at)
    values
        (v_uid, p_salon_id, v_session, v_expira)
    on conflict (user_id, salon_id, auth_session_id)
    do update set expires_at = excluded.expires_at;

    return jsonb_build_object('ok', true, 'expira_en', v_expira);
end $$;

comment on function public.vault_desbloquear_pin(uuid, text) is
    'GADU Turnos I128/I139: valida PIN; devuelve JSON. 5 fallos bloquean 15 min persistiendo el contador/lock; sesión 5 min atada al session_id.';

revoke all on function public.vault_desbloquear_pin(uuid, text) from public, anon;
grant execute on function public.vault_desbloquear_pin(uuid, text) to authenticated;

notify pgrst, 'reload schema';

commit;
