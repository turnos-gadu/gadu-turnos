-- ============================================================================
-- GADU TURNOS Â· I135 Â· NormalizaciÃ³n de telÃ©fono en nuevos flujos
--
-- Â· gadu_reserva_solicitud_v2 guarda el telÃ©fono con gadu_normalizar_telefono
--   (Ãºltimos 10 dÃ­gitos, igual que el portal).
-- Â· solicitudes_reserva y clientes reciben un trigger de normalizaciÃ³n para
--   altas/ediciones futuras.
-- Â· NO se hace merge automÃ¡tico ni backfill destructivo de datos histÃ³ricos:
--   el preflight debe revisar duplicados antes de normalizar filas viejas.
-- Â· Solicitud/aprobaciÃ³n conservan el ownership de i124.
-- ============================================================================

begin;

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
     order by case when m.rol = 'owner' then 0 else 1 end, m.creado_en
     limit 1;

    if not found then
        raise exception 'profesional_no_disponible';
    end if;

    -- Serializa solicitudes y aprobaciones del mismo salÃ³n/profesional/fecha.
    perform pg_advisory_xact_lock(
        hashtextextended(
            p_salon_id::text || ':' || v_prof.user_id::text || ':' || p_fecha::text,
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

    v_requiere_sena := coalesce(v_salon.sena_online_activa, false)
        and coalesce(v_salon.sena_online_monto, 0) > 0;
    v_sena_monto := case when v_requiere_sena then coalesce(v_salon.sena_online_monto, 0) else 0 end;
    v_sena_estado := case when v_requiere_sena then 'pendiente' else 'no_requiere' end;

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

    select count(*)
      into v_cantidad
      from public.solicitudes_reserva sr
     where sr.salon_id = p_salon_id
       and sr.cliente_telefono = v_tel
       and sr.estado = 'pendiente'
       and sr.creado_en > now() - interval '24 hours';

    if v_cantidad >= 3 then
        raise exception 'demasiadas_solicitudes';
    end if;

    insert into public.solicitudes_reserva
        (salon_id, profesional_id, staff_user_id,
         cliente_nombre, cliente_telefono, fecha, hora,
         servicio_id, servicio_nombre, servicio_precio, servicio_duracion,
         requiere_sena, sena_monto, sena_estado, estado)
    values
        (p_salon_id, v_prof.id, v_prof.user_id,
         v_nombre, v_tel, p_fecha, p_hora,
         v_servicio.id, v_servicio.nombre, v_servicio.precio_base, v_servicio.duracion_minutos,
         v_requiere_sena, v_sena_monto, v_sena_estado, 'pendiente')
    returning id into v_id;

    return jsonb_build_object(
        'id', v_id,
        'estado', 'pendiente',
        'profesional_id', v_prof.id,
        'requiere_sena', v_requiere_sena,
        'sena_monto', v_sena_monto,
        'sena_estado', v_sena_estado
    );
end $$;


revoke all on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) from public;
grant execute on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) to anon, authenticated;

create or replace function public.gadu_normalizar_telefono_trigger()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
    if TG_TABLE_NAME = 'clientes' then
        if NEW.telefono is not null then
            NEW.telefono := public.gadu_normalizar_telefono(NEW.telefono);
        end if;
    elsif TG_TABLE_NAME = 'solicitudes_reserva' then
        if NEW.cliente_telefono is not null then
            NEW.cliente_telefono := public.gadu_normalizar_telefono(NEW.cliente_telefono);
        end if;
    end if;
    return NEW;
end $$;

revoke all on function public.gadu_normalizar_telefono_trigger() from public, anon, authenticated;

drop trigger if exists clientes_normaliza_telefono on public.clientes;
create trigger clientes_normaliza_telefono
before insert or update of telefono on public.clientes
for each row execute function public.gadu_normalizar_telefono_trigger();

drop trigger if exists solicitudes_normaliza_telefono on public.solicitudes_reserva;
create trigger solicitudes_normaliza_telefono
before insert or update of cliente_telefono on public.solicitudes_reserva
for each row execute function public.gadu_normalizar_telefono_trigger();

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- PREFLIGHT MANUAL (solo lectura; revisar antes de normalizar histÃ³ricos)
-- ============================================================================
-- select salon_id, regexp_replace(telefono,'\D','','g') as tel,
--        count(*) as fichas
--   from public.clientes
--  where nullif(btrim(telefono), '') is not null
--  group by 1,2 having count(*) > 1
--  order by 3 desc;
--
-- select salon_id, regexp_replace(cliente_telefono,'\D','','g') as tel,
--        count(*) as solicitudes
--   from public.solicitudes_reserva
--  where estado = 'pendiente'
--    and nullif(btrim(cliente_telefono), '') is not null
--  group by 1,2 having count(*) > 1;
-- ============================================================================
