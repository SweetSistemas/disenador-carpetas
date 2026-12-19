-- Diseñador de Carpetas · Cambio 8: reacciones con cualquier emoji, en carpetas y en comentarios (como WhatsApp)
-- Pegar en Supabase > SQL Editor > New query y pulsar Run. Se ejecuta UNA sola vez.
--
-- Qué hace:
-- 1. Las reacciones de carpeta guardan el emoji. Las antiguas pasan así: 👍 «me parece bien» -> 👍,
--    ✂️ «sobra» -> 👎 (si esa persona no había puesto ya 👍) y ❓ «tengo dudas» se borran (para eso están los comentarios).
-- 2. Cada persona pone una sola reacción por carpeta: elegir otra la cambia y repetir la misma la quita.
-- 3. Lo mismo para cada comentario.

begin;

-- 1. Reacciones de carpeta: el tipo pasa a ser el emoji
alter table public.reacciones drop constraint if exists reacciones_tipo_check;

delete from public.reacciones r
 where r.tipo = 'sobra'
   and exists (select 1 from public.reacciones b
                where b.propuesta_id = r.propuesta_id and b.carpeta_id = r.carpeta_id
                  and b.usuario_id = r.usuario_id and b.tipo = 'bien');
delete from public.reacciones where tipo = 'duda';
update public.reacciones set tipo = '👍' where tipo = 'bien';
update public.reacciones set tipo = '👎' where tipo = 'sobra';

alter table public.reacciones add constraint reacciones_tipo_check
  check (char_length(tipo) between 1 and 16 and tipo not in ('bien', 'duda', 'sobra'));

-- 2. Pone, cambia o quita (el mismo emoji otra vez) la reacción del usuario en una carpeta.
--    Devuelve true si la pone o la cambia, false si la quita.
create or replace function public.reaccionar(p_token uuid, p_propuesta_id uuid, p_carpeta_id text, p_tipo text) returns boolean
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  if trim(coalesce(p_tipo, '')) = '' or char_length(p_tipo) > 16 then raise exception 'Emoji no válido.'; end if;
  if not exists (select 1 from public.propuestas where id = p_propuesta_id and publicada) then
    raise exception 'Solo se puede reaccionar en propuestas publicadas.';
  end if;
  delete from public.reacciones
   where propuesta_id = p_propuesta_id and carpeta_id = p_carpeta_id and usuario_id = u.id and tipo = p_tipo;
  if found then return false; end if;
  delete from public.reacciones
   where propuesta_id = p_propuesta_id and carpeta_id = p_carpeta_id and usuario_id = u.id;
  insert into public.reacciones (propuesta_id, carpeta_id, usuario_id, tipo) values (p_propuesta_id, p_carpeta_id, u.id, p_tipo);
  return true;
end $$;

-- 3. Reacciones con emoji a los comentarios (una por persona y comentario)
create table public.comentario_reacciones (
  comentario_id uuid not null references public.comentarios(id) on delete cascade,
  usuario_id    uuid not null references public.usuarios(id) on delete cascade,
  emoji         text not null check (char_length(emoji) between 1 and 16),
  creada_en     timestamptz not null default now(),
  primary key (comentario_id, usuario_id)
);
revoke all on public.comentario_reacciones from anon, authenticated;
alter table public.comentario_reacciones enable row level security;

-- Todas las reacciones a comentarios de una propuesta que el usuario puede ver
create function public.reacciones_comentarios(p_token uuid, p_propuesta_id uuid)
returns table (comentario_id uuid, usuario_id uuid, emoji text)
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; p public.propuestas;
begin
  u := public._usuario_de(p_token);
  p := public._propuesta_visible(u, p_propuesta_id);
  return query
    select r.comentario_id, r.usuario_id, r.emoji
      from public.comentario_reacciones r join public.comentarios c on c.id = r.comentario_id
     where c.propuesta_id = p_propuesta_id
     order by r.creada_en;
end $$;

-- Pone, cambia o quita (el mismo emoji otra vez) la reacción del usuario. Devuelve el emoji puesto o null si la quita.
create function public.reaccionar_comentario(p_token uuid, p_comentario_id uuid, p_emoji text) returns text
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; c public.comentarios; p public.propuestas; antes text;
begin
  u := public._usuario_de(p_token);
  select * into c from public.comentarios where id = p_comentario_id;
  if not found then raise exception 'Ese comentario ya no existe.'; end if;
  p := public._propuesta_visible(u, c.propuesta_id);
  if trim(coalesce(p_emoji, '')) = '' or char_length(p_emoji) > 16 then raise exception 'Emoji no válido.'; end if;
  select emoji into antes from public.comentario_reacciones where comentario_id = c.id and usuario_id = u.id;
  if antes = p_emoji then
    delete from public.comentario_reacciones where comentario_id = c.id and usuario_id = u.id;
    return null;
  end if;
  insert into public.comentario_reacciones (comentario_id, usuario_id, emoji) values (c.id, u.id, p_emoji)
  on conflict (comentario_id, usuario_id) do update set emoji = excluded.emoji, creada_en = now();
  return p_emoji;
end $$;

grant execute on function public.reacciones_comentarios(uuid, uuid), public.reaccionar_comentario(uuid, uuid, text) to anon, authenticated;

commit;
