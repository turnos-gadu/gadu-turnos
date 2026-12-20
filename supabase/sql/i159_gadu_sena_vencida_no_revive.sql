-- ============================================================================
-- I159: Seña vencida no revive — impide que solicitudes con seña expirada
--       seanConsideradas vigentes en contadores ni puedan marcarse como recibida.
-- ============================================================================

-- ============================================================================
-- i159: gadu_marcar_sena — ahora rechaza si la seña ya venció.
--    Firma idéntica: (p_solicitud_id bigint, p_estado text) → void
--    Grants idénticos: revoke all from public; grant execute to authenticated.
-- ============================================================================

create or replace function public.gadu_marcar_sena(
    p_solicitud_id bigint,
    p_estado text
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_solicitud record;
    v_es_owner boolean;
begin
    select * into v_solicitud
      from public.solicitudes_reserva
     where id = p_solicitud_id
     for update;

    if not found then
        raise exception 'solicitud_no_existe';
    end if;
    -- I159 · no revivir una solicitud cuya seña ya venció.
    if v_solicitud.sena_vence_en is not null
        and v_solicitud.sena_vence_en <= now() then
        raise exception 'sena_vencida';
    end if;
    -- I153 · no revivir una solicitud ya rechazada/aprobada (carrera con el barrido).
    if v_solicitud.estado <> 'pendiente' then
        raise exception 'solicitud_no_pendiente';
    end if;
    if p_estado not in ('pendiente', 'recibida', 'exenta', 'no_requiere') then
        raise exception 'estado_invalido';
    end if;

    v_es_owner := public.es_owner(v_solicitud.salon_id);

    if not v_es_owner then
        -- El staff solo puede confirmar que recibió la seña.
        if p_estado <> 'recibida' then
            raise exception 'sin_permisos';
        end if;

        if not exists (
            select 1 from public.miembros_salon m
             where m.salon_id = v_solicitud.salon_id
               and m.id = v_solicitud.profesional_id
               and m.user_id = auth.uid()
               and m.activo
        ) then
            raise exception 'sin_permisos';
        end if;
    end if;

    update public.solicitudes_reserva
       set sena_estado = p_estado,
           actualizado_en = now()
     where id = p_solicitud_id;
end $$;

revoke all on function public.gadu_marcar_sena(bigint, text) from public;
grant execute on function public.gadu_marcar_sena(bigint, text) to authenticated;

-- ============================================================================
-- i159: gadu_reserva_solicitud_v2 — ahora excluye señas vencidas de los
--       contadores de duplicidad y límite (3 por hora/por cliente/por día).
--    Firma idéntica: (uuid, uuid, text, text, date, time, bigint) → jsonb
--    Grants idénticos: ... to anon, authenticated.
-- ============================================================================

create or replace function public.gadu_reserva_solicitud_v2(
    p_salon_id          uuid,
    p_profesional_id    uuid,
    p_cliente_nombre    text,
    p_cliente_telefono  text,
    p_fecha             date,
    p_hora              time,
    p_servicio_id       bigint
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
    v_nombre text := btrim(coalesce(p_cliente_nombre, ''));
    v_tel text := public.gadu_normalizar_telefono(p_cliente_telefono);
    v_hoy date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
    v_ahora time := (now() at time zone 'America/Argentina/Buenos_Aires')::time;
    v_salon record;
    v_prof record;
    v_servicio record;
    v_disp jsonb;
    v_cantidad integer;
    v_id bigint;
    v_requiere_sena boolean := false;
    v_sena_monto integer := 0;
    v_sena_estado text := 'no_requiere';
    v_sena_vence_en timestamptz := null;
begin
    if v_nombre = '' or char_length(v_nombre) > 80 then
        raise exception 'nombre_invalido';
    end if;
    if char_length(v_tel) < 6 or char_length(v_tel) > 20 then
        raise exception 'telefono_invalido';
    end if;
    if p_fecha is null then
        raise exception 'fecha_invalida';
    end if;
    if p_hora is null then
        raise exception 'hora_invalida';
    end if;
    if p_fecha < v_hoy or (p_fecha = v_hoy and p_hora <= v_ahora) then
        raise exception 'hora_invalida';
    end if;

    select s.*
      into v_salon
      from public.salones s
     where s.id = p_salon_id
       and s.activo is true;

    if not found then
        raise exception 'salon_no_disponible';
    end if;

    if not exists (
        select 1
          from public.planes pl
         where pl.id = v_salon.plan_id
           and coalesce((pl.caracteristicas ->> 'reservas_link')::boolean, false)
    ) then
        raise exception 'reservas_no_habilitadas';
    end if;

    select m.id, m.user_id, m.rol
      into v_prof
      from public.miembros_salon m
     where m.salon_id = p_salon_id
       and m.activo
       and m.user_id is not null
       and (p_profesional_id is null or m.id = p_profesional_id)
       and (public.gadu_es_pro(p_salon_id) or m.rol = 'owner')
       and m.horario_publicado_en is not null
     order by case when m.rol = 'owner' then 0 else 1 end, m.creado_en
     limit 1;

    if not found then
        raise exception 'profesional_no_disponible';
    end if;

    -- Tomar lock profesional normalizado (misma clave que todas las otras rutas).
    perform pg_advisory_xact_lock(
        hashtextextended(
            (public._gadu_lock_profesional_key(p_salon_id,
                                               v_prof.user_id,
                                               p_fecha)::text)::bytea,
            0
        )
    );

    select v.*
      into v_servicio
      from public.servicios v
     where v.id = p_servicio_id
       and v.salon_id = p_salon_id;

    if not found then
        raise exception 'servicio_invalido';
    end if;

    v_disp := public.gadu_reserva_disponibilidad(
        p_salon_id,
        v_prof.id,
        p_servicio_id,
        p_fecha
    );

    if not exists (
        select 1
          from jsonb_array_elements(coalesce(v_disp -> 'slots', '[]'::jsonb)) s
         where s ->> 'hora' = to_char(p_hora, 'HH24:MI')
           and s ->> 'profesional_id' = v_prof.id::text
    ) then
        raise exception 'horario_no_disponible';
    end if;

    -- I159 · Excluir solicitudes pendientes con seña vencida de los contadores.
    -- Duplicidad: mismo salon+telefono+fecha+hora, estado='pendiente' Y sena_vence_en > now().
    select count(*)
      into v_cantidad
      from public.solicitudes_reserva sr
     where sr.salon_id = p_salon_id
       and sr.cliente_telefono = v_tel
       and sr.fecha = p_fecha
       and sr.hora = p_hora
       and sr.estado = 'pendiente'
       and (sr.sena_vence_en is null or sr.sena_vence_en > now());

    if v_cantidad > 0 then
        raise exception 'solicitud_duplicada';
    end if;

    -- Límite 3: mismas filtros + creado_en > now() - interval '24 hours'.
    select count(*)
      into v_cantidad
      from public.solicitudes_reserva sr
     where sr.salon_id = p_salon_id
       and sr.cliente_telefono = v_tel
       and sr.estado = 'pendiente'
       and sr.creado_en > now() - interval '24 hours'
       and (sr.sena_vence_en is null or sr.sena_vence_en > now());

    if v_cantidad >= 3 then
        raise exception 'demasiadas_solicitudes';
    end if;

    -- Seña efectiva: porcentaje redondeado al peso con tope en el
    -- precio del servicio, o monto fijo de fallback.
    v_sena_monto := public.gadu_sena_efectiva(p_salon_id, v_servicio.precio_base);
    v_requiere_sena := coalesce(v_salon.sena_online_activa, false) and v_sena_monto > 0;
    if not v_requiere_sena then
        v_sena_monto := 0;
    end if;
    v_sena_estado := case when v_requiere_sena then 'pendiente' else 'no_requiere' end;
    v_sena_vence_en := case
        when v_requiere_sena and coalesce(v_salon.sena_online_horas, 0) > 0
        then now() + make_interval(hours => v_salon.sena_online_horas)
        else null
    end;

    select count(*)
      into v_cantidad
      from public.solicitudes_reserva sr
     where sr.salon_id = p_salon_id
       and sr.cliente_telefono = v_tel
       and sr.fecha = p_fecha
       and sr.hora = p_hora
       and sr.estado = 'pendiente';

    if v_cantidad > 0 then
        raise exception 'solicitud_duplicada';
    end if;

    if v_cantidad >= 3 then
        raise exception 'demasiadas_solicitudes';
    end if;

    insert into public.solicitudes_reserva
        (salon_id, profesional_id, staff_user_id,
         cliente_nombre, cliente_telefono, fecha, hora,
         servicio_id, servicio_nombre, servicio_precio, servicio_duracion,
         requiere_sena, sena_monto, sena_estado, sena_vence_en, estado)
    values
        (p_salon_id, v_prof.id, v_prof.user_id,
         v_nombre, v_tel, p_fecha, p_hora,
         v_servicio.id, v_servicio.nombre, v_servicio.precio_base, v_servicio.duracion_minutos,
         v_requiere_sena, v_sena_monto, v_sena_estado, v_sena_vence_en, 'pendiente')
    returning id into v_id;

    return jsonb_build_object(
        'id', v_id,
        'estado', 'pendiente',
        'profesional_id', v_prof.id,
        'requiere_sena', v_requiere_sena,
        'sena_monto', v_sena_monto,
        'sena_estado', v_sena_estado,
        'sena_vence_en', v_sena_vence_en
    );
end $$;

comment on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) is
    'GADU Turnos I152: calcula sena_monto con gadu_sena_efectiva (porcentaje o monto fijo), guarda sena_vence_en y conserva el resto del contrato de I141. I159: se excluyen solicitudes con seña vencida de los contadores de duplicidad y límite.';

revoke all on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) from public, anon;
grant execute on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) to anon, authenticated;

-- ============================================================================
-- Cierre transaccional
-- ============================================================================

notify pgrst, 'reload schema';

commit;
