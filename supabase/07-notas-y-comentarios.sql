-- Diseñador de Carpetas · Cambio 7: notas del autor y comentarios con respuestas por carpeta
-- Pegar en Supabase > SQL Editor > New query y pulsar Run. Se ejecuta UNA sola vez.

begin;

-- ========== Utilidades sobre la estructura (jsonb) ==========
-- Lista de carpetas con su carpeta padre
create function public._carpetas(a jsonb) returns table (id text, padre text)
language sql immutable as $$
  with recursive t(id, padre, hijos) as (
    select e->>'id', null::text, e->'hijos' from jsonb_array_elements(coalesce(a, '[]'::jsonb)) e
    union all
    select h->>'id', t.id, h->'hijos' from t, jsonb_array_elements(coalesce(t.hijos, '[]'::jsonb)) h
  )
  select id, padre from t
$$;

-- La estructura sin notas (para saber si cambió algo más que las notas)
create function public._sin_notas(a jsonb) returns jsonb
language plpgsql immutable as $$
declare r jsonb := '[]'::jsonb; e jsonb;
begin
  for e in select x from jsonb_array_elements(coalesce(a, '[]'::jsonb)) x loop
    r := r || jsonb_build_array((e - 'descripcion') || jsonb_build_object('hijos', public._sin_notas(e->'hijos')));
  end loop;
  return r;
end $$;

-- Cambia la nota (descripcion) de una carpeta
create function public._poner_nota(a jsonb, p_carpeta text, p_texto text) returns jsonb
language plpgsql immutable as $$
declare r jsonb := '[]'::jsonb; e jsonb;
begin
  for e in select x from jsonb_array_elements(coalesce(a, '[]'::jsonb)) x loop
    if e->>'id' = p_carpeta then e := jsonb_set(e, '{descripcion}', to_jsonb(p_texto)); end if;
    if jsonb_typeof(e->'hijos') = 'array' then e := jsonb_set(e, '{hijos}', public._poner_nota(e->'hijos', p_carpeta, p_texto)); end if;
    r := r || jsonb_build_array(e);
  end loop;
  return r;
end $$;

-- Cambiar solo notas no marca la propuesta como "Editada"
create or replace function public.propuestas_fechas() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.creada_en := now();
    new.actualizada_en := now();
    new.editada_en := null;
    new.publicada_en := case when new.publicada then now() else null end;
    return new;
  end if;
  new.usuario_id := old.usuario_id;
  new.creada_en := old.creada_en;
  new.actualizada_en := now();
  new.publicada_en := old.publicada_en;
  new.editada_en := old.editada_en;
  if new.publicada and not old.publicada then
    if old.publicada_en is null then new.publicada_en := now(); else new.editada_en := now(); end if;
  elsif new.publicada and old.publicada and
        (public._sin_notas(new.estructura) is distinct from public._sin_notas(old.estructura)
         or new.titulo is distinct from old.titulo or new.explicacion is distinct from old.explicacion) then
    new.editada_en := now();
  end if;
  return new;
end $$;

-- ========== Comentarios ==========
create table public.comentarios (
  id           uuid primary key default gen_random_uuid(),
  propuesta_id uuid not null references public.propuestas(id) on delete cascade,
  carpeta_id   text check (carpeta_id is null or char_length(carpeta_id) between 1 and 64), -- nulo = la propuesta en general
  padre_id     uuid references public.comentarios(id) on delete cascade,                  -- nulo = comentario; si no, respuesta
  usuario_id   uuid not null references public.usuarios(id) on delete cascade,
  texto        text not null check (char_length(texto) between 1 and 2000),
  resuelto     boolean not null default false,
  creado_en    timestamptz not null default now(),
  editado_en   timestamptz
);
create index comentarios_propuesta on public.comentarios (propuesta_id);

-- Última vez que el autor miró su propuesta (para contar comentarios nuevos)
create table public.visitas (
  usuario_id   uuid not null references public.usuarios(id) on delete cascade,
  propuesta_id uuid not null references public.propuestas(id) on delete cascade,
  visto_en     timestamptz not null default now(),
  primary key (usuario_id, propuesta_id)
);

-- Todo se lee y se escribe con las funciones de abajo
revoke all on public.comentarios, public.visitas from anon, authenticated;
alter table public.comentarios enable row level security;
alter table public.visitas enable row level security;

-- Si al guardar desaparece una carpeta con comentarios, pasan a la carpeta de arriba que siga existiendo
create function public.comentarios_huerfanos() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record; destino text;
begin
  for r in select c.id, c.carpeta_id from public.comentarios c
           where c.propuesta_id = new.id and c.carpeta_id is not null
             and c.carpeta_id not in (select k.id from public._carpetas(new.estructura) k) loop
    destino := r.carpeta_id;
    loop
      select k.padre into destino from public._carpetas(old.estructura) k where k.id = destino;
      exit when destino is null or exists (select 1 from public._carpetas(new.estructura) k where k.id = destino);
    end loop;
    update public.comentarios set carpeta_id = destino where id = r.id;
  end loop;
  return new;
end $$;

create trigger comentarios_huerfanos after update of estructura on public.propuestas
for each row execute function public.comentarios_huerfanos();

-- Propuesta que el usuario puede ver: publicada, propia, o cualquiera si es admin
create function public._propuesta_visible(u public.usuarios, p_id uuid) returns public.propuestas
language plpgsql security definer set search_path = public as $$
declare p public.propuestas;
begin
  select * into p from public.propuestas where id = p_id;
  if not found or not (p.publicada or p.usuario_id = u.id or u.es_admin) then raise exception 'La propuesta no existe o no está publicada.'; end if;
  return p;
end $$;

create function public.comentarios_de(p_token uuid, p_propuesta_id uuid) returns setof public.comentarios
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; p public.propuestas;
begin
  u := public._usuario_de(p_token);
  p := public._propuesta_visible(u, p_propuesta_id);
  return query select * from public.comentarios where propuesta_id = p_propuesta_id order by creado_en;
end $$;

-- Nuevo comentario (p_padre_id nulo) o respuesta. Las respuestas a respuestas cuelgan del mismo hilo.
create function public.comentar(p_token uuid, p_propuesta_id uuid, p_carpeta_id text, p_padre_id uuid, p_texto text) returns public.comentarios
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; p public.propuestas; padre public.comentarios; c public.comentarios;
begin
  u := public._usuario_de(p_token);
  p := public._propuesta_visible(u, p_propuesta_id);
  if trim(coalesce(p_texto, '')) = '' then raise exception 'Escribe algo antes de enviar.'; end if;
  if p_padre_id is not null then
    select * into padre from public.comentarios where id = p_padre_id and propuesta_id = p_propuesta_id;
    if not found then raise exception 'Ese comentario ya no existe.'; end if;
    if padre.padre_id is not null then select * into padre from public.comentarios where id = padre.padre_id; end if;
    p_carpeta_id := padre.carpeta_id;
  end if;
  insert into public.comentarios (propuesta_id, carpeta_id, padre_id, usuario_id, texto)
  values (p_propuesta_id, p_carpeta_id, padre.id, u.id, trim(p_texto)) returning * into c;
  return c;
end $$;

create function public.editar_comentario(p_token uuid, p_id uuid, p_texto text) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; c public.comentarios;
begin
  u := public._usuario_de(p_token);
  select * into c from public.comentarios where id = p_id;
  if not found then raise exception 'Ese comentario ya no existe.'; end if;
  if c.usuario_id <> u.id and not u.es_admin then raise exception 'Solo puedes editar tus comentarios.'; end if;
  if trim(coalesce(p_texto, '')) = '' then raise exception 'El comentario no puede quedar vacío.'; end if;
  update public.comentarios set texto = trim(p_texto), editado_en = now() where id = p_id;
end $$;

create function public.eliminar_comentario(p_token uuid, p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; c public.comentarios;
begin
  u := public._usuario_de(p_token);
  select * into c from public.comentarios where id = p_id;
  if not found then return; end if;
  if c.usuario_id <> u.id and not u.es_admin then raise exception 'Solo puedes eliminar tus comentarios.'; end if;
  delete from public.comentarios where id = p_id;
end $$;

-- El autor de la propuesta (o el admin) marca un comentario como resuelto o lo reabre
create function public.resolver_comentario(p_token uuid, p_id uuid, p_resuelto boolean) returns void
language plpgsql security definer set search_path = public as $$
declare c public.comentarios; p public.propuestas;
begin
  select * into c from public.comentarios where id = p_id;
  if not found then raise exception 'Ese comentario ya no existe.'; end if;
  p := public._propuesta_editable(p_token, c.propuesta_id);
  update public.comentarios set resuelto = p_resuelto where id = coalesce(c.padre_id, c.id);
end $$;

-- Nota del autor en una carpeta, sin pasar por el editor
create function public.editar_nota(p_token uuid, p_propuesta_id uuid, p_carpeta_id text, p_texto text) returns void
language plpgsql security definer set search_path = public as $$
declare p public.propuestas;
begin
  p := public._propuesta_editable(p_token, p_propuesta_id);
  if char_length(coalesce(p_texto, '')) > 2000 then raise exception 'La nota es demasiado larga.'; end if;
  update public.propuestas set estructura = public._poner_nota(estructura, p_carpeta_id, trim(coalesce(p_texto, ''))) where id = p_propuesta_id;
end $$;

-- Comentarios de otros en mis propuestas: total y nuevos desde mi última visita
create function public.mis_comentarios(p_token uuid) returns table (propuesta_id uuid, total integer, nuevos integer)
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  return query
    select c.propuesta_id, count(*)::integer,
           count(*) filter (where v.visto_en is null or c.creado_en > v.visto_en)::integer
      from public.comentarios c
      join public.propuestas p on p.id = c.propuesta_id and p.usuario_id = u.id
      left join public.visitas v on v.propuesta_id = c.propuesta_id and v.usuario_id = u.id
     where c.usuario_id <> u.id
     group by c.propuesta_id;
end $$;

create function public.marcar_visto(p_token uuid, p_propuesta_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  insert into public.visitas (usuario_id, propuesta_id) values (u.id, p_propuesta_id)
  on conflict (usuario_id, propuesta_id) do update set visto_en = now();
end $$;

revoke execute on function public._propuesta_visible(public.usuarios, uuid), public.comentarios_huerfanos() from public, anon, authenticated;
grant execute on function
  public.comentarios_de(uuid, uuid), public.comentar(uuid, uuid, text, uuid, text), public.editar_comentario(uuid, uuid, text),
  public.eliminar_comentario(uuid, uuid), public.resolver_comentario(uuid, uuid, boolean), public.editar_nota(uuid, uuid, text, text),
  public.mis_comentarios(uuid), public.marcar_visto(uuid, uuid)
to anon, authenticated;

commit;
