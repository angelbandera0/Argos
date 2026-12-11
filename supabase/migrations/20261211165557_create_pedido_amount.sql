-- R-07: the order carries the amount handed to the buyer.
drop function public.create_pedido(jsonb, uuid, text, uuid);

CREATE OR REPLACE FUNCTION public.create_pedido(p_lines jsonb, p_currency uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text, p_company uuid DEFAULT NULL::uuid, p_amount_given numeric DEFAULT NULL::numeric)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog'
AS $function$
declare
  v_company uuid := coalesce(p_company, (select app.operator_company()));
  v_id uuid;
  v_line uuid;
  v_dest text;
  v_store uuid;
  v_asg uuid;
  v_sum numeric;
  v_qty numeric;
  e jsonb;
  t jsonb;
begin
  if v_company is null then
    select p.company_id into v_company from public.profiles p where p.id = auth.uid();
  end if;
  if v_company is null then
    select ca.company_id into v_company from public.company_admins ca where ca.admin_id = auth.uid() limit 1;
  end if;
  if not (app.is_company_admin(v_company) or app.has_special_warehouse('build_orders', v_company)) then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then
    raise exception 'INVALID_LINES';
  end if;
  if p_amount_given < 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  insert into public.pedidos (company_id, status, currency_id, note, created_by)
  values (v_company, 'open', coalesce(p_currency, (select c.id from public.currencies c
    where c.company_id = v_company and c.is_default and c.active and c.deleted_at is null)), nullif(trim(p_note), ''), auth.uid()) returning id into v_id;
  insert into public.pedido_eventos (company_id, order_id, kind, actor) values (v_company, v_id, 'created', auth.uid());
  if p_amount_given is not null then
    insert into public.pedido_costos (order_id, company_id, amount_given) values (v_id, v_company, p_amount_given);
  end if;

  for e in select * from jsonb_array_elements(p_lines) loop
    v_dest := e ->> 'dest';
    v_store := nullif(e ->> 'store_id', '')::uuid;
    v_asg := nullif(e ->> 'assignment_id', '')::uuid;
    v_qty := (e ->> 'qty')::numeric;
    if v_dest not in ('warehouse', 'store', 'direct') or v_qty is null or v_qty <= 0 then
      raise exception 'INVALID_LINES';
    end if;
    if v_asg is not null and not exists (
      select 1 from public.solicitud_asignaciones a join public.solicitud_lineas l on l.id = a.line_id
      where a.id = v_asg and a.kind = 'to_buy' and a.company_id = v_company and l.product_id = (e ->> 'product_id')::uuid
    ) then
      raise exception 'INVALID_ASSIGNMENT';
    end if;
    if v_asg is not null and exists (select 1 from public.pedido_lineas pl where pl.assignment_id = v_asg) then
      raise exception 'ASSIGNMENT_ALREADY_ORDERED';
    end if;
    insert into public.pedido_lineas (company_id, order_id, product_id, dest, dest_store_id, qty, unit, content, assignment_id)
    values (v_company, v_id, (e ->> 'product_id')::uuid, v_dest, case when v_dest = 'store' then v_store end,
      v_qty, e ->> 'unit', (e ->> 'content')::numeric, v_asg)
    returning id into v_line;
    if e ? 'plan' and jsonb_array_length(e -> 'plan') > 0 then
      if v_dest = 'store' then
        raise exception 'INVALID_PLAN';
      end if;
      select coalesce(sum((t2 ->> 'qty')::numeric), 0) into v_sum from jsonb_array_elements(e -> 'plan') t2;
      if v_sum <> v_qty then
        raise exception 'PLAN_MISMATCH';
      end if;
      for t in select * from jsonb_array_elements(e -> 'plan') loop
        insert into public.pedido_linea_tiendas (company_id, line_id, store_id, kind, qty)
        values (v_company, v_line, (t ->> 'store_id')::uuid, 'plan', (t ->> 'qty')::numeric);
      end loop;
    end if;
    perform app.link_bag(v_line);
  end loop;
  return v_id;
end;
$function$;

revoke execute on function public.create_pedido(jsonb, uuid, text, uuid, numeric) from public, anon;
grant execute on function public.create_pedido(jsonb, uuid, text, uuid, numeric) to authenticated;
