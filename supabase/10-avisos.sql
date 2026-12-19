-- Diseñador de Carpetas · Cambio 10: avisos (notificaciones)
-- Pegar en Supabase > SQL Editor > New query y pulsar Run. Se ejecuta UNA sola vez.
--
-- Qué hace:
-- Cada persona ve en la campana 🔔 lo que han hecho los demás y le interesa:
--   · alguien publica una propuesta,
--   · alguien comenta en una propuesta suya,
--   · alguien responde a un hilo en el que ha escrito,
--   · alguien reacciona a una carpeta de una propuesta suya o a un comentario suyo.
-- No guarda nada nuevo de esas acciones: los avisos se calculan con lo que ya hay.
-- Solo guarda cuándo miró cada persona sus avisos por última vez (para saber cuáles son nuevos).

begin;

create table public.avisos_vistos (
  usuario_id uuid primary key references public.usuarios(id) on delete cascade,
  visto_en   timestamptz not null default now()
);
revoke all on public.avisos_vistos from anon, authenticated;
alter table public.avisos_vistos enable row level security;

-- Nombre de una carpeta dentro de la estructura (jsonb)
create function public._nombre_carpeta(a jsonb, p_id text) returns text
language sql immutable as $$
  with recursive t(id, nombre, hijos) as (
    select e->>'id', e->>'nombre', e->'hijos' from jsonb_array_elements(coalesce(a, '[]'::jsonb)) e
    union all
    select h->>'id', h->>'nombre', h->'hijos' from t, jsonb_array_elements(coalesce(t.hijos, '[]'::jsonb)) h
  )
  select nombre from t where id = p_id limit 1
$$;

-- Avisos de los últimos 60 días, del más reciente al más antiguo (máximo 60)
create function public.mis_avisos(p_token uuid)
returns table (tipo text, creado_en timestamptz, usuario_id uuid, propuesta_id uuid, propuesta text,
               carpeta_id text, carpeta text, texto text, emoji text, nuevo boolean)
language plpgsql security definer set search_path = public as $$
declare u public.usuarios; desde timestamptz := now() - interval '60 days'; visto timestamptz;
begin
  u := public._usuario_de(p_token);
  select a.visto_en into visto from public.avisos_vistos a where a.usuario_id = u.id;
  -- La primera vez solo cuentan como nuevos los de la última semana
  visto := coalesce(visto, now() - interval '7 days');
  return query
  with todos as (
    -- Alguien publica una propuesta
    select 'publica'::text as tipo, p.publicada_en as creado_en, p.usuario_id, p.id as propuesta_id, p.titulo as propuesta,
           null::text as carpeta_id, null::text as texto, null::text as emoji
      from public.propuestas p
     where p.publicada and p.usuario_id <> u.id and p.publicada_en > desde
    union all
    -- Alguien responde en un hilo donde he escrito
    select 'responde', c.creado_en, c.usuario_id, c.propuesta_id, p.titulo, c.carpeta_id, c.texto, null
      from public.comentarios c
      join public.propuestas p on p.id = c.propuesta_id
     where c.usuario_id <> u.id and c.creado_en > desde and c.padre_id is not null
       and (p.publicada or p.usuario_id = u.id)
       and exists (select 1 from public.comentarios m
                    where m.usuario_id = u.id and (m.id = c.padre_id or (m.padre_id = c.padre_id and m.creado_en < c.creado_en)))
    union all
    -- Alguien comenta en una propuesta mía (lo que no sea ya una respuesta a mí)
    select 'comenta', c.creado_en, c.usuario_id, c.propuesta_id, p.titulo, c.carpeta_id, c.texto, null
      from public.comentarios c
      join public.propuestas p on p.id = c.propuesta_id and p.usuario_id = u.id
     where c.usuario_id <> u.id and c.creado_en > desde
       and not (c.padre_id is not null and exists (select 1 from public.comentarios m
                    where m.usuario_id = u.id and (m.id = c.padre_id or (m.padre_id = c.padre_id and m.creado_en < c.creado_en))))
    union all
    -- Alguien reacciona a una carpeta de una propuesta mía
    select 'reacciona', r.creada_en, r.usuario_id, r.propuesta_id, p.titulo, r.carpeta_id, null, r.tipo
      from public.reacciones r
      join public.propuestas p on p.id = r.propuesta_id and p.usuario_id = u.id
     where r.usuario_id <> u.id and r.creada_en > desde
    union all
    -- Alguien reacciona a un comentario mío
    select 'reacciona_comentario', cr.creada_en, cr.usuario_id, c.propuesta_id, p.titulo, c.carpeta_id, c.texto, cr.emoji
      from public.comentario_reacciones cr
      join public.comentarios c on c.id = cr.comentario_id and c.usuario_id = u.id
      join public.propuestas p on p.id = c.propuesta_id and (p.publicada or p.usuario_id = u.id)
     where cr.usuario_id <> u.id and cr.creada_en > desde
  )
  select t.tipo, t.creado_en, t.usuario_id, t.propuesta_id, t.propuesta, t.carpeta_id,
         case when t.carpeta_id is null then null else public._nombre_carpeta(p.estructura, t.carpeta_id) end,
         left(t.texto, 160), t.emoji, t.creado_en > visto
    from todos t
    join public.propuestas p on p.id = t.propuesta_id
   order by t.creado_en desc
   limit 60;
end $$;

-- Marca todos los avisos como vistos
create function public.marcar_avisos_vistos(p_token uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  insert into public.avisos_vistos (usuario_id) values (u.id)
  on conflict (usuario_id) do update set visto_en = now();
end $$;

revoke execute on function public._nombre_carpeta(jsonb, text) from public, anon, authenticated;
grant execute on function public.mis_avisos(uuid), public.marcar_avisos_vistos(uuid) to anon, authenticated;

commit;
