-- Diseñador de Carpetas · Cambio 3: convertir a Alejandro en administrador
-- Ejecutar DESPUÉS de haber entrado en la web por primera vez y completado el perfil.
-- Cambia TU_CORREO por el correo con el que entraste y pulsa Run.

update public.perfiles
   set es_admin = true
 where id = (select id from auth.users where lower(email) = lower('TU_CORREO'));

-- Las propuestas antiguas (sin autor) pasan a ser del administrador
update public.propuestas
   set usuario_id = (select id from public.perfiles where es_admin order by creado_en limit 1)
 where usuario_id is null;

-- Comprobación: debe salir tu nombre con es_admin = true
select nombre, puesto, establecimiento, es_admin from public.perfiles where es_admin;
