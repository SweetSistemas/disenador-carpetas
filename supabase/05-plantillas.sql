-- Diseñador de Carpetas · Cambio 5: plantillas personales de carpetas
-- Pegar en Supabase > SQL Editor > New query y pulsar Run. Se ejecuta UNA sola vez.

begin;

create table public.plantillas (
  id             uuid primary key default gen_random_uuid(),
  usuario_id     uuid not null references public.usuarios(id) on delete cascade,
  nombre         text not null check (char_length(trim(nombre)) between 1 and 80),
  estructura     jsonb not null check (jsonb_typeof(estructura) = 'array' and pg_column_size(estructura) < 200000),
  creada_en      timestamptz not null default now(),
  actualizada_en timestamptz not null default now()
);
create unique index plantillas_usuario_nombre on public.plantillas (usuario_id, lower(trim(nombre)));

-- Solo se accede a través de las funciones (cada uno ve únicamente las suyas)
revoke all on public.plantillas from anon, authenticated;
alter table public.plantillas enable row level security;

create function public.mis_plantillas(p_token uuid) returns setof public.plantillas
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  return query select * from public.plantillas where usuario_id = u.id order by lower(nombre);
end $$;

-- Crear (p_id nulo) o modificar una plantilla propia
create function public.guardar_plantilla(p_token uuid, p_id uuid, p_nombre text, p_estructura jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; nuevo_id uuid;
begin
  u := public._usuario_de(p_token);
  begin
    if p_id is null then
      insert into public.plantillas (usuario_id, nombre, estructura) values (u.id, trim(p_nombre), p_estructura) returning id into nuevo_id;
      return nuevo_id;
    end if;
    update public.plantillas set nombre = trim(p_nombre), estructura = coalesce(p_estructura, estructura), actualizada_en = now()
     where id = p_id and usuario_id = u.id;
    if not found then raise exception 'Plantilla no encontrada.'; end if;
    return p_id;
  exception when unique_violation then
    raise exception 'Ya tienes una plantilla con ese nombre.';
  end;
end $$;

create function public.eliminar_plantilla(p_token uuid, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  delete from public.plantillas where id = p_id and usuario_id = u.id;
end $$;

grant execute on function public.mis_plantillas(uuid), public.guardar_plantilla(uuid, uuid, text, jsonb), public.eliminar_plantilla(uuid, uuid)
  to anon, authenticated;

commit;
