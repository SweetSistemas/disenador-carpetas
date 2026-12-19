-- Diseñador de Carpetas · Cambio 9: temáticas
-- Pegar en Supabase > SQL Editor > New query y pulsar Run. Se ejecuta UNA sola vez.
--
-- Qué hace:
-- 1. Crea las temáticas. Cada propuesta pertenece a una temática (y su ranking y comparación son dentro de ella).
-- 2. Crea la temática «General» y mete en ella todas las propuestas que ya existen.
-- 3. Cualquiera crea temáticas; solo quien la creó (o el admin) la renombra o la elimina.
--    Al eliminar una temática, sus propuestas no se pierden: pasan a «General». «General» no se puede eliminar.

begin;

create table public.tematicas (
  id         uuid primary key default gen_random_uuid(),
  nombre     text not null check (char_length(trim(nombre)) between 1 and 80),
  usuario_id uuid references public.usuarios(id) on delete set null,
  general    boolean not null default false,
  creada_en  timestamptz not null default now()
);
create unique index tematicas_nombre_unico on public.tematicas (lower(trim(nombre)));
create unique index tematicas_una_general on public.tematicas (general) where general;

revoke all on public.tematicas from anon, authenticated;
alter table public.tematicas enable row level security;
grant select on public.tematicas to anon, authenticated;
create policy "ver tematicas" on public.tematicas for select to anon, authenticated using (true);

insert into public.tematicas (nombre, usuario_id, general)
values ('General', (select id from public.usuarios where es_admin order by creado_en limit 1), true);

alter table public.propuestas add column tematica_id uuid references public.tematicas(id);
update public.propuestas set tematica_id = (select id from public.tematicas where general);
alter table public.propuestas alter column tematica_id set not null;

-- Temática válida o, si no se indica, «General»
create function public._tematica_o_general(p_tematica_id uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare t uuid;
begin
  if p_tematica_id is null then select id into t from public.tematicas where general; return t; end if;
  select id into t from public.tematicas where id = p_tematica_id;
  if not found then raise exception 'Esa temática ya no existe.'; end if;
  return t;
end $$;

-- Guardar propuesta ahora con temática (crear: p_id nulo). Sustituye a la versión del cambio 3.
drop function public.guardar_propuesta(uuid, uuid, text, text, jsonb, uuid);
create function public.guardar_propuesta(p_token uuid, p_id uuid, p_titulo text, p_explicacion text, p_estructura jsonb, p_basada_en uuid, p_tematica_id uuid)
returns uuid
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; p public.propuestas; nuevo_id uuid;
begin
  if jsonb_typeof(p_estructura) is distinct from 'array' then raise exception 'Estructura no válida.'; end if;
  if p_id is null then
    u := public._usuario_de(p_token);
    insert into public.propuestas (usuario_id, titulo, explicacion, estructura, basada_en, tematica_id)
    values (u.id, trim(p_titulo), coalesce(trim(p_explicacion), ''), p_estructura, p_basada_en, public._tematica_o_general(p_tematica_id))
    returning id into nuevo_id;
    return nuevo_id;
  end if;
  p := public._propuesta_editable(p_token, p_id);
  update public.propuestas
     set titulo = trim(p_titulo), explicacion = coalesce(trim(p_explicacion), ''), estructura = p_estructura,
         tematica_id = case when p_tematica_id is null then tematica_id else public._tematica_o_general(p_tematica_id) end
   where id = p_id;
  return p_id;
end $$;

create function public.crear_tematica(p_token uuid, p_nombre text) returns uuid
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; nuevo uuid;
begin
  u := public._usuario_de(p_token);
  if trim(coalesce(p_nombre, '')) = '' then raise exception 'Escribe un nombre para la temática.'; end if;
  if exists (select 1 from public.tematicas where lower(trim(nombre)) = lower(trim(p_nombre))) then
    raise exception 'Ya hay una temática con ese nombre.';
  end if;
  insert into public.tematicas (nombre, usuario_id) values (trim(p_nombre), u.id) returning id into nuevo;
  return nuevo;
end $$;

create function public._tematica_editable(p_token uuid, p_id uuid) returns public.tematicas
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; t public.tematicas;
begin
  u := public._usuario_de(p_token);
  select * into t from public.tematicas where id = p_id for update;
  if not found then raise exception 'Esa temática ya no existe.'; end if;
  if t.usuario_id is distinct from u.id and not u.es_admin then raise exception 'Solo quien creó la temática puede cambiarla.'; end if;
  return t;
end $$;

create function public.renombrar_tematica(p_token uuid, p_id uuid, p_nombre text) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tematicas;
begin
  t := public._tematica_editable(p_token, p_id);
  if trim(coalesce(p_nombre, '')) = '' then raise exception 'Escribe un nombre para la temática.'; end if;
  if exists (select 1 from public.tematicas where lower(trim(nombre)) = lower(trim(p_nombre)) and id <> p_id) then
    raise exception 'Ya hay una temática con ese nombre.';
  end if;
  update public.tematicas set nombre = trim(p_nombre) where id = p_id;
end $$;

-- Elimina la temática; sus propuestas pasan a «General»
create function public.eliminar_tematica(p_token uuid, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare t public.tematicas;
begin
  t := public._tematica_editable(p_token, p_id);
  if t.general then raise exception 'La temática «General» no se puede eliminar.'; end if;
  update public.propuestas set tematica_id = (select id from public.tematicas where general) where tematica_id = p_id;
  delete from public.tematicas where id = p_id;
end $$;

grant execute on function
  public.guardar_propuesta(uuid, uuid, text, text, jsonb, uuid, uuid), public.crear_tematica(uuid, text),
  public.renombrar_tematica(uuid, uuid, text), public.eliminar_tematica(uuid, uuid)
to anon, authenticated;

commit;
