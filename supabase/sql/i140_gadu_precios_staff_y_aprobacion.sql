-- ============================================================================
-- GADU TURNOS · I140 · P0 precios confiables y aprobación por empleada
--
-- F-02:
--   solicitud_aprobar ahora completa precio_lista y precio_tipo='lista'
--   (y descuento_puntos=0) al insertar el turno. Antes precio_lista quedaba
--   en su default 0 y el guard i101 rechazaba al staff que aprobaba un
--   servicio con precio > 0.
--
-- F-03:
--   El guard de precios ya no confía en price/precio_lista/descuento_puntos
--   aportados por staff en inserciones directas:
--     · precio_lista debe ser el del catálogo actual o el snapshot de una
--       solicitud pendiente que se está aprobando;
--     · inserciones de staff exigen tipo lista, descuento 0 y price=list price;
--     · cambios de descuento de staff exigen un canje neto respaldado por
--       movimientos_puntos (se conserva el canje legítimo y el reverso por
--       cancelación); no se puede inventar ni re-aplicar un descuento.
--   Owner/admin conservan el override. No se modifica i101 ni i136.
--
-- Idempotente: CREATE OR REPLACE + recrear trigger. begin/commit + notify.
-- ============================================================================

begin;

create or replace function public.trg_turno_precio_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $i101_guard$
declare
    c_cerrados constant text[] := array['completed', 'realizado', 'cancelled', 'cancelado'];

    v_admin    boolean;
    v_es_owner boolean;
    v_es_staff boolean := false;
    v_precio_catalogo numeric := 0;
    v_refund   boolean := false;
begin
    v_admin := public.es_super_admin()
            or coalesce(auth.jwt() ->> 'role', '') = 'service_role'
            or session_user in ('postgres', 'supabase_admin');

    v_es_owner := public.es_owner(new.salon_id);
    v_es_staff := not v_admin and not v_es_owner and exists (
        select 1
          from public.miembros_salon m
         where m.user_id = auth.uid()
           and m.salon_id = new.salon_id
           and m.rol = 'staff'
           and coalesce(m.activo, true)
    );

    -- ══════════════════════════════════════════════════════════════════════
    -- ALTA
    -- ══════════════════════════════════════════════════════════════════════
    if tg_op = 'INSERT' then

        if new.precio_tipo is null then
            new.precio_tipo := 'lista';
        end if;

        -- snapshot: si el llamador no manda precio_lista, se deduce
        if new.precio_lista is null then
            new.precio_lista := greatest(
                coalesce(new.price, 0) + coalesce(new.descuento_puntos, 0), 0);
        end if;

        -- motivo obligatorio para "ajuste"
        if new.precio_tipo = 'ajuste'
           and coalesce(btrim(new.precio_motivo), '') = '' then
            raise exception 'motivo_requerido_para_ajuste';
        end if;

        -- Staff: precio y descuentos no son confiables si llegan del cliente.
        if v_es_staff then
            select coalesce(v.precio_base, 0) into v_precio_catalogo
              from public.servicios v
             where v.id = new.servicio_id
               and v.salon_id = new.salon_id;
            if not found then
                raise exception 'servicio_invalido';
            end if;

            -- Se acepta el precio de catálogo o el snapshot de una solicitud
            -- pendiente que se está aprobando (mismo salón/servicio/fecha/hora).
            if new.precio_lista is distinct from v_precio_catalogo
               and not exists (
                   select 1
                     from public.solicitudes_reserva s
                    where s.salon_id = new.salon_id
                      and s.servicio_id = new.servicio_id
                      and s.fecha = new.appointment_date
                      and s.hora = new.appointment_time
                      and s.estado = 'pendiente'
                      and coalesce(s.servicio_precio, 0) = coalesce(new.precio_lista, 0)
               ) then
                raise exception 'precio_solo_owner';
            end if;

            if new.precio_tipo <> 'lista'
               or coalesce(new.descuento_puntos, 0) <> 0
               or new.price <> coalesce(new.precio_lista, 0) then
                raise exception 'precio_solo_owner';
            end if;
        elsif not v_admin and not v_es_owner then
            if new.precio_tipo <> 'lista'
               or new.price <> coalesce(new.precio_lista, 0) - coalesce(new.descuento_puntos, 0) then
                raise exception 'precio_solo_owner';
            end if;
        end if;

        -- seña sobre el precio acordado (price es NETO de puntos, por eso se
        -- le suman los puntos canjeados para obtener el precio original)
        if coalesce(new.sena, 0) > coalesce(new.price, 0) + coalesce(new.descuento_puntos, 0) then
            raise exception 'sena_mayor_que_precio';
        end if;

        return new;
    end if;

    -- ══════════════════════════════════════════════════════════════════════
    -- EDICIÓN
    -- ══════════════════════════════════════════════════════════════════════

    -- precio_lista es snapshot: nadie salvo un admin lo mueve
    if new.precio_lista is distinct from old.precio_lista and not v_admin then
        new.precio_lista := old.precio_lista;
    end if;

    v_refund := coalesce(old.descuento_puntos, 0) > 0
                and coalesce(new.descuento_puntos, 0) = 0
                and new.price = coalesce(old.price, 0) + coalesce(old.descuento_puntos, 0);

    -- Staff no puede inventar ni re-aplicar un descuento por puntos:
    -- solo se acepta si el libro de movimientos tiene ese canje vigente.
    if v_es_staff
       and coalesce(new.descuento_puntos, 0) is distinct from coalesce(old.descuento_puntos, 0)
       and not v_refund
       and coalesce(new.descuento_puntos, 0) <> (
           select coalesce(sum(case
                       when m.tipo = 'canjeado' then abs(m.monto)
                       when m.tipo = 'ajuste' and m.monto > 0 then -m.monto
                       else 0 end), 0)
             from public.movimientos_puntos m
            where m.turno_id = new.id
       ) then
        raise exception 'precio_solo_owner';
    end if;

    if new.price is distinct from old.price then

        -- Reverso de puntos al cancelar (trg_devolver_puntos_turno):
        --   price += descuento_puntos  y  descuento_puntos = 0
        -- Es la única edición de precio permitida sobre un turno cerrado.
        v_refund := coalesce(old.descuento_puntos, 0) > 0
                    and coalesce(new.descuento_puntos, 0) = 0
                    and new.price = coalesce(old.price, 0) + coalesce(old.descuento_puntos, 0);

        if not v_refund then

            -- 2 · bloqueo en turnos cerrados
            if lower(coalesce(old.status, '')) = any (c_cerrados) and not v_admin then
                raise exception 'turno_cerrado_no_editable';
            end if;

            if new.price < 0 then
                raise exception 'precio_invalido';
            end if;

            -- 4 · motivo obligatorio para "ajuste"
            if new.precio_tipo = 'ajuste'
               and coalesce(btrim(new.precio_motivo), '') = '' then
                raise exception 'motivo_requerido_para_ajuste';
            end if;

            -- 5 · staff: solo precio de lista
            if not v_admin and not v_es_owner then
                if new.precio_tipo <> 'lista'
                   or new.price <> coalesce(new.precio_lista, 0) - coalesce(new.descuento_puntos, 0) then
                    raise exception 'precio_solo_owner';
                end if;
            end if;

            -- clasificación automática: si quedó "lista" pero los números no
            -- dan un precio de lista puro, se marca como ajuste.
            if new.precio_tipo = 'lista'
               and new.price <> coalesce(new.precio_lista, 0) - coalesce(new.descuento_puntos, 0) then
                new.precio_tipo := 'ajuste';
            end if;

            -- 5b · trazabilidad
            new.precio_actualizado_por := auth.uid();
            new.precio_actualizado_en  := now();
        end if;
    end if;

    -- ══════════════════════════════════════════════════════════════════════
    -- INVARIANTES
    -- ══════════════════════════════════════════════════════════════════════

    -- 1 · seña sobre el precio acordado (price + puntos = precio original).
    --     Solo si cambió algo relevante, para no romper filas legacy.
    if (new.price        is distinct from old.price
        or new.sena      is distinct from old.sena)
       and coalesce(new.sena, 0) > coalesce(new.price, 0) + coalesce(new.descuento_puntos, 0) then
        raise exception 'sena_mayor_que_precio';
    end if;

    -- 3 · el canje ya otorgado no puede quedar por encima del tope del 30%
    if coalesce(new.descuento_puntos, 0) > 0
       and coalesce(new.descuento_puntos, 0)
           > floor((coalesce(new.price, 0) + coalesce(new.descuento_puntos, 0)) * 0.30) then
        raise exception 'canje_excede_tope_con_nuevo_precio';
    end if;

    return new;
end
$i101_guard$;

drop trigger if exists trg_turno_precio_guard on public.turnos;

create trigger trg_turno_precio_guard
before insert or update of price, precio_lista, precio_tipo, precio_motivo,
                            descuento_puntos, sena
on public.turnos
for each row
execute function public.trg_turno_precio_guard();

create or replace function public.solicitud_aprobar(p_id bigint)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare
    s             record;
    v_prof        record;
    v_cliente     bigint;
    v_cliente_user uuid;
    v_turno       bigint;
    v_staff       uuid;
    v_es_owner    boolean;
    v_hoy         date := (now() at time zone 'America/Argentina/Buenos_Aires')::date;
    v_ahora       time := (now() at time zone 'America/Argentina/Buenos_Aires')::time;
    v_duracion    integer;
    v_inicio      integer;
    v_fin         integer;
    v_sena        integer := 0;
    v_plan_pro    boolean := false;
    v_miembro     uuid;
    v_horario_ok  boolean := false;
begin
    select * into s
      from public.solicitudes_reserva
     where id = p_id
     for update;

    if not found then
        raise exception 'solicitud_no_existe';
    end if;
    if not public.es_miembro(s.salon_id) then
        raise exception 'sin_permisos';
    end if;
    if s.estado <> 'pendiente' then
        raise exception 'solicitud_no_pendiente';
    end if;
    if s.fecha < v_hoy or (s.fecha = v_hoy and s.hora <= v_ahora) then
        raise exception 'solicitud_vencida';
    end if;
    if coalesce(s.requiere_sena, false) and coalesce(s.sena_estado, 'no_requiere') = 'pendiente' then
        raise exception 'sena_pendiente';
    end if;

    v_es_owner := public.es_owner(s.salon_id);
    v_plan_pro := public.gadu_es_pro(s.salon_id);

    if s.profesional_id is not null then
        select m.id, m.user_id, m.rol
          into v_prof
          from public.miembros_salon m
         where m.id = s.profesional_id
           and m.salon_id = s.salon_id
           and m.activo
           and m.user_id is not null;

        if not found then
            raise exception 'profesional_no_disponible';
        end if;
        if not v_plan_pro and v_prof.rol <> 'owner' then
            raise exception 'plan_no_permite_profesional';
        end if;

        v_staff := v_prof.user_id;
        v_miembro := v_prof.id;
    else
        select m.id, m.user_id into v_miembro, v_staff
          from public.miembros_salon m
         where m.salon_id = s.salon_id
           and m.rol = 'owner'
           and m.activo
           and m.user_id is not null
         limit 1;

        if v_miembro is null then
            raise exception 'profesional_no_disponible';
        end if;
        if v_staff is null then
            v_staff := auth.uid();
        end if;
    end if;

    if not v_es_owner and v_staff is distinct from auth.uid() then
        raise exception 'sin_permisos';
    end if;

    perform pg_advisory_xact_lock(
        hashtextextended(
            s.salon_id::text || ':' || coalesce(v_staff::text, 'owner') || ':' || s.fecha::text,
            0
        )
    );

    -- Revalidar después del lock: la solicitud pudo cambiar.
    if not exists (
        select 1 from public.solicitudes_reserva sr
         where sr.id = p_id and sr.estado = 'pendiente'
    ) then
        raise exception 'solicitud_no_pendiente';
    end if;

    v_duracion := coalesce(nullif(s.servicio_duracion, 0), 60);
    if v_duracion < 1 then v_duracion := 60; end if;
    v_inicio := (extract(epoch from s.hora)::integer / 60);
    v_fin := v_inicio + v_duracion;

    -- P0 · revalidar que el día/hora siga dentro de un tramo vigente.
    -- No usamos gadu_reserva_disponibilidad porque la solicitud actual sigue
    -- pendiente y se excluiría a sí misma.
    select exists (
        select 1
          from public.profesional_horarios h
         where h.miembro_id = v_miembro
           and h.salon_id = s.salon_id
           and h.activo
           and h.dia_semana = extract(dow from s.fecha)::int
           and s.hora >= h.hora_inicio
           and (s.hora + make_interval(mins => v_duracion)) <= h.hora_fin
    ) into v_horario_ok;

    if not v_horario_ok then
        -- Compatibilidad explícita: solo un profesional sin NINGUNA fila y
        -- con horarios_legacy=true conserva el fallback 09–20.
        if not (
            exists (
                select 1 from public.miembros_salon m
                 where m.id = v_miembro
                   and m.salon_id = s.salon_id
                   and m.horarios_legacy
            )
            and not exists (
                select 1 from public.profesional_horarios h2
                 where h2.miembro_id = v_miembro
                   and h2.salon_id = s.salon_id
            )
            and s.hora >= time '09:00'
            and (s.hora + make_interval(mins => v_duracion)) <= time '20:00'
        ) then
            raise exception 'horario_no_disponible';
        end if;
    end if;

    if s.profesional_id is not null and exists (
        select 1
          from public.profesional_bloqueos bl
         where bl.miembro_id = s.profesional_id
           and bl.salon_id = s.salon_id
           and bl.activo
           and bl.fecha = s.fecha
           and v_inicio < (extract(epoch from bl.hora_fin)::integer / 60)
           and (extract(epoch from bl.hora_inicio)::integer / 60) < v_fin
    ) then
        raise exception 'horario_ocupado';
    end if;

    if exists (
        select 1
          from public.turnos t
          left join public.servicios v on v.id = t.servicio_id
         where t.salon_id = s.salon_id
           and t.appointment_date = s.fecha
           and t.status not in ('cancelled', 'cancelado')
           and (
                t.staff_user_id = v_staff
                or (v_es_owner and t.staff_user_id is null)
           )
           and (
                v_inicio < ((extract(epoch from t.appointment_time)::integer / 60)
                   + greatest(coalesce(nullif(v.duracion_minutos, 0), 60), 1))
           )
           and (
                ((extract(epoch from t.appointment_time)::integer / 60) < v_fin)
           )
    ) then
        raise exception 'horario_ocupado';
    end if;

    -- I116 · la ficha puede no tener cuenta (reserva anónima).
    select c.id, c.user_id
      into v_cliente, v_cliente_user
      from public.clientes c
     where c.salon_id = s.salon_id
       and public.gadu_normalizar_telefono(c.telefono)
           = public.gadu_normalizar_telefono(s.cliente_telefono)
     limit 1;

    if v_cliente is null then
        insert into public.clientes (salon_id, user_id, nombre, telefono, staff_user_id)
        values (s.salon_id, null, s.cliente_nombre, s.cliente_telefono, v_staff)
        returning id into v_cliente;
        v_cliente_user := null;
    end if;

    -- P0 · una ficha creada por la dueña pudo quedar con user_id = dueña/staff
    -- por el DEFAULT auth.uid(). Nunca asignamos ese ownership a la clienta.
    if v_cliente_user is not null and exists (
        select 1 from public.miembros_salon m
         where m.salon_id = s.salon_id
           and m.user_id = v_cliente_user
    ) then
        update public.clientes set user_id = null where id = v_cliente;
        v_cliente_user := null;
    end if;

    if coalesce(s.sena_estado, 'no_requiere') = 'recibida' then
        v_sena := coalesce(s.sena_monto, 0);
    end if;

    insert into public.turnos
        (salon_id, user_id, cliente_id, servicio_id, client_name, service_type,
         appointment_date, appointment_time, price, precio_lista, precio_tipo,
         descuento_puntos, sena, notes, status, staff_user_id)
    values
        (s.salon_id, v_cliente_user, v_cliente, s.servicio_id, s.cliente_nombre,
         coalesce(s.servicio_nombre, ''), s.fecha, s.hora,
         coalesce(s.servicio_precio, 0), coalesce(s.servicio_precio, 0), 'lista',
         0, v_sena,
         'Solicitud online · ' || s.cliente_telefono, 'confirmed', v_staff)
    returning id into v_turno;

    update public.solicitudes_reserva
       set estado = 'aprobada',
           turno_id = v_turno,
           staff_user_id = v_staff,
           actualizado_en = now()
     where id = p_id;

    return v_turno;
end $$;


revoke all on function public.solicitud_aprobar(bigint) from public;
grant execute on function public.solicitud_aprobar(bigint) to authenticated;

-- aprobar_solicitud sigue siendo el alias SQL que delega en solicitud_aprobar.
-- No se cambian permisos ni firmas de las RPCs de booking.

notify pgrst, 'reload schema';

commit;
