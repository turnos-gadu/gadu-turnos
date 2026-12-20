-- ============================================================================
-- GADU TURNOS · I152 · Seña por porcentaje del servicio + vigencia configurable
--
-- Objetivo:
--   · Soportar seña como porcentaje del precio_base del servicio, con
--     redondeo en SQL al peso y tope en el precio del servicio.
--   · Mantener monto fijo como modo por defecto y como fallback cuando el
--     porcentaje es nulo/0 o el precio_base es <= 0.
--   · Conservar los snapshots enteros existentes (solicitudes_reserva.sena_monto
--     y turnos.sena) y las claves públicas actuales de las RPC.
--   · Preparar el vencimiento automático: horas de vigencia en el salón y
--     sena_vence_en (snapshot) en la solicitud. El barrido se implementa en
--     un tramo posterior.
--
-- No destructivo: ADD COLUMN IF NOT EXISTS + CREATE OR REPLACE.
-- Idempotente. Ejecutar a mano en SQL Editor cuando se apruebe el despliegue.
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1 · Configuración de seña: tipo, porcentaje y horas de vigencia
-- ----------------------------------------------------------------------------
alter table public.salones
    add column if not exists sena_online_tipo text not null default 'monto',
    add column if not exists sena_online_porcentaje numeric(5,2),
    add column if not exists sena_online_horas integer not null default 0;

do $$
begin
    if not exists (
        select 1 from pg_constraint
         where conrelid = 'public.salones'::regclass
           and conname = 'salones_sena_online_tipo_check'
    ) then
        alter table public.salones
            add constraint salones_sena_online_tipo_check
            check (sena_online_tipo in ('monto', 'porcentaje'));
    end if;

    if not exists (
        select 1 from pg_constraint
         where conrelid = 'public.salones'::regclass
           and conname = 'salones_sena_online_porcentaje_check'
    ) then
        alter table public.salones
            add constraint salones_sena_online_porcentaje_check
            check (sena_online_porcentaje is null
                   or (sena_online_porcentaje >= 0 and sena_online_porcentaje <= 100));
    end if;

    if not exists (
        select 1 from pg_constraint
         where conrelid = 'public.salones'::regclass
           and conname = 'salones_sena_online_horas_check'
    ) then
        alter table public.salones
            add constraint salones_sena_online_horas_check
            check (sena_online_horas >= 0 and sena_online_horas <= 168);
    end if;
end $$;

comment on column public.salones.sena_online_tipo is
    'GADU Turnos I152: forma de cálculo de la seña online: monto (fijo, default) o porcentaje del precio del servicio.';
comment on column public.salones.sena_online_porcentaje is
    'GADU Turnos I152: porcentaje 0..100 sobre servicios.precio_base cuando sena_online_tipo=porcentaje. Null/0 cae a monto fijo.';
comment on column public.salones.sena_online_horas is
    'GADU Turnos I152: horas de vigencia de una seña pendiente (0 = sin vencimiento automático).';

-- Snapshot del vencimiento de la seña de una solicitud (NULL = sin vencimiento).
alter table public.solicitudes_reserva
    add column if not exists sena_vence_en timestamptz;

comment on column public.solicitudes_reserva.sena_vence_en is
    'GADU Turnos I152: vencimiento absoluto de la seña pendiente, calculado al crear la solicitud (horas del salón). NULL = no vence automáticamente.';

create index if not exists solicitudes_sena_vence_idx
    on public.solicitudes_reserva (sena_vence_en)
    where estado = 'pendiente' and sena_estado = 'pendiente' and sena_vence_en is not null;

-- ----------------------------------------------------------------------------
-- 2 · Fuente única de la seña efectiva (monto en pesos)
--    Reglas aprobadas:
--      · Redondeo al peso en SQL: round(precio_base * porcentaje / 100.0)::integer
--      · Tope: least(precio_base, monto); nunca más que el precio.
--      · 100% permitido.
--      · Porcentaje nulo/0 o precio_base <= 0 => fallback a monto fijo.
--      · Inactiva => 0.
-- ----------------------------------------------------------------------------
create or replace function public.gadu_sena_efectiva(
    p_salon_id uuid,
    p_precio_base integer
)
returns integer
language sql
stable
security definer
set search_path = public
as $$
    select case
        when not coalesce(s.sena_online_activa, false) then 0
        when coalesce(s.sena_online_tipo, 'monto') = 'porcentaje'
             and coalesce(s.sena_online_porcentaje, 0) > 0
             and coalesce(p_precio_base, 0) > 0 then
            least(
                coalesce(p_precio_base, 0),
                greatest(0, round(coalesce(p_precio_base, 0) * s.sena_online_porcentaje / 100.0)::integer)
            )
        else
            least(
                greatest(coalesce(p_precio_base, 0), 0),
                greatest(coalesce(s.sena_online_monto, 0), 0)
            )
    end
    from public.salones s
    where s.id = p_salon_id;
$$;

comment on function public.gadu_sena_efectiva(uuid, integer) is
    'GADU Turnos I152: monto de seña en pesos para un salón y precio_base de servicio (porcentaje redondeado al peso con tope en el precio, o monto fijo de fallback).';

revoke all on function public.gadu_sena_efectiva(uuid, integer) from public;
grant execute on function public.gadu_sena_efectiva(uuid, integer) to anon, authenticated;

-- ----------------------------------------------------------------------------
-- 3 · Guardar configuración de seña v3 (v2 se conserva para clientes viejos)
-- ----------------------------------------------------------------------------
create or replace function public.gadu_guardar_sena_config_v3(
    p_salon_id uuid,
    p_activa boolean,
    p_monto integer,
    p_instrucciones text,
    p_tipo text default 'monto',
    p_porcentaje numeric default null,
    p_horas integer default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
    v_instrucciones text := nullif(btrim(coalesce(p_instrucciones, '')), '');
    v_tipo text := lower(btrim(coalesce(p_tipo, 'monto')));
    v_porcentaje numeric := null;
    v_horas integer := p_horas;
begin
    if not public.es_owner(p_salon_id) then
        raise exception 'sin_permisos';
    end if;
    if v_tipo not in ('monto', 'porcentaje') then
        raise exception 'tipo_sena_invalido';
    end if;
    if coalesce(p_monto, 0) < 0 then
        raise exception 'monto_invalido';
    end if;
    if p_porcentaje is not null then
        v_porcentaje := round(p_porcentaje::numeric, 2);
        if v_porcentaje < 0 or v_porcentaje > 100 then
            raise exception 'porcentaje_invalido';
        end if;
    end if;
    if v_horas is not null and (v_horas < 0 or v_horas > 168) then
        raise exception 'horas_invalidas';
    end if;
    if v_instrucciones is not null and char_length(v_instrucciones) > 500 then
        raise exception 'instrucciones_muy_largas';
    end if;

    update public.salones
       set sena_online_activa = coalesce(p_activa, false),
           sena_online_monto = coalesce(p_monto, 0),
           sena_online_instrucciones = v_instrucciones,
           sena_online_tipo = v_tipo,
           sena_online_porcentaje = v_porcentaje,
           sena_online_horas = coalesce(v_horas, sena_online_horas)
     where id = p_salon_id;
end $$;

comment on function public.gadu_guardar_sena_config_v3(uuid, boolean, integer, text, text, numeric, integer) is
    'GADU Turnos I152: seña v3 (tipo monto/porcentaje, porcentaje 0..100 y horas de vigencia 0..168; p_horas NULL conserva el valor actual). v2 queda intacta.';

revoke all on function public.gadu_guardar_sena_config_v3(uuid, boolean, integer, text, text, numeric, integer) from public;
grant execute on function public.gadu_guardar_sena_config_v3(uuid, boolean, integer, text, text, numeric, integer) to authenticated;

-- ----------------------------------------------------------------------------
-- 4 · gadu_reserva_salon: config nueva + sena_monto efectivo por servicio
--     Se conservan todas las claves existentes (requiere_sena, sena_monto,
--     sena_instrucciones, servicios[].precio, etc.).
-- ----------------------------------------------------------------------------
create or replace function public.gadu_reserva_salon(
    p_slug     text default null,
    p_salon_id uuid default null
)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
    select jsonb_build_object(
        'salon_id',       s.id,
        'slug',           s.slug,
        'nombre',         s.nombre,
        'rubro',          s.rubro,
        'bio',            coalesce(s.bio, s.descripcion, ''),
        'logo_url',       s.logo_url,
        'foto_portada_url', s.foto_portada_url,
        'instagram',      s.instagram,
        'direccion',      s.direccion,
        'telefono',       s.telefono_contacto,
        'tema',           case when public.gadu_es_pro(s.id)
                                then coalesce(nullif(s.landing_tema, ''), 'libreta')
                                else 'libreta'
                           end,
        'modo',           coalesce(nullif(s.landing_modo, ''), 'dia'),
        'multi_staff',    public.gadu_es_pro(s.id),
        'sena_tipo',      coalesce(nullif(s.sena_online_tipo, ''), 'monto'),
        'sena_porcentaje', s.sena_online_porcentaje,
        'sena_horas',     coalesce(s.sena_online_horas, 0),
        'requiere_sena',  coalesce(s.sena_online_activa, false) and (
            coalesce(s.sena_online_monto, 0) > 0
            or (coalesce(s.sena_online_tipo, 'monto') = 'porcentaje'
                and coalesce(s.sena_online_porcentaje, 0) > 0)
        ),
        'sena_monto',     coalesce(s.sena_online_monto, 0),
        'sena_instrucciones',
            case when coalesce(s.sena_online_activa, false) and (
                     coalesce(s.sena_online_monto, 0) > 0
                     or (coalesce(s.sena_online_tipo, 'monto') = 'porcentaje'
                         and coalesce(s.sena_online_porcentaje, 0) > 0)
                 )
                 then nullif(btrim(coalesce(s.sena_online_instrucciones, '')), '')
                 else null
            end,
        'reservas_habilitadas',
            coalesce((pl.caracteristicas ->> 'reservas_link')::boolean, false),
        'profesionales', coalesce((
            select jsonb_agg(jsonb_build_object(
                       'id', m.id,
                       'nombre', coalesce(nullif(m.nombre, ''), 'Profesional'),
                       'color', m.color_agenda,
                       'telefono', case when m.telefono_publico_visible then m.telefono_publico else null end,
                       'publicado', (m.horario_publicado_en is not null),
                       'servicios', coalesce((
                           select jsonb_agg(sp.servicio_id)
                             from public.servicio_profesionales sp
                            where sp.miembro_id = m.id
                              and sp.salon_id = s.id
                              and sp.activo
                       ), '[]'::jsonb)
                   ) order by case when m.rol = 'owner' then 0 else 1 end, m.creado_en)
              from public.miembros_salon m
             where m.salon_id = s.id
               and m.activo
               and m.user_id is not null
               and (public.gadu_es_pro(s.id) or m.rol = 'owner')
        ), '[]'::jsonb),
        'servicios', coalesce((
            select jsonb_agg(jsonb_build_object(
                       'id', v.id,
                       'nombre', v.nombre,
                       'precio', v.precio_base,
                       'duracion', v.duracion_minutos,
                       'sena_monto', public.gadu_sena_efectiva(s.id, v.precio_base)
                   ) order by v.nombre)
              from public.servicios v
             where v.salon_id = s.id
        ), '[]'::jsonb)
    )
    from public.salones s
    left join public.planes pl on pl.id = s.plan_id
    where s.activo is true
      and (
          (p_salon_id is not null and s.id = p_salon_id)
          or (p_slug is not null and s.slug = lower(btrim(p_slug)))
      )
    limit 1;
$$;

comment on function public.gadu_reserva_salon(text, uuid) is
    'GADU Turnos I152: agrega sena_tipo/sena_porcentaje/sena_horas y sena_monto efectivo por servicio; conserva requiere_sena, sena_monto fijo y sena_instrucciones y el resto de claves de I147.';

revoke all on function public.gadu_reserva_salon(text, uuid) from public, anon;
grant execute on function public.gadu_reserva_salon(text, uuid) to anon, authenticated;

-- ----------------------------------------------------------------------------
-- 5 · gadu_reserva_solicitud_v2: usa gadu_sena_efectiva y guarda snapshots
--     (monto y vencimiento). v3 sigue envolviendo a v2 sin cambios.
-- ----------------------------------------------------------------------------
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

    -- Serializa solicitudes y aprobaciones del mismo salon/profesional/fecha.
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

    -- I152 · Seña efectiva: porcentaje redondeado al peso con tope en el
    -- precio del servicio, o monto fijo de fallback. Queda como snapshot
    -- entero en sena_monto (mismo campo que usan aprobación y comprobantes).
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
    'GADU Turnos I152: calcula sena_monto con gadu_sena_efectiva (porcentaje o monto fijo), guarda sena_vence_en y conserva el resto del contrato de I141.';

revoke all on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) from public, anon;
grant execute on function public.gadu_reserva_solicitud_v2(uuid, uuid, text, text, date, time, bigint) to anon, authenticated;

notify pgrst, 'reload schema';

commit;

-- ============================================================================
-- VERIFICACIÓN (solo lectura, después del commit)
-- ============================================================================
-- 1) Columnas nuevas:
-- select column_name, data_type, column_default from information_schema.columns
--  where table_schema='public' and table_name in ('salones','solicitudes_reserva')
--    and column_name in ('sena_online_tipo','sena_online_porcentaje',
--                        'sena_online_horas','sena_vence_en');
-- 2) Funciones nuevas:
-- select proname, pg_get_function_identity_arguments(oid) from pg_proc
--  where pronamespace='public'::regnamespace
--    and proname in ('gadu_sena_efectiva','gadu_guardar_sena_config_v3');
-- 3) Ejemplos de cálculo (esperado: 30% de 12345 = 3704; 100% = 12345):
-- select public.gadu_sena_efectiva(<salon_id>, 12345);
-- 4) La config vieja sigue: gadu_guardar_sena_config_v2 no fue reemplazada
--    por esta migración; i114 sigue siendo su definición vigente.
