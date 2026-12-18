-- Diseñador de Carpetas · Cambio 2: usuarios (acceso por email), borradores, publicar/despublicar y administrador
-- Pegar en Supabase > SQL Editor > New query y pulsar Run. Se ejecuta UNA sola vez.
-- Conserva las propuestas existentes (quedan "sin autor" hasta que se asignen al administrador). Los votos anteriores se borran.

begin;

-- ========== Perfiles (datos de cada usuario; la cuenta y el email los gestiona Supabase Auth) ==========
create table public.perfiles (
  id              uuid primary key references auth.users(id) on delete cascade,
  nombre          text not null check (char_length(trim(nombre)) between 2 and 60),
  puesto          text not null check (char_length(trim(puesto)) between 2 and 60),
  establecimiento text not null check (establecimiento in ('Sweet Rooms', 'Sweet Hoteles Valencia', 'Sweet Hoteles Denia')),
  es_admin        boolean not null default false,
  creado_en       timestamptz not null default now()
);

create function public.es_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select es_admin from public.perfiles where id = auth.uid()), false)
$$;

-- ========== Propuestas: pertenecen a un usuario y pueden ser borradores ==========
drop policy if exists "crear propuestas" on public.propuestas;
drop policy if exists "leer propuestas"  on public.propuestas;

alter table public.propuestas
  add column usuario_id     uuid references public.perfiles(id) on delete cascade,
  add column publicada      boolean not null default false,
  add column publicada_en   timestamptz,
  add column editada_en     timestamptz,
  add column actualizada_en timestamptz not null default now();

update public.propuestas set publicada = true, publicada_en = creada_en, actualizada_en = creada_en;
alter table public.propuestas drop column autor;
alter table public.propuestas alter column usuario_id set default auth.uid();

-- Fechas gestionadas por la base de datos (nadie puede falsearlas desde la web)
create function public.propuestas_fechas() returns trigger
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
        (new.estructura is distinct from old.estructura or new.titulo is distinct from old.titulo or new.explicacion is distinct from old.explicacion) then
    new.editada_en := now();
  end if;
  return new;
end $$;

create trigger propuestas_fechas before insert or update on public.propuestas
for each row execute function public.propuestas_fechas();

-- ========== Votos: ahora por usuario ==========
drop table public.votos;
create table public.votos (
  propuesta_id uuid not null references public.propuestas(id) on delete cascade,
  usuario_id   uuid not null default auth.uid() references public.perfiles(id) on delete cascade,
  creado_en    timestamptz not null default now(),
  primary key (propuesta_id, usuario_id)
);

-- ========== Permisos ==========
revoke all on public.perfiles, public.propuestas, public.votos from anon, authenticated;

alter table public.perfiles   enable row level security;
alter table public.propuestas enable row level security;
alter table public.votos      enable row level security;

-- Perfiles: todos ven nombres; cada uno crea y edita el suyo (pero no puede hacerse admin)
grant select on public.perfiles to anon, authenticated;
grant insert (id, nombre, puesto, establecimiento), update (nombre, puesto, establecimiento) on public.perfiles to authenticated;
create policy "ver perfiles"     on public.perfiles for select to anon, authenticated using (true);
create policy "crear mi perfil"  on public.perfiles for insert to authenticated with check (id = auth.uid());
create policy "editar mi perfil" on public.perfiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());

-- Propuestas: se ven las publicadas y las propias; solo el autor (o el admin) modifica o elimina
grant select on public.propuestas to anon, authenticated;
grant insert (titulo, explicacion, estructura, basada_en, publicada), update (titulo, explicacion, estructura, publicada), delete
  on public.propuestas to authenticated;
create policy "ver propuestas" on public.propuestas for select to anon, authenticated
  using (publicada or usuario_id = auth.uid() or public.es_admin());
create policy "crear propuestas" on public.propuestas for insert to authenticated
  with check (usuario_id = auth.uid());
create policy "editar propuestas" on public.propuestas for update to authenticated
  using (usuario_id = auth.uid() or public.es_admin());
create policy "eliminar propuestas" on public.propuestas for delete to authenticated
  using (usuario_id = auth.uid() or public.es_admin());

-- Votos: todos ven los votos; cada uno vota (solo propuestas publicadas) y retira los suyos
grant select on public.votos to anon, authenticated;
grant insert (propuesta_id), delete on public.votos to authenticated;
create policy "ver votos"    on public.votos for select to anon, authenticated using (true);
create policy "votar"        on public.votos for insert to authenticated
  with check (usuario_id = auth.uid() and exists (select 1 from public.propuestas p where p.id = propuesta_id and p.publicada));
create policy "retirar voto" on public.votos for delete to authenticated using (usuario_id = auth.uid());

commit;
