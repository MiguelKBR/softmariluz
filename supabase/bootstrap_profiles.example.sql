-- Run in Supabase SQL Editor after applying the migrations and creating the Auth users.
do $$
declare
  admin_id uuid;
  manager_id uuid;
  reader_francisco_id uuid;
  cartera_x_id uuid;
  cartera_y_id uuid;
begin
  select id into admin_id
  from auth.users
  where lower(email) = 'miguelfarias11sep@gmail.com';

  select id into manager_id
  from auth.users
  where lower(email) = 'investementsrc@gmail.com';

  select id into reader_francisco_id
  from auth.users
  where lower(email) = 'ponzonjuan0908@gmail.com';

  if admin_id is null or manager_id is null or reader_francisco_id is null then
    raise exception 'Crea primero en Supabase Auth las cuentas de Miguel, Mariluz y Francisco.';
  end if;

  if admin_id = manager_id
    or admin_id = reader_francisco_id
    or manager_id = reader_francisco_id then
    raise exception 'Las tres cuentas deben pertenecer a usuarios distintos.';
  end if;

  select id into cartera_x_id from public.carteras where clave = 'x';
  select id into cartera_y_id from public.carteras where clave = 'y';

  if cartera_x_id is null or cartera_y_id is null then
    raise exception 'No se encontraron las carteras Francisco (x) y Mariluz (y). Aplica primero las migraciones.';
  end if;

  insert into public.perfiles (usuario_id, rol, cartera_id)
  values
    (admin_id, 'admin', null),
    (manager_id, 'gestor', cartera_y_id),
    (reader_francisco_id, 'lector', cartera_x_id)
  on conflict (usuario_id) do update
  set
    rol = excluded.rol,
    cartera_id = excluded.cartera_id;
end;
$$;
