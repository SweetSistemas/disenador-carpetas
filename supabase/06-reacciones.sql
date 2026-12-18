-- Diseñador de Carpetas · Cambio 6: reacciones por carpeta (👍 ❓ ✂️)
-- Pegar en Supabase > SQL Editor > New query y pulsar Run. Se ejecuta UNA sola vez.

begin;

create table public.reacciones (
  propuesta_id uuid not null references public.propuestas(id) on delete cascade,
  carpeta_id   text not null check (char_length(carpeta_id) between 1 and 64),
  usuario_id   uuid not null references public.usuarios(id) on delete cascade,
  tipo         text not null check (tipo in ('bien', 'duda', 'sobra')),
  creada_en    timestamptz not null default now(),
  primary key (propuesta_id, carpeta_id, usuario_id, tipo)
);

revoke all on public.reacciones from anon, authenticated;
alter table public.reacciones enable row level security;
grant select on public.reacciones to anon, authenticated;
create policy "ver reacciones" on public.reacciones for select to anon, authenticated using (true);

-- Pone o quita una reacción del usuario en una carpeta de una propuesta publicada. Devuelve true si la pone.
create function public.reaccionar(p_token uuid, p_propuesta_id uuid, p_carpeta_id text, p_tipo text) returns boolean
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  if not exists (select 1 from public.propuestas where id = p_propuesta_id and publicada) then
    raise exception 'Solo se puede reaccionar en propuestas publicadas.';
  end if;
  delete from public.reacciones
   where propuesta_id = p_propuesta_id and carpeta_id = p_carpeta_id and usuario_id = u.id and tipo = p_tipo;
  if found then return false; end if;
  insert into public.reacciones (propuesta_id, carpeta_id, usuario_id, tipo) values (p_propuesta_id, p_carpeta_id, u.id, p_tipo);
  return true;
end $$;

grant execute on function public.reaccionar(uuid, uuid, text, text) to anon, authenticated;

commit;
