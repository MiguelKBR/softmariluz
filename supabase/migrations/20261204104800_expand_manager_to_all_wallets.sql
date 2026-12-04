create or replace function public.can_access_cartera(p_cartera_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    public.is_admin()
    or public.current_user_role() = 'gestor'
    or p_cartera_id = (select public.current_user_cartera_id()),
    false
  )
$$;

revoke all on function public.can_access_cartera(uuid) from public, anon;
grant execute on function public.can_access_cartera(uuid) to authenticated;

drop policy if exists carteras_select on public.carteras;
create policy carteras_select
  on public.carteras for select to authenticated
  using (public.can_access_cartera(id));

drop policy if exists deudores_select_cartera on public.deudores;
drop policy if exists deudores_manager_insert on public.deudores;
drop policy if exists deudores_manager_update on public.deudores;
create policy deudores_select_cartera
  on public.deudores for select to authenticated
  using (public.can_access_cartera(cartera_id));
create policy deudores_manager_insert
  on public.deudores for insert to authenticated
  with check (
    public.can_manage()
    and public.can_access_cartera(cartera_id)
  );
create policy deudores_manager_update
  on public.deudores for update to authenticated
  using (
    public.can_manage()
    and public.can_access_cartera(cartera_id)
  )
  with check (
    public.can_manage()
    and public.can_access_cartera(cartera_id)
  );

drop policy if exists prestamos_select_cartera on public.prestamos;
drop policy if exists prestamos_manager_insert on public.prestamos;
drop policy if exists prestamos_manager_update on public.prestamos;
create policy prestamos_select_cartera
  on public.prestamos for select to authenticated
  using (public.can_access_cartera(cartera_id));
create policy prestamos_manager_insert
  on public.prestamos for insert to authenticated
  with check (
    public.can_manage()
    and public.can_access_cartera(cartera_id)
    and estado in ('activo', 'atrasado')
  );
create policy prestamos_manager_update
  on public.prestamos for update to authenticated
  using (
    public.is_admin()
    or (
      public.can_manage()
      and public.can_access_cartera(cartera_id)
      and estado in ('activo', 'atrasado')
    )
  )
  with check (
    public.is_admin()
    or (
      public.can_manage()
      and public.can_access_cartera(cartera_id)
      and estado in ('activo', 'atrasado')
    )
  );

drop policy if exists cuotas_select_cartera on public.cuotas;
drop policy if exists cuotas_manager_insert on public.cuotas;
drop policy if exists cuotas_manager_update on public.cuotas;
create policy cuotas_select_cartera
  on public.cuotas for select to authenticated
  using (public.can_access_cartera(cartera_id));
create policy cuotas_manager_insert
  on public.cuotas for insert to authenticated
  with check (
    public.can_manage()
    and public.can_access_cartera(cartera_id)
    and exists (
      select 1
      from public.prestamos as loan
      where loan.id = prestamo_id
        and loan.cartera_id = cuotas.cartera_id
        and loan.estado in ('activo', 'atrasado')
    )
  );
create policy cuotas_manager_update
  on public.cuotas for update to authenticated
  using (
    public.is_admin()
    or (
      public.can_manage()
      and public.can_access_cartera(cartera_id)
      and exists (
        select 1
        from public.prestamos as loan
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
      and public.can_access_cartera(cartera_id)
      and exists (
        select 1
        from public.prestamos as loan
        where loan.id = prestamo_id
          and loan.cartera_id = cuotas.cartera_id
          and loan.estado in ('activo', 'atrasado')
      )
    )
  );

drop policy if exists pagos_select_cartera on public.pagos;
drop policy if exists pagos_manager_insert on public.pagos;
create policy pagos_select_cartera
  on public.pagos for select to authenticated
  using (public.can_access_cartera(cartera_id));
create policy pagos_manager_insert
  on public.pagos for insert to authenticated
  with check (
    public.can_manage()
    and registrado_por = (select auth.uid())
    and public.can_access_cartera(cartera_id)
  );

drop policy if exists prorrogas_select_cartera on public.prorrogas;
drop policy if exists prorrogas_manager_insert on public.prorrogas;
create policy prorrogas_select_cartera
  on public.prorrogas for select to authenticated
  using (public.can_access_cartera(cartera_id));
create policy prorrogas_manager_insert
  on public.prorrogas for insert to authenticated
  with check (
    public.can_manage()
    and registrada_por = (select auth.uid())
    and public.can_access_cartera(cartera_id)
  );

drop policy if exists documentos_select_cartera on storage.objects;
drop policy if exists documentos_manager_insert on storage.objects;
drop policy if exists documentos_manager_update on storage.objects;
drop policy if exists documentos_admin_delete on storage.objects;
create policy documentos_select_cartera
  on storage.objects for select to authenticated
  using (
    bucket_id = 'documentos-identidad'
    and (
      public.can_manage()
      or (select public.current_user_cartera_id())::text
        = (storage.foldername(name))[1]
    )
  );
create policy documentos_manager_insert
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'documentos-identidad'
    and public.can_manage()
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
  )
  with check (
    bucket_id = 'documentos-identidad'
    and public.can_manage()
  );
create policy documentos_manager_delete
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'documentos-identidad'
    and public.can_manage()
  );

create or replace function public.reiniciar_control_caja()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cartera_id uuid;
begin
  if auth.uid() is null or not public.can_manage() then
    raise exception 'Solo un administrador o gestor puede reiniciar el control financiero.'
      using errcode = '42501';
  end if;

  select cartera.id into v_cartera_id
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

  perform set_config('app.reset_cash_control', 'on', true);
  delete from public.movimientos_caja where cartera_id = v_cartera_id;
  update public.control_caja
    set fecha_inicio = (now() at time zone 'America/New_York')::date,
        iniciado_en = now()
    where cartera_id = v_cartera_id;
end;
$$;

do $$
declare
  v_definition text;
  v_signature regprocedure;
  v_signatures regprocedure[] := array[
    'public.registrar_pago(uuid,uuid,text,text)'::regprocedure,
    'public.revertir_pago(uuid,text)'::regprocedure,
    'public.marcar_prestamo_incobrable(uuid)'::regprocedure
  ];
begin
  foreach v_signature in array v_signatures loop
    select pg_get_functiondef(v_signature) into v_definition;
    v_definition := regexp_replace(
      v_definition,
      'public\.is_admin\(\)[[:space:]]+or[[:space:]]+cartera_id[[:space:]]*=[[:space:]]*\(select public\.current_user_cartera_id\(\)\)',
      'public.can_access_cartera(cartera_id)',
      'g'
    );
    v_definition := regexp_replace(
      v_definition,
      'public\.is_admin\(\)[[:space:]]+or[[:space:]]+loan\.cartera_id[[:space:]]*=[[:space:]]*\(select public\.current_user_cartera_id\(\)\)',
      'public.can_access_cartera(loan.cartera_id)',
      'g'
    );
    if position('current_user_cartera_id' in v_definition) > 0 then
      raise exception 'No se pudo ampliar el acceso de cartera de la función %.', v_signature;
    end if;
    execute v_definition;
  end loop;

  v_signature :=
    'public.refinanciar_prestamo(uuid,uuid,uuid,numeric,numeric,smallint,integer,date,date,text,jsonb)'::regprocedure;
  select pg_get_functiondef(v_signature) into v_definition;
  v_definition := replace(
    v_definition,
    'p_cartera_id is distinct from (select public.current_user_cartera_id())',
    'not public.can_access_cartera(p_cartera_id)'
  );
  if position(
    'p_cartera_id is distinct from (select public.current_user_cartera_id())'
    in v_definition
  ) > 0 then
    raise exception 'No se pudo ampliar el acceso de cartera de la función de refinanciación.';
  end if;
  execute v_definition;
end;
$$;
