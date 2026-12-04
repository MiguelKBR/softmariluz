alter table public.perfiles
  drop constraint if exists perfiles_rol_check,
  drop constraint if exists perfiles_rol_cartera_check;

alter table public.perfiles
  add constraint perfiles_rol_check
    check (rol in ('admin', 'gestor', 'lector')),
  add constraint perfiles_rol_cartera_check check (
    (rol = 'admin' and cartera_id is null)
    or (rol in ('gestor', 'lector') and cartera_id is not null)
  );

create or replace function public.current_user_cartera_id()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.cartera_id
  from public.perfiles as p
  where p.usuario_id = (select auth.uid())
    and p.rol in ('gestor', 'lector')
$$;

create or replace function public.can_manage()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.current_user_role() in ('admin', 'gestor'), false)
$$;

revoke all on function public.current_user_cartera_id() from public, anon;
revoke all on function public.can_manage() from public, anon;
grant execute on function public.current_user_cartera_id() to authenticated;
grant execute on function public.can_manage() to authenticated;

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

alter table public.deudores
  drop constraint if exists deudores_cartera_identificacion_unique,
  drop constraint if exists deudores_telefono_required_check,
  drop constraint if exists deudores_direccion_required_check,
  drop column if exists identificacion,
  add column if not exists bloqueado_prestamo boolean not null default false;

drop index if exists public.deudores_cartera_email_unique;
drop index if exists public.deudores_cartera_telefono_unique;

alter table public.deudores
  add constraint deudores_email_required_check
    check (email is not null and length(trim(email)) > 0) not valid,
  add constraint deudores_telefono_required_check
    check (telefono is not null and length(trim(telefono)) > 0) not valid,
  add constraint deudores_direccion_required_check
    check (direccion is not null and length(trim(direccion)) > 0) not valid;

alter table public.prestamos
  drop constraint if exists prestamos_estado_check,
  add constraint prestamos_estado_check
    check (estado in ('activo', 'atrasado', 'terminado', 'incobrable'));

create or replace function public.prevent_blocked_borrower_loan()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1
    from public.deudores as borrower
    where borrower.id = new.deudor_id
      and borrower.cartera_id = new.cartera_id
      and borrower.bloqueado_prestamo
  ) then
    raise exception 'Este deudor está bloqueado para nuevos préstamos por un crédito incobrable.'
      using errcode = '23514';
  end if;
  return new;
end;
$$;

revoke all on function public.prevent_blocked_borrower_loan()
  from public, anon, authenticated;

create trigger prestamos_prevent_blocked_borrower
  before insert on public.prestamos
  for each row execute function public.prevent_blocked_borrower_loan();

create or replace function public.guard_borrower_writeoff_flag()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.bloqueado_prestamo is distinct from old.bloqueado_prestamo
    and not public.is_admin()
    and current_setting('app.mark_loan_uncollectible', true) is distinct from 'on'
  then
    raise exception 'El estado de bloqueo solo puede cambiarse al marcar un crédito incobrable.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function public.guard_borrower_writeoff_flag()
  from public, anon, authenticated;

create trigger deudores_guard_writeoff_flag
  before update of bloqueado_prestamo on public.deudores
  for each row execute function public.guard_borrower_writeoff_flag();

drop policy if exists carteras_admin_insert on public.carteras;
drop policy if exists carteras_admin_update on public.carteras;
drop policy if exists carteras_admin_delete on public.carteras;
drop policy if exists carteras_select on public.carteras;
create policy carteras_select
  on public.carteras for select to authenticated
  using (public.is_admin() or id = (select public.current_user_cartera_id()));
create policy carteras_admin_insert
  on public.carteras for insert to authenticated
  with check (public.is_admin());
create policy carteras_admin_update
  on public.carteras for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy carteras_admin_delete
  on public.carteras for delete to authenticated
  using (public.is_admin());

drop policy if exists deudores_select_cartera on public.deudores;
drop policy if exists deudores_admin_insert on public.deudores;
drop policy if exists deudores_admin_update on public.deudores;
drop policy if exists deudores_admin_delete on public.deudores;
create policy deudores_select_cartera
  on public.deudores for select to authenticated
  using (
    public.is_admin()
    or cartera_id = (select public.current_user_cartera_id())
  );
create policy deudores_manager_insert
  on public.deudores for insert to authenticated
  with check (
    public.is_admin()
    or (
      public.can_manage()
      and cartera_id = (select public.current_user_cartera_id())
    )
  );
create policy deudores_manager_update
  on public.deudores for update to authenticated
  using (
    public.is_admin()
    or (
      public.can_manage()
      and cartera_id = (select public.current_user_cartera_id())
    )
  )
  with check (
    public.is_admin()
    or (
      public.can_manage()
      and cartera_id = (select public.current_user_cartera_id())
    )
  );
create policy deudores_admin_delete
  on public.deudores for delete to authenticated
  using (public.is_admin());

drop policy if exists prestamos_select_cartera on public.prestamos;
drop policy if exists prestamos_admin_insert on public.prestamos;
drop policy if exists prestamos_admin_update on public.prestamos;
drop policy if exists prestamos_admin_delete on public.prestamos;
create policy prestamos_select_cartera
  on public.prestamos for select to authenticated
  using (
    public.is_admin()
    or cartera_id = (select public.current_user_cartera_id())
  );
create policy prestamos_manager_insert
  on public.prestamos for insert to authenticated
  with check (
    public.is_admin()
    or (
      public.can_manage()
      and cartera_id = (select public.current_user_cartera_id())
      and estado in ('activo', 'atrasado')
    )
  );
create policy prestamos_manager_update
  on public.prestamos for update to authenticated
  using (
    public.is_admin()
    or (
      public.can_manage()
      and cartera_id = (select public.current_user_cartera_id())
      and estado in ('activo', 'atrasado')
    )
  )
  with check (
    public.is_admin()
    or (
      public.can_manage()
      and cartera_id = (select public.current_user_cartera_id())
      and estado in ('activo', 'atrasado')
    )
  );
create policy prestamos_admin_delete
  on public.prestamos for delete to authenticated
  using (public.is_admin());

drop policy if exists cuotas_select_cartera on public.cuotas;
drop policy if exists cuotas_admin_insert on public.cuotas;
drop policy if exists cuotas_admin_update on public.cuotas;
drop policy if exists cuotas_admin_delete on public.cuotas;
create policy cuotas_select_cartera
  on public.cuotas for select to authenticated
  using (
    public.is_admin()
    or cartera_id = (select public.current_user_cartera_id())
  );
create policy cuotas_manager_insert
  on public.cuotas for insert to authenticated
  with check (
    public.is_admin()
    or (
      public.can_manage()
      and cartera_id = (select public.current_user_cartera_id())
      and exists (
        select 1 from public.prestamos as loan
        where loan.id = prestamo_id
          and loan.cartera_id = cuotas.cartera_id
          and loan.estado in ('activo', 'atrasado')
      )
    )
  );
create policy cuotas_manager_update
  on public.cuotas for update to authenticated
  using (
    public.is_admin()
    or (
      public.can_manage()
      and cartera_id = (select public.current_user_cartera_id())
      and exists (
        select 1 from public.prestamos as loan
        where loan.id = prestamo_id
          and loan.cartera_id = cuotas.cartera_id
          and loan.estado in ('activo', 'atrasado')
      )
    )
  )
  with check (
    public.is_admin()
    or (
      public.can_manage()
      and cartera_id = (select public.current_user_cartera_id())
      and exists (
        select 1 from public.prestamos as loan
        where loan.id = prestamo_id
          and loan.cartera_id = cuotas.cartera_id
          and loan.estado in ('activo', 'atrasado')
      )
    )
  );
create policy cuotas_admin_delete
  on public.cuotas for delete to authenticated
  using (public.is_admin());

drop policy if exists pagos_select_cartera on public.pagos;
drop policy if exists pagos_admin_insert on public.pagos;
create policy pagos_select_cartera
  on public.pagos for select to authenticated
  using (
    public.is_admin()
    or cartera_id = (select public.current_user_cartera_id())
  );
create policy pagos_manager_insert
  on public.pagos for insert to authenticated
  with check (
    public.can_manage()
    and registrado_por = (select auth.uid())
    and (
      public.is_admin()
      or cartera_id = (select public.current_user_cartera_id())
    )
  );

drop policy if exists prorrogas_select_cartera on public.prorrogas;
drop policy if exists prorrogas_admin_insert on public.prorrogas;
create policy prorrogas_select_cartera
  on public.prorrogas for select to authenticated
  using (
    public.is_admin()
    or cartera_id = (select public.current_user_cartera_id())
  );
create policy prorrogas_manager_insert
  on public.prorrogas for insert to authenticated
  with check (
    public.can_manage()
    and registrada_por = (select auth.uid())
    and (
      public.is_admin()
      or cartera_id = (select public.current_user_cartera_id())
    )
  );

drop policy if exists documentos_select_cartera on storage.objects;
drop policy if exists documentos_admin_insert on storage.objects;
drop policy if exists documentos_admin_update on storage.objects;
drop policy if exists documentos_admin_delete on storage.objects;
create policy documentos_select_cartera
  on storage.objects for select to authenticated
  using (
    bucket_id = 'documentos-identidad'
    and (
      public.is_admin()
      or (select public.current_user_cartera_id())::text
        = (storage.foldername(name))[1]
    )
  );
create policy documentos_manager_insert
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'documentos-identidad'
    and public.can_manage()
    and (
      public.is_admin()
      or (select public.current_user_cartera_id())::text
        = (storage.foldername(name))[1]
    )
    and name ~* (
      '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/'
      || '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/'
      || '[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'
    )
  );
create policy documentos_manager_update
  on storage.objects for update to authenticated
  using (
    bucket_id = 'documentos-identidad'
    and public.can_manage()
    and (
      public.is_admin()
      or (select public.current_user_cartera_id())::text
        = (storage.foldername(name))[1]
    )
  )
  with check (
    bucket_id = 'documentos-identidad'
    and public.can_manage()
    and (
      public.is_admin()
      or (select public.current_user_cartera_id())::text
        = (storage.foldername(name))[1]
    )
  );
create policy documentos_admin_delete
  on storage.objects for delete to authenticated
  using (bucket_id = 'documentos-identidad' and public.is_admin());

drop policy if exists control_caja_admin_select on public.control_caja;
drop policy if exists movimientos_caja_admin_select on public.movimientos_caja;
create policy control_caja_manager_select
  on public.control_caja for select to authenticated
  using (
    public.can_manage()
    and cartera_id = (
      select c.id from public.carteras as c where c.clave = 'y'
    )
    and (
      public.is_admin()
      or cartera_id = (select public.current_user_cartera_id())
    )
  );
create policy movimientos_caja_manager_select
  on public.movimientos_caja for select to authenticated
  using (
    public.can_manage()
    and cartera_id = (
      select c.id from public.carteras as c where c.clave = 'y'
    )
    and (
      public.is_admin()
      or cartera_id = (select public.current_user_cartera_id())
    )
  );

create or replace function public.iniciar_control_caja()
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_cartera_id uuid;
begin
  if v_actor_id is null or not public.can_manage() then
    raise exception 'Solo un administrador o gestor autorizado puede iniciar el control financiero.'
      using errcode = '42501';
  end if;

  select cartera.id
    into v_cartera_id
    from public.carteras as cartera
    where cartera.clave = 'y'
      and (
        public.is_admin()
        or cartera.id = (select public.current_user_cartera_id())
      )
    for update;
  if v_cartera_id is null then
    raise exception 'No se encontró la cartera asignada a Mariluz.'
      using errcode = 'P0002';
  end if;

  insert into public.control_caja (
    cartera_id, fecha_inicio, iniciado_en, creado_por
  )
  values (
    v_cartera_id,
    (now() at time zone 'America/New_York')::date,
    now(),
    v_actor_id
  )
  on conflict (cartera_id) do nothing;
  if not found then
    raise exception 'El control financiero ya está iniciado.'
      using errcode = '23505';
  end if;
  return v_cartera_id;
end;
$$;

create or replace function public.reiniciar_control_caja()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cartera_id uuid;
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Solo el administrador con control total puede reiniciar el control financiero.'
      using errcode = '42501';
  end if;
  select cartera.id into v_cartera_id
  from public.carteras as cartera
  where cartera.clave = 'y'
  for update;
  if v_cartera_id is null then
    raise exception 'No se encontró la cartera asignada a Mariluz.'
      using errcode = 'P0002';
  end if;
  perform set_config('app.reset_cash_control', 'on', true);
  delete from public.movimientos_caja where cartera_id = v_cartera_id;
  update public.control_caja
    set fecha_inicio = (now() at time zone 'America/New_York')::date,
        iniciado_en = now()
    where cartera_id = v_cartera_id;
end;
$$;

create or replace function public.registrar_movimiento_caja(
  p_tipo text,
  p_monto numeric,
  p_descripcion text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_cartera_id uuid;
  v_saldo numeric;
  v_monto numeric;
  v_control public.control_caja%rowtype;
  v_movimiento_id uuid;
begin
  if v_actor_id is null or not public.can_manage() then
    raise exception 'Solo un administrador o gestor autorizado puede registrar movimientos de caja.'
      using errcode = '42501';
  end if;
  if p_tipo is null
    or p_tipo not in ('gasto_personal', 'ingreso_salario')
    or p_monto is null
    or p_monto <= 0
    or p_monto > 9999999999.99
    or nullif(trim(p_descripcion), '') is null
  then
    raise exception 'El tipo, monto o descripción del movimiento no son válidos.'
      using errcode = '22023';
  end if;

  select cartera.id into v_cartera_id
  from public.carteras as cartera
  where cartera.clave = 'y'
    and (
      public.is_admin()
      or cartera.id = (select public.current_user_cartera_id())
    );
  if v_cartera_id is null then
    raise exception 'No se encontró la cartera asignada a Mariluz.'
      using errcode = 'P0002';
  end if;

  select * into v_control
  from public.control_caja as control
  where control.cartera_id = v_cartera_id
  for update;
  if not found then
    raise exception 'El control financiero no está iniciado.'
      using errcode = '23514';
  end if;

  v_monto := case when p_tipo = 'gasto_personal' then -p_monto else p_monto end;
  select coalesce(sum(movement.monto), 0) into v_saldo
  from public.movimientos_caja as movement
  where movement.cartera_id = v_cartera_id
    and movement.created_at >= v_control.iniciado_en
    and movement.tipo <> 'saldo_inicial';
  if p_tipo = 'gasto_personal' and v_saldo + v_monto < 0 then
    raise exception 'El saldo disponible no alcanza para este gasto.'
      using errcode = '23514';
  end if;

  insert into public.movimientos_caja (
    cartera_id, tipo, monto, intereses, descripcion, creado_por
  )
  values (
    v_cartera_id, p_tipo, v_monto, 0, trim(p_descripcion), v_actor_id
  )
  returning id into v_movimiento_id;
  return v_movimiento_id;
end;
$$;

create or replace function public.registrar_pago(
  p_prestamo_id uuid,
  p_cuota_id uuid,
  p_tipo text,
  p_notas text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_usuario_id uuid := auth.uid();
  v_prestamo public.prestamos%rowtype;
  v_cuota public.cuotas%rowtype;
  v_primera_cuota_id uuid;
  v_pago_id uuid;
  v_fecha_fin_nueva date;
begin
  if v_usuario_id is null or not public.can_manage() then
    raise exception 'Solo un administrador o gestor autorizado puede registrar pagos.'
      using errcode = '42501';
  end if;
  if p_tipo is null or p_tipo not in ('cuota_completa', 'solo_intereses') then
    raise exception 'El tipo de pago solicitado no es válido.'
      using errcode = '22023';
  end if;

  select * into v_prestamo
  from public.prestamos
  where id = p_prestamo_id
    and (
      public.is_admin()
      or cartera_id = (select public.current_user_cartera_id())
    )
  for update;
  if not found or v_prestamo.estado in ('terminado', 'incobrable') then
    raise exception 'No se encontró un préstamo activo que se pueda modificar.'
      using errcode = 'P0002';
  end if;

  select * into v_cuota
  from public.cuotas
  where id = p_cuota_id
    and prestamo_id = p_prestamo_id
    and cartera_id = v_prestamo.cartera_id
  for update;
  if not found or v_cuota.estado <> 'pendiente' then
    raise exception 'La cuota no existe o ya fue pagada.'
      using errcode = 'P0002';
  end if;

  select id into v_primera_cuota_id
  from public.cuotas
  where prestamo_id = p_prestamo_id
    and cartera_id = v_prestamo.cartera_id
    and estado = 'pendiente'
  order by numero
  limit 1
  for update;
  if v_cuota.id <> v_primera_cuota_id then
    raise exception 'Registra primero el pago de la cuota pendiente más antigua.'
      using errcode = '23514';
  end if;

  if p_tipo = 'solo_intereses' and v_cuota.intereses <= 0 then
    raise exception 'Esta cuota no tiene intereses que puedan pagarse por separado.'
      using errcode = '23514';
  end if;

  insert into public.pagos (
    cartera_id, prestamo_id, cuota_id, monto, tipo, registrado_por, notas
  )
  values (
    v_prestamo.cartera_id,
    v_prestamo.id,
    v_cuota.id,
    case when p_tipo = 'solo_intereses' then v_cuota.intereses else v_cuota.monto end,
    p_tipo,
    v_usuario_id,
    nullif(trim(p_notas), '')
  )
  returning id into v_pago_id;

  if p_tipo = 'cuota_completa' then
    update public.cuotas set estado = 'pagada' where id = v_cuota.id;
  else
    update public.cuotas
      set fecha_vencimiento = fecha_vencimiento + 7
      where prestamo_id = v_prestamo.id
        and cartera_id = v_prestamo.cartera_id
        and numero >= v_cuota.numero;

    v_fecha_fin_nueva := v_prestamo.fecha_fin + 7;
    update public.prestamos
      set fecha_fin = v_fecha_fin_nueva
      where id = v_prestamo.id;

    insert into public.prorrogas (
      cartera_id,
      prestamo_id,
      pago_intereses_id,
      registrada_por,
      semanas_desplazadas,
      fecha_fin_anterior,
      fecha_fin_nueva,
      notas,
      cuota_id,
      capital_desplazado,
      cuota_final
    )
    values (
      v_prestamo.cartera_id,
      v_prestamo.id,
      v_pago_id,
      v_usuario_id,
      1,
      v_prestamo.fecha_fin,
      v_fecha_fin_nueva,
      nullif(trim(p_notas), ''),
      v_cuota.id,
      0,
      false
    );
  end if;

  update public.prestamos
    set estado = case
      when not exists (
        select 1 from public.cuotas
        where prestamo_id = v_prestamo.id and estado = 'pendiente'
      ) then 'terminado'
      when exists (
        select 1 from public.cuotas
        where prestamo_id = v_prestamo.id
          and estado = 'pendiente'
          and fecha_vencimiento < (now() at time zone 'America/New_York')::date
      ) then 'atrasado'
      else 'activo'
    end
  where id = v_prestamo.id;
  return v_pago_id;
end;
$$;

create or replace function public.revertir_pago(
  p_pago_id uuid,
  p_motivo text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_usuario_id uuid := auth.uid();
  v_prestamo public.prestamos%rowtype;
  v_pago public.pagos%rowtype;
  v_cuota public.cuotas%rowtype;
  v_prorroga public.prorrogas%rowtype;
  v_ajuste_id uuid;
begin
  if v_usuario_id is null or not public.can_manage() then
    raise exception 'Solo un administrador o gestor autorizado puede revertir pagos.'
      using errcode = '42501';
  end if;
  if nullif(trim(p_motivo), '') is null then
    raise exception 'Indica el motivo del reverso.'
      using errcode = '22023';
  end if;

  select loan.* into v_prestamo
  from public.prestamos as loan
  join public.pagos as payment on payment.prestamo_id = loan.id
  where payment.id = p_pago_id
    and (
      public.is_admin()
      or loan.cartera_id = (select public.current_user_cartera_id())
    )
  for update of loan;
  if not found
    or v_prestamo.estado = 'incobrable'
    or (v_prestamo.estado = 'terminado' and not public.is_admin())
  then
    raise exception 'No se encontró un préstamo que se pueda modificar.'
      using errcode = 'P0002';
  end if;

  select * into v_pago
  from public.pagos
  where id = p_pago_id
    and prestamo_id = v_prestamo.id
    and cartera_id = v_prestamo.cartera_id
  for update;
  if not found or v_pago.tipo not in ('cuota_completa', 'solo_intereses') then
    raise exception 'Solo se pueden revertir pagos de cuotas o de solo intereses.'
      using errcode = '23514';
  end if;
  if exists (
    select 1 from public.pagos
    where pago_referenciado_id = v_pago.id and tipo = 'ajuste'
  ) then
    raise exception 'Este pago ya fue revertido.'
      using errcode = '23514';
  end if;
  if exists (
    select 1 from public.pagos
    where prestamo_id = v_prestamo.id and created_at > v_pago.created_at
  ) then
    raise exception 'Solo se puede revertir el último pago registrado del préstamo.'
      using errcode = '23514';
  end if;

  select * into v_cuota
  from public.cuotas
  where id = v_pago.cuota_id
    and prestamo_id = v_prestamo.id
    and cartera_id = v_prestamo.cartera_id
  for update;
  if not found then
    raise exception 'No se encontró la cuota asociada al pago.'
      using errcode = '23514';
  end if;

  if v_pago.tipo = 'solo_intereses' then
    select * into v_prorroga
    from public.prorrogas
    where pago_intereses_id = v_pago.id
      and prestamo_id = v_prestamo.id
      and cartera_id = v_prestamo.cartera_id
    for update;
    if not found or v_prorroga.capital_desplazado <> 0 then
      raise exception 'No se encontró el detalle necesario para revertir la prórroga.'
        using errcode = '23514';
    end if;
    if v_cuota.estado <> 'pendiente' then
      raise exception 'La cuota ya fue completada y no se puede revertir la prórroga automáticamente.'
        using errcode = '23514';
    end if;

    update public.cuotas
      set fecha_vencimiento = fecha_vencimiento - 7
      where prestamo_id = v_prestamo.id
        and cartera_id = v_prestamo.cartera_id
        and numero >= v_cuota.numero;
    update public.prestamos
      set fecha_fin = v_prorroga.fecha_fin_anterior
      where id = v_prestamo.id;
  elsif v_cuota.estado <> 'pagada' then
    raise exception 'La cuota ya no está en el estado esperado para revertir el pago.'
      using errcode = '23514';
  else
    update public.cuotas set estado = 'pendiente' where id = v_cuota.id;
  end if;

  insert into public.pagos (
    cartera_id, prestamo_id, cuota_id, monto, tipo,
    registrado_por, pago_referenciado_id, notas
  )
  values (
    v_pago.cartera_id,
    v_pago.prestamo_id,
    v_pago.cuota_id,
    -v_pago.monto,
    'ajuste',
    v_usuario_id,
    v_pago.id,
    'Reverso: ' || trim(p_motivo)
  )
  returning id into v_ajuste_id;

  update public.prestamos
    set estado = case
      when not exists (
        select 1 from public.cuotas
        where prestamo_id = v_prestamo.id and estado = 'pendiente'
      ) then 'terminado'
      when exists (
        select 1 from public.cuotas
        where prestamo_id = v_prestamo.id
          and estado = 'pendiente'
          and fecha_vencimiento < (now() at time zone 'America/New_York')::date
      ) then 'atrasado'
      else 'activo'
    end
  where id = v_prestamo.id;
  return v_ajuste_id;
end;
$$;

create or replace function public.marcar_prestamo_incobrable(
  p_prestamo_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_prestamo public.prestamos%rowtype;
  v_vencidas integer;
begin
  if auth.uid() is null or not public.can_manage() then
    raise exception 'Solo un administrador o gestor autorizado puede cerrar un crédito.'
      using errcode = '42501';
  end if;

  select * into v_prestamo
  from public.prestamos
  where id = p_prestamo_id
    and (
      public.is_admin()
      or cartera_id = (select public.current_user_cartera_id())
    )
  for update;
  if not found or v_prestamo.estado in ('terminado', 'incobrable') then
    raise exception 'El préstamo no está disponible para marcarlo incobrable.'
      using errcode = '23514';
  end if;
  if v_prestamo.fecha_fin >= (now() at time zone 'America/New_York')::date then
    raise exception 'La vigencia del préstamo todavía no ha terminado.'
      using errcode = '23514';
  end if;

  select count(*) into v_vencidas
  from public.cuotas
  where prestamo_id = v_prestamo.id
    and cartera_id = v_prestamo.cartera_id
    and estado = 'pendiente'
    and fecha_vencimiento < (now() at time zone 'America/New_York')::date;
  if v_vencidas < 3 then
    raise exception 'Se requieren al menos 3 cuotas vencidas para cerrar el crédito.'
      using errcode = '23514';
  end if;

  update public.prestamos set estado = 'incobrable' where id = v_prestamo.id;
  perform set_config('app.mark_loan_uncollectible', 'on', true);
  update public.deudores
    set bloqueado_prestamo = true
    where id = v_prestamo.deudor_id
      and cartera_id = v_prestamo.cartera_id;
end;
$$;

revoke all on function public.iniciar_control_caja() from public, anon, authenticated;
revoke all on function public.reiniciar_control_caja() from public, anon, authenticated;
revoke all on function public.registrar_movimiento_caja(text, numeric, text)
  from public, anon, authenticated;
revoke all on function public.registrar_pago(uuid, uuid, text, text)
  from public, anon, authenticated;
revoke all on function public.revertir_pago(uuid, text)
  from public, anon, authenticated;
revoke all on function public.marcar_prestamo_incobrable(uuid)
  from public, anon, authenticated;
grant execute on function public.iniciar_control_caja() to authenticated;
grant execute on function public.reiniciar_control_caja() to authenticated;
grant execute on function public.registrar_movimiento_caja(text, numeric, text)
  to authenticated;
grant execute on function public.registrar_pago(uuid, uuid, text, text)
  to authenticated;
grant execute on function public.revertir_pago(uuid, text) to authenticated;
grant execute on function public.marcar_prestamo_incobrable(uuid)
  to authenticated;

do $$
declare
  v_function_definition text;
  v_signature regprocedure :=
    'public.refinanciar_prestamo(uuid,uuid,uuid,numeric,numeric,smallint,integer,date,date,text,jsonb)'::regprocedure;
begin
  select pg_get_functiondef(v_signature) into v_function_definition;
  if position('not public.is_admin()' in v_function_definition) = 0
    or position('v_cuotas_pendientes < 1 or v_cuotas_pendientes > 3' in v_function_definition) = 0
    or position('  if p_prestamo_anterior_id is null' in v_function_definition) = 0
  then
    raise exception 'La función de refinanciación no coincide con la versión esperada.';
  end if;

  v_function_definition := replace(
    v_function_definition,
    'not public.is_admin()',
    'not public.can_manage()'
  );
  v_function_definition := replace(
    v_function_definition,
    '  if p_prestamo_anterior_id is null',
    E'  if not public.is_admin()\n    and p_cartera_id is distinct from (select public.current_user_cartera_id()) then\n'
      || E'    raise exception ''No puedes operar préstamos de otra cartera.''\n'
      || E'      using errcode = ''42501'';\n'
      || E'  end if;\n\n'
      || '  if p_prestamo_anterior_id is null'
  );
  v_function_definition := replace(
    v_function_definition,
    'v_prestamo_anterior.estado = ''terminado''',
    'v_prestamo_anterior.estado in (''terminado'', ''incobrable'')'
  );
  execute v_function_definition;
end;
$$;

insert into public.control_caja (cartera_id, fecha_inicio, iniciado_en, creado_por)
select
  wallet.id,
  (now() at time zone 'America/New_York')::date,
  now(),
  profile.usuario_id
from public.carteras as wallet
join public.perfiles as profile on profile.rol = 'admin'
where wallet.clave = 'y'
order by profile.created_at
limit 1
on conflict (cartera_id) do nothing;
