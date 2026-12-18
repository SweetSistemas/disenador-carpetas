-- Diseñador de Carpetas · Cambio 4: el administrador puede editar y eliminar usuarios
-- Pegar en Supabase > SQL Editor > New query y pulsar Run. Se ejecuta UNA sola vez.

begin;

create function public.admin_editar_usuario(p_token uuid, p_usuario_id uuid, p_nombre text, p_puesto text, p_establecimiento text) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  if not u.es_admin then raise exception 'Solo el administrador puede editar usuarios.'; end if;
  begin
    update public.usuarios
       set nombre = regexp_replace(trim(p_nombre), '\s+', ' ', 'g'), puesto = trim(p_puesto), establecimiento = p_establecimiento
     where id = p_usuario_id;
  exception when unique_violation then
    raise exception 'Ya existe otro usuario con ese nombre en ese establecimiento.';
  end;
  if not found then raise exception 'Usuario no encontrado.'; end if;
end $$;

-- Elimina el usuario junto con sus propuestas (borradores y publicadas) y sus votos
create function public.admin_eliminar_usuario(p_token uuid, p_usuario_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  if not u.es_admin then raise exception 'Solo el administrador puede eliminar usuarios.'; end if;
  if p_usuario_id = u.id then raise exception 'No puedes eliminar tu propio usuario.'; end if;
  delete from public.usuarios where id = p_usuario_id;
  if not found then raise exception 'Usuario no encontrado.'; end if;
end $$;

-- Lista de usuarios para el admin, ahora con cuántas propuestas tiene cada uno
drop function public.usuarios_admin(uuid);
create function public.usuarios_admin(p_token uuid) returns table (id uuid, nombre text, puesto text, establecimiento text, es_admin boolean, pin_pendiente boolean, bloqueado boolean, creado_en timestamptz, propuestas bigint)
language plpgsql security definer set search_path = public as $$
declare u public.usuarios;
begin
  u := public._usuario_de(p_token);
  if not u.es_admin then raise exception 'Solo para el administrador.'; end if;
  return query select x.id, x.nombre, x.puesto, x.establecimiento, x.es_admin, x.pin_hash is null, coalesce(x.bloqueado_hasta > now(), false), x.creado_en,
                      (select count(*) from public.propuestas p where p.usuario_id = x.id)
                 from public.usuarios x order by x.establecimiento, x.nombre;
end $$;

grant execute on function public.admin_editar_usuario(uuid, uuid, text, text, text), public.admin_eliminar_usuario(uuid, uuid), public.usuarios_admin(uuid)
  to anon, authenticated;

commit;
