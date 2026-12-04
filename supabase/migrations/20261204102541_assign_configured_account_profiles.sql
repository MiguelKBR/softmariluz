do $$
declare
  v_admin_id uuid;
  v_manager_id uuid;
  v_reader_id uuid;
  v_wallet_mariluz_id uuid;
  v_wallet_francisco_id uuid;
begin
  select id into v_admin_id
  from auth.users
  where lower(email) = 'miguelfarias11sep@gmail.com';

  select id into v_manager_id
  from auth.users
  where lower(email) = 'investementsrc@gmail.com';

  select id into v_reader_id
  from auth.users
  where lower(email) = 'ponzonjuan0908@gmail.com';

  select id into v_wallet_mariluz_id
  from public.carteras
  where clave = 'y';

  select id into v_wallet_francisco_id
  from public.carteras
  where clave = 'x';

  if v_admin_id is null or v_manager_id is null or v_reader_id is null then
    raise exception 'Crea primero en Supabase Auth las cuentas de Miguel, Mariluz y Francisco.';
  end if;
  if v_wallet_mariluz_id is null or v_wallet_francisco_id is null then
    raise exception 'No se encontraron las carteras Mariluz (y) y Francisco (x).';
  end if;
  if v_admin_id = v_manager_id
    or v_admin_id = v_reader_id
    or v_manager_id = v_reader_id
  then
    raise exception 'Las tres cuentas deben pertenecer a usuarios distintos.';
  end if;

  insert into public.perfiles (usuario_id, rol, cartera_id)
  values
    (v_admin_id, 'admin', null),
    (v_manager_id, 'gestor', v_wallet_mariluz_id),
    (v_reader_id, 'lector', v_wallet_francisco_id)
  on conflict (usuario_id) do update
  set rol = excluded.rol,
      cartera_id = excluded.cartera_id;
end;
$$;
