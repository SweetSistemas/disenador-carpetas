-- Diseñador de Carpetas · Cambio 3: usuarios con PIN (sin correo) y administrador
-- Sustituye el acceso por email del cambio 2. Pegar en Supabase > SQL Editor > New query y pulsar Run. Se ejecuta UNA sola vez.
-- Conserva las propuestas existentes: pasan a ser del administrador (Alejandro Rodriguez).

begin;

create extension if not exists pgcrypto with schema extensions;

-- ========== Quitar lo del acceso por email ==========
drop policy if exists "ver propuestas"      on public.propuestas;
drop policy if exists "crear propuestas"    on public.propuestas;
drop policy if exists "editar propuestas"   on public.propuestas;
drop policy if exists "eliminar propuestas" on public.propuestas;
drop table if exists public.votos;
alter table public.propuestas drop constraint if exists propuestas_usuario_id_fkey;
alter table public.propuestas alter column usuario_id drop default;
drop table if exists public.perfiles cascade;
drop function if exists public.es_admin();

-- ========== Usuarios y sesiones ==========
create table public.usuarios (
  id                uuid primary key default gen_random_uuid(),
  nombre            text not null check (char_length(trim(nombre)) between 2 and 60),
  puesto            text not null check (char_length(trim(puesto)) between 2 and 60),
  establecimiento   text not null check (establecimiento in ('Sweet Rooms', 'Sweet Hoteles Valencia', 'Sweet Hoteles Denia')),
  pin_hash          text,            -- vacío = elegirá un PIN nuevo al entrar (alta del admin o PIN restablecido)
  es_admin          boolean not null default false,
  intentos_fallidos int not null default 0,
  bloqueado_hasta   timestamptz,
  creado_en         timestamptz not null default now()
);
create unique index usuarios_nombre_establecimiento on public.usuarios (lower(trim(nombre)), establecimiento);

create table public.sesiones (
  token      uuid primary key default gen_random_uuid(),
  usuario_id uuid not null references public.usuarios(id) on delete cascade,
  creada_en  timestamptz not null default now()
);

-- Administrador: elegirá su PIN la primera vez que entre
insert into public.usuarios (nombre, puesto, establecimiento, es_admin)
values ('Alejandro Rodriguez', 'Sistemas', 'Sweet Rooms', true);

-- Propuestas existentes -> del administrador
alter table public.propuestas disable trigger propuestas_fechas;
update public.propuestas set usuario_id = (select id from public.usuarios where es_admin limit 1) where usuario_id is null;
alter table public.propuestas enable trigger propuestas_fechas;
alter table public.propuestas alter column usuario_id set not null;
alter table public.propuestas add constraint propuestas_usuario_id_fkey foreign key (usuario_id) references public.usuarios(id) on delete cascade;

create table public.votos (
  propuesta_id uuid not null references public.propuestas(id) on delete cascade,
  usuario_id   uuid not null references public.usuarios(id) on delete cascade,
  creado_en    timestamptz not null default now(),
  primary key (propuesta_id, usuario_id)
);

-- ========== Permisos: la web solo LEE directamente; todo cambio pasa por funciones que comprueban el PIN/sesión ==========
revoke all on public.usuarios, public.sesiones, public.propuestas, public.votos from anon, authenticated;

alter table public.usuarios   enable row level security;
alter table public.sesiones   enable row level security;
alter table public.propuestas enable row level security;
alter table public.votos      enable row level security;

grant select (id, nombre, puesto, establecimiento, es_admin, creado_en) on public.usuarios to anon, authenticated;
create policy "ver usuarios" on public.usuarios for select to anon, authenticated using (true);

grant select on public.propuestas to anon, authenticated;
create policy "ver publicadas" on public.propuestas for select to anon, authenticated using (publicada);

grant select on public.votos to anon, authenticated;
create policy "ver votos" on public.votos for select to anon, authenticated using (true);

-- ========== Funciones internas ==========
create function public._usuario_de(p_token uuid) returns public.usuarios
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  select usu.* into u from public.sesiones s join public.usuarios usu on usu.id = s.usuario_id where s.token = p_token;
  if not found then raise exception 'Tu sesión ha caducado. Vuelve a entrar.'; end if;
  return u;
end $$;

create function public._propuesta_editable(p_token uuid, p_id uuid) returns public.propuestas
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; p public.propuestas;
begin
  u := public._usuario_de(p_token);
  select * into p from public.propuestas where id = p_id for update;
  if not found then raise exception 'La propuesta no existe.'; end if;
  if p.usuario_id <> u.id and not u.es_admin then raise exception 'Solo su autor puede modificar esta propuesta.'; end if;
  return p;
end $$;

create function public._json_usuario(u public.usuarios) returns json language sql immutable as $$
  select json_build_object('id', u.id, 'nombre', u.nombre, 'puesto', u.puesto, 'establecimiento', u.establecimiento, 'es_admin', u.es_admin)
$$;

revoke execute on function public._usuario_de(uuid), public._propuesta_editable(uuid, uuid), public._json_usuario(public.usuarios)
  from public, anon, authenticated;

-- ========== Funciones que usa la web ==========

-- Crear usuario y abrir sesión
create function public.crear_usuario(p_nombre text, p_puesto text, p_establecimiento text, p_pin text) returns json
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; t uuid;
begin
  if coalesce(p_pin, '') !~ '^[0-9]{4}$' then raise exception 'El PIN debe tener 4 cifras.'; end if;
  begin
    insert into public.usuarios (nombre, puesto, establecimiento, pin_hash)
    values (regexp_replace(trim(p_nombre), '\s+', ' ', 'g'), trim(p_puesto), p_establecimiento, extensions.crypt(p_pin, extensions.gen_salt('bf')))
    returning * into u;
  exception when unique_violation then
    raise exception 'Ya existe un usuario con ese nombre en ese establecimiento. Búscalo en la lista para entrar.';
  end;
  insert into public.sesiones (usuario_id) values (u.id) returning token into t;
  return json_build_object('token', t, 'usuario', public._json_usuario(u));
end $$;

-- Entrar con PIN. Sin PIN guardado (alta del admin o restablecido), el PIN escrito pasa a ser el suyo.
-- Devuelve {error} en lugar de lanzar excepción para que cuenten los intentos fallidos (5 fallos = 5 minutos bloqueado).
create function public.entrar(p_usuario_id uuid, p_pin text) returns json
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; t uuid; nuevo boolean := false;
begin
  select * into u from public.usuarios where id = p_usuario_id for update;
  if not found then return json_build_object('error', 'Usuario no encontrado.'); end if;
  if u.bloqueado_hasta is not null and u.bloqueado_hasta > now() then
    return json_build_object('error', 'Demasiados intentos fallidos. Espera 5 minutos y vuelve a probar.');
  end if;
  if coalesce(p_pin, '') !~ '^[0-9]{4}$' then return json_build_object('error', 'El PIN debe tener 4 cifras.'); end if;
  if u.pin_hash is null then
    update public.usuarios set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf')), intentos_fallidos = 0, bloqueado_hasta = null where id = u.id;
    nuevo := true;
  elsif extensions.crypt(p_pin, u.pin_hash) <> u.pin_hash then
    update public.usuarios
       set intentos_fallidos = case when u.intentos_fallidos + 1 >= 5 then 0 else u.intentos_fallidos + 1 end,
           bloqueado_hasta   = case when u.intentos_fallidos + 1 >= 5 then now() + interval '5 minutes' else null end
     where id = u.id;
    return json_build_object('error', 'PIN incorrecto.');
  else
    update public.usuarios set intentos_fallidos = 0, bloqueado_hasta = null where id = u.id;
  end if;
  insert into public.sesiones (usuario_id) values (u.id) returning token into t;
  return json_build_object('token', t, 'usuario', public._json_usuario(u), 'pin_nuevo', nuevo);
end $$;

create function public.yo(p_token uuid) returns json
language plpgsql security definer set search_path = public as $$
begin return public._json_usuario(public._usuario_de(p_token)); end $$;

create function public.salir(p_token uuid) returns void
language sql security definer set search_path = public as $$ delete from public.sesiones where token = p_token $$;

create function public.editar_perfil(p_token uuid, p_nombre text, p_puesto text, p_establecimiento text) returns json
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  begin
    update public.usuarios set nombre = regexp_replace(trim(p_nombre), '\s+', ' ', 'g'), puesto = trim(p_puesto), establecimiento = p_establecimiento
     where id = u.id returning * into u;
  exception when unique_violation then
    raise exception 'Ya existe otro usuario con ese nombre en ese establecimiento.';
  end;
  return public._json_usuario(u);
end $$;

create function public.cambiar_pin(p_token uuid, p_pin text) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  if coalesce(p_pin, '') !~ '^[0-9]{4}$' then raise exception 'El PIN debe tener 4 cifras.'; end if;
  update public.usuarios set pin_hash = extensions.crypt(p_pin, extensions.gen_salt('bf')) where id = u.id;
end $$;

-- Mis propuestas (borradores y publicadas)
create function public.mis_propuestas(p_token uuid) returns setof public.propuestas
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  return query select * from public.propuestas where usuario_id = u.id order by actualizada_en desc;
end $$;

-- Una propuesta: publicada, propia, o cualquiera si es admin
create function public.obtener_propuesta(p_token uuid, p_id uuid) returns setof public.propuestas
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  return query select * from public.propuestas p where p.id = p_id and (p.publicada or p.usuario_id = u.id or u.es_admin);
end $$;

-- Crear (p_id nulo) o modificar. Las fechas (publicada, editada...) las pone el trigger propuestas_fechas del cambio 2.
create function public.guardar_propuesta(p_token uuid, p_id uuid, p_titulo text, p_explicacion text, p_estructura jsonb, p_basada_en uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; p public.propuestas; nuevo_id uuid;
begin
  if jsonb_typeof(p_estructura) is distinct from 'array' then raise exception 'Estructura no válida.'; end if;
  if p_id is null then
    u := public._usuario_de(p_token);
    insert into public.propuestas (usuario_id, titulo, explicacion, estructura, basada_en)
    values (u.id, trim(p_titulo), coalesce(trim(p_explicacion), ''), p_estructura, p_basada_en)
    returning id into nuevo_id;
    return nuevo_id;
  end if;
  p := public._propuesta_editable(p_token, p_id);
  update public.propuestas set titulo = trim(p_titulo), explicacion = coalesce(trim(p_explicacion), ''), estructura = p_estructura where id = p_id;
  return p_id;
end $$;

create function public.publicar(p_token uuid, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare p public.propuestas;
begin
  p := public._propuesta_editable(p_token, p_id);
  update public.propuestas set publicada = true where id = p_id;
end $$;

create function public.despublicar(p_token uuid, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare p public.propuestas;
begin
  p := public._propuesta_editable(p_token, p_id);
  update public.propuestas set publicada = false where id = p_id;
end $$;

create function public.eliminar_propuesta(p_token uuid, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare p public.propuestas;
begin
  p := public._propuesta_editable(p_token, p_id);
  delete from public.propuestas where id = p_id;
end $$;

create function public.votar(p_token uuid, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  if not exists (select 1 from public.propuestas where id = p_id and publicada) then raise exception 'Solo se pueden votar propuestas publicadas.'; end if;
  insert into public.votos (propuesta_id, usuario_id) values (p_id, u.id) on conflict do nothing;
end $$;

create function public.quitar_voto(p_token uuid, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  delete from public.votos where propuesta_id = p_id and usuario_id = u.id;
end $$;

-- Admin: borrar el PIN de un usuario para que elija uno nuevo al entrar
create function public.restablecer_pin(p_token uuid, p_usuario_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  if not u.es_admin then raise exception 'Solo el administrador puede restablecer PIN.'; end if;
  update public.usuarios set pin_hash = null, intentos_fallidos = 0, bloqueado_hasta = null where id = p_usuario_id;
  delete from public.sesiones where usuario_id = p_usuario_id;
end $$;

-- Admin: ver qué usuarios tienen el PIN pendiente de elegir
create function public.usuarios_admin(p_token uuid) returns table (id uuid, nombre text, puesto text, establecimiento text, es_admin boolean, pin_pendiente boolean, bloqueado boolean, creado_en timestamptz)
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  if not u.es_admin then raise exception 'Solo para el administrador.'; end if;
  return query select x.id, x.nombre, x.puesto, x.establecimiento, x.es_admin, x.pin_hash is null, coalesce(x.bloqueado_hasta > now(), false), x.creado_en
                 from public.usuarios x order by x.establecimiento, x.nombre;
end $$;

grant execute on function
  public.crear_usuario(text, text, text, text), public.entrar(uuid, text), public.yo(uuid), public.salir(uuid),
  public.editar_perfil(uuid, text, text, text), public.cambiar_pin(uuid, text),
  public.mis_propuestas(uuid), public.obtener_propuesta(uuid, uuid), public.guardar_propuesta(uuid, uuid, text, text, jsonb, uuid),
  public.publicar(uuid, uuid), public.despublicar(uuid, uuid), public.eliminar_propuesta(uuid, uuid),
  public.votar(uuid, uuid), public.quitar_voto(uuid, uuid), public.restablecer_pin(uuid, uuid), public.usuarios_admin(uuid)
to anon, authenticated;

commit;
