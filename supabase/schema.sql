-- =====================================================================
--  Distrito Pádel · Reservas de canchas
--  Correr entero en Supabase → SQL Editor (una sola vez).
--  Turnos de 1h30, 3 canchas, la cancha se asigna al azar entre las libres.
-- =====================================================================

create extension if not exists btree_gist with schema extensions;

-- ---------- Tablas ----------------------------------------------------

create table if not exists canchas (
  id      smallint primary key,
  nombre  text not null,
  activa  boolean not null default true
);

insert into canchas (id, nombre) values
  (1, 'Cancha 1'), (2, 'Cancha 2'), (3, 'Cancha 3')
on conflict (id) do nothing;

create table if not exists config (
  id                 int primary key default 1 check (id = 1),
  nombre             text not null default 'Distrito Pádel',
  whatsapp           text not null default '',            -- ej: 5493493123456
  duracion_min       int  not null default 90,
  horarios           time[] not null default array[
                       '08:00','09:30','11:00','12:30','14:00','15:30',
                       '17:00','18:30','20:00','21:30','23:00']::time[],
  dias_anticipacion  int  not null default 14,           -- hasta cuántos días adelante se puede reservar
  horas_cancelacion  int  not null default 3             -- hasta cuántas horas antes se puede cancelar
);

insert into config (id) values (1) on conflict (id) do nothing;

create table if not exists reservas (
  id         uuid primary key default gen_random_uuid(),
  codigo     text not null unique default upper(substr(md5(random()::text), 1, 6)),
  cancha_id  smallint not null references canchas(id),
  inicio     timestamptz not null,
  fin        timestamptz not null,
  nombre     text not null,
  celular    text not null,
  tipo       text not null default 'reserva' check (tipo in ('reserva', 'bloqueo')),
  estado     text not null default 'confirmada' check (estado in ('confirmada', 'cancelada')),
  creada_en  timestamptz not null default now(),
  check (fin > inicio),
  -- La base de datos misma impide que una cancha tenga dos turnos que se pisen,
  -- aunque dos personas reserven en el mismo segundo.
  constraint sin_superposicion exclude using gist (
    cancha_id with =,
    tstzrange(inicio, fin) with &&
  ) where (estado = 'confirmada')
);

create index if not exists reservas_inicio_idx  on reservas (inicio);
create index if not exists reservas_celular_idx on reservas (celular);

-- Usuarios del panel (se cargan a mano, ver README)
create table if not exists admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);

create or replace function es_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from admins where user_id = auth.uid());
$$;

-- ---------- Seguridad (RLS) -------------------------------------------
-- El público NO puede leer la tabla reservas (nombres y celulares):
-- solo usa las funciones de abajo. El panel lee todo si el usuario es admin.

alter table canchas  enable row level security;
alter table config   enable row level security;
alter table reservas enable row level security;
alter table admins   enable row level security;

drop policy if exists canchas_leer   on canchas;
drop policy if exists canchas_admin  on canchas;
drop policy if exists config_leer    on config;
drop policy if exists config_admin   on config;
drop policy if exists reservas_admin on reservas;
drop policy if exists admins_yo      on admins;

create policy canchas_leer   on canchas  for select using (true);
create policy canchas_admin  on canchas  for update using (es_admin()) with check (es_admin());
create policy config_leer    on config   for select using (true);
create policy config_admin   on config   for update using (es_admin()) with check (es_admin());
create policy reservas_admin on reservas for all    using (es_admin()) with check (es_admin());
create policy admins_yo      on admins   for select using (user_id = auth.uid());

-- ---------- Funciones públicas ----------------------------------------

-- Cuántas canchas quedan libres en cada horario de un día
create or replace function disponibilidad(p_fecha date)
returns table (hora text, libres int)
language sql stable security definer set search_path = public as $$
  with cf as (select * from config where id = 1),
  slots as (
    select h,
           (p_fecha + h) at time zone 'America/Argentina/Buenos_Aires' as ini
    from cf, unnest(cf.horarios) as h
  )
  select to_char(s.h, 'HH24:MI'),
         (select count(*) from canchas c
           where c.activa
             and not exists (
               select 1 from reservas r
               where r.cancha_id = c.id and r.estado = 'confirmada'
                 and tstzrange(r.inicio, r.fin) &&
                     tstzrange(s.ini, s.ini + make_interval(mins => (select duracion_min from cf)))
             ))::int
  from slots s
  order by s.h;
$$;

-- Reserva un turno y asigna una cancha libre al azar
create or replace function reservar(p_fecha date, p_hora text, p_nombre text, p_celular text)
returns table (codigo text, cancha_id smallint, cancha text, fecha text, hora text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare
  cf        config%rowtype;
  v_hora    time;
  v_ini     timestamptz;
  v_fin     timestamptz;
  v_cel     text := regexp_replace(coalesce(p_celular, ''), '\D', '', 'g');
  v_nom     text := trim(coalesce(p_nombre, ''));
  v_cancha  smallint;
  v_codigo  text;
  intento   int;
begin
  select * into cf from config where id = 1;
  v_hora := p_hora::time;

  if not (v_hora = any (cf.horarios)) then
    raise exception 'Ese horario no existe';
  end if;
  if length(v_nom) < 2 then
    raise exception 'Poné tu nombre';
  end if;
  if length(v_cel) < 8 then
    raise exception 'El celular no es válido';
  end if;

  v_ini := (p_fecha + v_hora) at time zone 'America/Argentina/Buenos_Aires';
  v_fin := v_ini + make_interval(mins => cf.duracion_min);

  if v_ini <= now() then
    raise exception 'Ese horario ya pasó';
  end if;
  if p_fecha > (now() at time zone 'America/Argentina/Buenos_Aires')::date + cf.dias_anticipacion then
    raise exception 'Todavía no se puede reservar esa fecha';
  end if;
  if exists (select 1 from reservas r
             where r.celular = v_cel and r.inicio = v_ini and r.estado = 'confirmada') then
    raise exception 'Ya tenés una reserva en ese horario';
  end if;

  for intento in 1..5 loop
    select c.id into v_cancha
    from canchas c
    where c.activa
      and not exists (
        select 1 from reservas r
        where r.cancha_id = c.id and r.estado = 'confirmada'
          and tstzrange(r.inicio, r.fin) && tstzrange(v_ini, v_fin))
    order by random()
    limit 1;

    if v_cancha is null then
      raise exception 'No quedan canchas libres en ese horario';
    end if;

    begin
      insert into reservas (cancha_id, inicio, fin, nombre, celular)
      values (v_cancha, v_ini, v_fin, v_nom, v_cel)
      returning reservas.codigo into v_codigo;

      return query
        select v_codigo, c.id, c.nombre, to_char(p_fecha, 'YYYY-MM-DD'), to_char(v_hora, 'HH24:MI')
        from canchas c where c.id = v_cancha;
      return;
    exception
      -- otra persona tomó esa cancha justo antes (o se repitió el código): probamos de nuevo
      when exclusion_violation or unique_violation then
        v_cancha := null;
    end;
  end loop;

  raise exception 'No quedan canchas libres en ese horario';
end;
$$;

create or replace function norm_txt(t text) returns text
language sql immutable set search_path = public as $$
  select translate(lower(trim(coalesce(t, ''))), 'áéíóúüñàèìòù', 'aeiouunaeiou');
$$;

-- Cada palabra buscada tiene que coincidir con el comienzo de alguna palabra
-- del nombre guardado, en cualquier orden ("Korell Elías" encuentra "Elías Korell").
create or replace function nombre_coincide(guardado text, buscado text) returns boolean
language sql immutable set search_path = public as $$
  select length(norm_txt(buscado)) >= 2
     and not exists (
       select 1 from unnest(regexp_split_to_array(norm_txt(buscado), '\s+')) w
       where w <> ''
         and not exists (
           select 1 from unnest(regexp_split_to_array(norm_txt(guardado), '\s+')) n
           where n like w || '%'));
$$;

-- Próximas reservas de una persona (celular + nombre)
create or replace function mis_reservas(p_celular text, p_nombre text)
returns table (codigo text, cancha text, fecha text, hora text)
language sql stable security definer set search_path = public as $$
  select r.codigo, c.nombre,
         to_char(r.inicio at time zone 'America/Argentina/Buenos_Aires', 'YYYY-MM-DD'),
         to_char(r.inicio at time zone 'America/Argentina/Buenos_Aires', 'HH24:MI')
  from reservas r join canchas c on c.id = r.cancha_id
  where r.celular = regexp_replace(coalesce(p_celular, ''), '\D', '', 'g')
    and r.tipo = 'reserva'
    and r.estado = 'confirmada'
    and r.fin > now()
    and nombre_coincide(r.nombre, p_nombre)
  order by r.inicio;
$$;

-- Cancelar con código + celular, respetando las horas mínimas de aviso
create or replace function cancelar_reserva(p_codigo text, p_celular text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_ini timestamptz;
  v_hs  int;
begin
  select horas_cancelacion into v_hs from config where id = 1;
  select inicio into v_ini from reservas
  where codigo = upper(trim(p_codigo))
    and celular = regexp_replace(coalesce(p_celular, ''), '\D', '', 'g')
    and estado = 'confirmada';

  if v_ini is null then
    raise exception 'No encontramos esa reserva';
  end if;
  if v_ini - now() < make_interval(hours => v_hs) then
    raise exception 'Falta menos de % h: para cancelar escribinos por WhatsApp', v_hs;
  end if;

  update reservas set estado = 'cancelada' where codigo = upper(trim(p_codigo));
  return true;
end;
$$;

revoke execute on function disponibilidad(date), reservar(date, text, text, text),
  mis_reservas(text, text), cancelar_reserva(text, text) from public;
grant execute on function disponibilidad(date), reservar(date, text, text, text),
  mis_reservas(text, text), cancelar_reserva(text, text), es_admin() to anon, authenticated;

-- ---------- Alta automática de administradores --------------------------
-- Cualquier usuario creado con un mail de esta lista queda como admin del panel.
create table if not exists admins_permitidos (email text primary key);
alter table admins_permitidos enable row level security;
insert into admins_permitidos values ('distritoadmin@gmail.com') on conflict do nothing;

create or replace function public.alta_admin_automatica() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from admins_permitidos where email = lower(new.email)) then
    insert into admins (user_id) values (new.id) on conflict do nothing;
  end if;
  return new;
end;
$$;
revoke execute on function public.alta_admin_automatica() from public, anon, authenticated;

drop trigger if exists al_crear_usuario on auth.users;
create trigger al_crear_usuario after insert on auth.users
  for each row execute function public.alta_admin_automatica();
