-- Diseñador de Carpetas: tablas y permisos
-- Pegar en Supabase > SQL Editor > New query y pulsar Run.

-- 1. Propuestas (cada versión de la estructura de carpetas)
create table public.propuestas (
  id           uuid primary key default gen_random_uuid(),
  titulo       text not null check (char_length(titulo) between 1 and 120),
  explicacion  text not null default '' check (char_length(explicacion) <= 4000),
  autor        text not null check (char_length(autor) between 1 and 60),
  basada_en    uuid references public.propuestas(id) on delete set null,
  estructura   jsonb not null check (pg_column_size(estructura) < 500000),
  creada_en    timestamptz not null default now()
);

-- 2. Votos (un voto por persona y propuesta)
create table public.votos (
  propuesta_id uuid not null references public.propuestas(id) on delete cascade,
  votante      text not null check (char_length(votante) between 1 and 60),
  creado_en    timestamptz not null default now(),
  primary key (propuesta_id, votante)
);

-- 3. Seguridad: activar RLS y permitir solo lo necesario
alter table public.propuestas enable row level security;
alter table public.votos      enable row level security;

-- Propuestas: todos pueden leer y crear; nadie puede modificar ni borrar desde la web
create policy "leer propuestas"  on public.propuestas for select to anon, authenticated using (true);
create policy "crear propuestas" on public.propuestas for insert to anon, authenticated with check (true);

-- Votos: todos pueden leer, votar y retirar su voto
create policy "leer votos"    on public.votos for select to anon, authenticated using (true);
create policy "votar"         on public.votos for insert to anon, authenticated with check (true);
create policy "retirar voto"  on public.votos for delete to anon, authenticated using (true);

-- 4. Permisos de acceso para la web (clave pública)
grant select, insert         on public.propuestas to anon, authenticated;
grant select, insert, delete on public.votos      to anon, authenticated;
