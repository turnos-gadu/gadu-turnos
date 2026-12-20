-- ============================================================================
-- GADU TURNOS · I156 · Soporte: horarios publicados atómicamente
--
-- P0-2: el dominio `horarios` de soporte_aplicar_accion deja de tocar
-- `profesional_horarios` directamente y delega en el helper interno
-- `public._soporte_publicar_horarios`, que en la misma transacción:
--   1) actualiza `profesional_horarios` del miembro;
--   2) marca `miembros_salon.horarios_legacy = false` y
--      `horario_publicado_en = now()` para que el turnero público lo ofrezca.
--
-- El helper no tiene grants a public/anon/authenticated: solo se invoca
-- desde `soporte_aplicar_accion` (ejecutado por service_role dentro de una
-- sesión de soporte vigente con scope write_acotado).
--
-- No edita migraciones anteriores. Idempotente: CREATE OR REPLACE.
-- ============================================================================

begin;

-- Pre-check: requiere i130/i131 aplicadas.
do $$
begin
    if to_regprocedure('public.soporte_aplicar_accion(uuid, text, text, jsonb)') is null then
        raise exception 'Falta i131: no existe public.soporte_aplicar_accion(uuid, text, text, jsonb)';
    end if;
end $$;

create or replace function public._soporte_publicar_horarios(
    p_salon_id uuid,
    p_miembro_id uuid,
    p_horarios jsonb
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_miembro_ok boolean := false;
begin
    -- Solo un miembro activo del mismo salón.
    select coalesce(m.activo, true)
      into v_miembro_ok
      from public.miembros_salon m
     where m.id = p_miembro_id and m.salon_id = p_salon_id;

    if not v_miembro_ok then
        raise exception 'miembro_invalido';
    end if;

    update public.profesional_horarios
       set activo = false
     where salon_id = p_salon_id and miembro_id = p_miembro_id;

    insert into public.profesional_horarios
        (salon_id, miembro_id, dia_semana, hora_inicio, hora_fin, activo)
    select p_salon_id, p_miembro_id, x.dia_semana, x.hora_inicio, x.hora_fin, coalesce(x.activo, true)
      from jsonb_to_recordset(p_horarios) as x(dia_semana int, hora_inicio time, hora_fin time, activo boolean)
     where x.dia_semana between 0 and 6
       and x.hora_fin > x.hora_inicio
    on conflict (salon_id, miembro_id, dia_semana, hora_inicio, hora_fin)
    do update set activo = excluded.activo;

    update public.miembros_salon
       set horarios_legacy = false,
           horario_publicado_en = now()
     where id = p_miembro_id;
end $$;

comment on function public._soporte_publicar_horarios(uuid, uuid, jsonb) is
    'GADU Turnos I156: publica horarios de un miembro dentro de una sesión de soporte acotada. Sin grants a público.';

-- Función interna: no accesible desde la app ni desde anónimos/authenticated.
revoke all on function public._soporte_publicar_horarios(uuid, uuid, jsonb) from public, anon, authenticated;

-- Redefinición de soporte_aplicar_accion: rama `horarios` usa el helper y
-- publica en la misma transacción. Resto del cuerpo idéntico a i131.
create or replace function public.soporte_aplicar_accion(
    p_session_id uuid,
    p_token_hash text,
    p_dominio    text,
    p_datos      jsonb default '{}'::jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_s         record;
    v_dominio   text := lower(btrim(coalesce(p_dominio, '')));
    v_datos     jsonb := coalesce(p_datos, '{}'::jsonb);
    v_resumen   jsonb := '{}'::jsonb;
    v_miembro   uuid;
    v_turno     bigint;
    v_status    text;
    v_count     integer := 0;
begin
    if auth.role() <> 'service_role' then raise exception 'sin_permisos'; end if;

    select * into v_s
      from public.support_sessions
     where id = p_session_id
       and token_hash = p_token_hash
     for update;

    if not found then
        return jsonb_build_object('ok', false, 'error', 'sesion_invalida');
    end if;

    if v_s.closed_at is not null
       or v_s.revoked_at is not null
       or v_s.expires_at <= now() then
        insert into public.support_events
            (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
        values
            (v_s.salon_id, v_s.admin_id, 'superadmin', 'accion_bloqueada', v_s.request_id,
             jsonb_build_object('session_id', v_s.id, 'dominio', v_dominio, 'motivo', 'sesion_invalida'));
        return jsonb_build_object('ok', false, 'error', 'sesion_invalida');
    end if;

    if v_s.scope <> 'write_acotado' then
        insert into public.support_events
            (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
        values
            (v_s.salon_id, v_s.admin_id, 'superadmin', 'accion_bloqueada', v_s.request_id,
             jsonb_build_object('session_id', v_s.id, 'dominio', v_dominio, 'motivo', 'solo_lectura'));
        insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
        values (v_s.admin_id, v_s.salon_id, 'soporte_accion_bloqueada',
                jsonb_build_object('session_id', v_s.id, 'dominio', v_dominio, 'motivo', 'solo_lectura'));
        return jsonb_build_object('ok', false, 'error', 'solo_lectura');
    end if;

    if v_dominio not in ('perfil', 'horarios', 'reservas') then
        insert into public.support_events
            (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
        values
            (v_s.salon_id, v_s.admin_id, 'superadmin', 'accion_bloqueada', v_s.request_id,
             jsonb_build_object('session_id', v_s.id, 'dominio', left(v_dominio, 60), 'motivo', 'dominio_no_permitido'));
        insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
        values (v_s.admin_id, v_s.salon_id, 'soporte_accion_bloqueada',
                jsonb_build_object('session_id', v_s.id, 'dominio', v_dominio, 'motivo', 'dominio_no_permitido'));
        return jsonb_build_object('ok', false, 'error', 'dominio_no_permitido');
    end if;

    if jsonb_typeof(v_datos) is distinct from 'object' then
        return jsonb_build_object('ok', false, 'error', 'datos_invalidos');
    end if;

    begin
        if v_dominio = 'perfil' then
            if exists (
                select 1 from jsonb_object_keys(v_datos) k
                 where k not in ('nombre', 'telefono_contacto', 'instagram', 'descripcion', 'direccion', 'bio', 'rubro')
            ) then
                raise exception 'campo_no_permitido';
            end if;
            if not exists (select 1 from jsonb_object_keys(v_datos)) then
                raise exception 'datos_vacios';
            end if;

            update public.salones
               set nombre = case when v_datos ? 'nombre' then nullif(btrim(v_datos->>'nombre'), '') else nombre end,
                   telefono_contacto = case when v_datos ? 'telefono_contacto' then nullif(btrim(v_datos->>'telefono_contacto'), '') else telefono_contacto end,
                   instagram = case when v_datos ? 'instagram' then nullif(btrim(v_datos->>'instagram'), '') else instagram end,
                   descripcion = case when v_datos ? 'descripcion' then nullif(btrim(v_datos->>'descripcion'), '') else descripcion end,
                   direccion = case when v_datos ? 'direccion' then nullif(btrim(v_datos->>'direccion'), '') else direccion end,
                   bio = case when v_datos ? 'bio' then nullif(btrim(v_datos->>'bio'), '') else bio end,
                   rubro = case when v_datos ? 'rubro' then nullif(btrim(v_datos->>'rubro'), '') else rubro end
             where id = v_s.salon_id;

            v_resumen := jsonb_build_object('campos', (select count(*) from jsonb_object_keys(v_datos)));

        elsif v_dominio = 'horarios' then
            if exists (
                select 1 from jsonb_object_keys(v_datos) k
                 where k not in ('miembro_id', 'horarios')
            ) then
                raise exception 'campo_no_permitido';
            end if;
            if not (v_datos ? 'miembro_id') or jsonb_typeof(v_datos->'horarios') is distinct from 'array' then
                raise exception 'datos_invalidos';
            end if;
            if jsonb_array_length(v_datos->'horarios') > 50 then
                raise exception 'demasiados_horarios';
            end if;

            v_miembro := (v_datos->>'miembro_id')::uuid;
            if not exists (
                select 1 from public.miembros_salon m
                 where m.id = v_miembro and m.salon_id = v_s.salon_id and coalesce(m.activo, true)
            ) then
                raise exception 'miembro_invalido';
            end if;

            if exists (
                select 1
                  from jsonb_array_elements(v_datos->'horarios') x,
                       jsonb_object_keys(x) k
                 where k not in ('dia_semana', 'hora_inicio', 'hora_fin', 'activo')
            ) then
                raise exception 'campo_no_permitido';
            end if;
            if exists (
                select 1
                  from jsonb_to_recordset(v_datos->'horarios')
                       as a(dia_semana int, hora_inicio time, hora_fin time, activo boolean)
                 where a.dia_semana not between 0 and 6
                    or a.hora_inicio is null
                    or a.hora_fin is null
                    or a.hora_fin <= a.hora_inicio
            ) then
                raise exception 'horario_invalido';
            end if;
            if exists (
                select 1
                  from jsonb_to_recordset(v_datos->'horarios')
                       as a(dia_semana int, hora_inicio time, hora_fin time, activo boolean)
                  join jsonb_to_recordset(v_datos->'horarios')
                       as b(dia_semana int, hora_inicio time, hora_fin time, activo boolean)
                    on a.dia_semana = b.dia_semana
                 where coalesce(a.activo, true)
                   and coalesce(b.activo, true)
                   and a.hora_inicio < b.hora_fin
                   and b.hora_inicio < a.hora_fin
                   and (a.hora_inicio <> b.hora_inicio or a.hora_fin <> b.hora_fin)
            ) then
                raise exception 'horario_solapado';
            end if;

            -- Publica horarios y los hace visibles en el turnero en la misma transacción.
            perform public._soporte_publicar_horarios(v_s.salon_id, v_miembro, v_datos->'horarios');

            v_resumen := jsonb_build_object('miembro_id', v_miembro,
                                            'tramos', jsonb_array_length(v_datos->'horarios'));

        else -- reservas
            if exists (
                select 1 from jsonb_object_keys(v_datos) k
                 where k not in ('turno_id', 'status')
            ) then
                raise exception 'campo_no_permitido';
            end if;
            if not (v_datos ? 'turno_id') or not (v_datos ? 'status') then
                raise exception 'datos_invalidos';
            end if;

            v_turno := (v_datos->>'turno_id')::bigint;
            v_status := lower(btrim(v_datos->>'status'));
            if v_status not in ('confirmado', 'cancelado', 'confirmed', 'cancelled', 'pending', 'pendiente') then
                raise exception 'estado_no_permitido';
            end if;

            update public.turnos
               set status = v_status
             where id = v_turno
               and salon_id = v_s.salon_id
               and lower(status) not in ('completed', 'realizado');
            get diagnostics v_count = row_count;
            if v_count = 0 then raise exception 'reserva_no_existe'; end if;

            v_resumen := jsonb_build_object('turno_id', v_turno, 'status', v_status);
        end if;

        insert into public.support_events
            (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
        values
            (v_s.salon_id, v_s.admin_id, 'superadmin', 'accion_' || v_dominio, v_s.request_id,
             jsonb_build_object('session_id', v_s.id, 'dominio', v_dominio, 'resumen', v_resumen));

        insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
        values (v_s.admin_id, v_s.salon_id, 'soporte_accion_' || v_dominio,
                jsonb_build_object('session_id', v_s.id, 'dominio', v_dominio, 'resumen', v_resumen));

        insert into public.notificaciones (salon_id, admin_id, titulo, mensaje)
        values (
            v_s.salon_id, null, 'Cambio de soporte registrado',
            left('Soporte actualizó ' || v_dominio || ' en modo cambios acotados. Sin acceso a balance.', 500)
        );

        return jsonb_build_object('ok', true, 'dominio', v_dominio, 'resumen', v_resumen);
    exception
        when others then
            insert into public.support_events
                (salon_id, actor_id, actor_rol, accion, support_request_id, detalle)
            values
                (v_s.salon_id, v_s.admin_id, 'superadmin', 'accion_bloqueada', v_s.request_id,
                 jsonb_build_object('session_id', v_s.id, 'dominio', v_dominio,
                                    'motivo', 'datos_invalidos'));
            insert into public.auditoria_admin (admin_id, salon_id, accion, detalle)
            values (v_s.admin_id, v_s.salon_id, 'soporte_accion_bloqueada',
                    jsonb_build_object('session_id', v_s.id, 'dominio', v_dominio,
                                       'motivo', 'datos_invalidos'));
            return jsonb_build_object('ok', false, 'error', 'datos_invalidos');
    end;
end $$;

revoke all on function public.soporte_aplicar_accion(uuid, text, text, jsonb) from public, anon, authenticated;
grant execute on function public.soporte_aplicar_accion(uuid, text, text, jsonb) to service_role;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- Como superadmin/owner con una sesión de soporte vigente (write_acotado):
--   select public.soporte_aplicar_accion(session_id, token_hash, 'horarios',
--       jsonb_build_object('miembro_id', '<miembro>', 'horarios', jsonb_build_array(...)));
--   -- Luego el turnero público debe ofrecer esos horarios.
-- _soporte_publicar_horarios no debe tener grants a public/anon/authenticated.
-- ============================================================================
