-- Orders consume the purchase bag; on confirmation only what was received counts for the requests.
create table public.pedido_linea_asignaciones (
  line_id uuid not null references public.pedido_lineas (id) on delete cascade,
  assignment_id uuid not null references public.solicitud_asignaciones (id) on delete cascade,
  company_id uuid not null references public.companies (id),
  qty_base numeric(14, 3) not null check (qty_base > 0),
  primary key (line_id, assignment_id)
);
create index pedido_linea_asignaciones_assignment_idx on public.pedido_linea_asignaciones (assignment_id);

alter table public.pedido_linea_asignaciones enable row level security;
create policy pedido_linea_asignaciones_select on public.pedido_linea_asignaciones for select to authenticated
using (app.is_company_admin(company_id));
revoke all on public.pedido_linea_asignaciones from anon, authenticated;
grant select on public.pedido_linea_asignaciones to authenticated;

-- Quantity of a to_buy decision already in an order (p_only_fulfilled: already received).
create function app.assignment_ordered(p_assignment uuid, p_only_fulfilled boolean default false)
returns numeric
language sql
stable
security definer
set search_path = pg_catalog
as $$
  select coalesce(sum(x.qty_base), 0)
  from public.pedido_linea_asignaciones x
  join public.pedido_lineas l on l.id = x.line_id
  join public.pedidos p on p.id = l.order_id
  where x.assignment_id = p_assignment
    and case when p_only_fulfilled then p.status = 'fulfilled' else p.status <> 'cancelled' end
$$;
revoke execute on function app.assignment_ordered(uuid, boolean) from public, anon;
grant execute on function app.assignment_ordered(uuid, boolean) to authenticated;

-- Links an order line to the oldest pending decisions of its product, per destination store.
create function app.link_bag(p_line uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  l public.pedido_lineas;
  o public.pedidos;
  t record;
  a record;
  v_left numeric;
  v_take numeric;
begin
  select * into l from public.pedido_lineas where id = p_line;
  select * into o from public.pedidos where id = l.order_id;
  if l.dest = 'warehouse' and l.assignment_id is null then
    return;
  end if;
  for t in
    select x.store_id, x.qty * l.content as qty from public.pedido_linea_tiendas x where x.line_id = l.id and x.kind = 'plan'
    union all
    select l.dest_store_id, l.qty * l.content
    where not exists (select 1 from public.pedido_linea_tiendas x where x.line_id = l.id and x.kind = 'plan')
  loop
    v_left := t.qty;
    for a in
      select s.id, s.qty_base - app.assignment_ordered(s.id) as pending
      from public.solicitud_asignaciones s
      join public.solicitud_lineas sl on sl.id = s.line_id
      join public.solicitudes r on r.id = sl.request_id
      where s.kind = 'to_buy' and s.company_id = l.company_id and sl.product_id = l.product_id
        and s.decided_at <= o.created_at
        and (l.assignment_id is null or s.id = l.assignment_id)
        and (t.store_id is null or r.store_id = t.store_id)
      order by s.decided_at, s.id
      for update of s
    loop
      exit when v_left <= 0;
      v_take := least(v_left, a.pending);
      if v_take > 0 then
        insert into public.pedido_linea_asignaciones (line_id, assignment_id, company_id, qty_base)
        values (l.id, a.id, l.company_id, v_take)
        on conflict (line_id, assignment_id) do update set qty_base = public.pedido_linea_asignaciones.qty_base + excluded.qty_base;
        v_left := v_left - v_take;
      end if;
    end loop;
  end loop;
end;
$$;
revoke execute on function app.link_bag(uuid) from public, anon, authenticated;

-- On fulfilment each link shrinks to what was actually received; the rest returns to the bag.
create function app.settle_bag()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog
as $$
declare
  l public.pedido_lineas;
  x record;
  v_left jsonb;
  v_key text;
  v_take numeric;
begin
  for l in select * from public.pedido_lineas where order_id = new.id loop
    if l.dest = 'direct' then
      select coalesce(jsonb_object_agg(store_id, qty * l.content), '{}') into v_left
      from public.pedido_linea_tiendas where line_id = l.id and kind = 'received';
    else
      v_left := jsonb_build_object(coalesce(l.dest_store_id::text, 'warehouse'), coalesce(l.qty_received, 0) * l.content);
    end if;
    for x in
      select k.assignment_id, k.qty_base, r.store_id
      from public.pedido_linea_asignaciones k
      join public.solicitud_asignaciones s on s.id = k.assignment_id
      join public.solicitud_lineas sl on sl.id = s.line_id
      join public.solicitudes r on r.id = sl.request_id
      where k.line_id = l.id
      order by s.decided_at, s.id
    loop
      v_key := case when l.dest = 'warehouse' then 'warehouse' else x.store_id::text end;
      v_take := least(x.qty_base, coalesce((v_left ->> v_key)::numeric, 0));
      if v_take > 0 then
        update public.pedido_linea_asignaciones set qty_base = v_take where line_id = l.id and assignment_id = x.assignment_id;
        v_left := jsonb_set(v_left, array[v_key], to_jsonb((v_left ->> v_key)::numeric - v_take));
      else
        delete from public.pedido_linea_asignaciones where line_id = l.id and assignment_id = x.assignment_id;
      end if;
    end loop;
  end loop;
  return null;
end;
$$;

create trigger pedidos_settle_bag after update of status on public.pedidos
  for each row when (new.status = 'fulfilled' and old.status <> 'fulfilled') execute function app.settle_bag();

create or replace view public.bolsa_por_comprar with (security_invoker = true) as
select l.company_id, l.product_id, s.store_id, sum(a.qty_base - app.assignment_ordered(a.id))::numeric(14, 3) as qty_base, count(*)::int as decisions
from public.solicitud_asignaciones a
join public.solicitud_lineas l on l.id = a.line_id
join public.solicitudes s on s.id = l.request_id
where a.kind = 'to_buy' and a.qty_base > app.assignment_ordered(a.id)
group by l.company_id, l.product_id, s.store_id;

drop function app.ordered_assignment_ids();

create or replace view public.solicitud_linea_estado with (security_invoker = true) as
select l.id as line_id, l.request_id, l.company_id, l.qty_base,
  coalesce(a.assigned, 0)::numeric(14, 3) as assigned,
  case
    when coalesce(a.assigned, 0) = 0 then 'new'
    when a.assigned < l.qty_base then 'in_progress'
    when a.to_buy then 'to_buy'
    when a.pending then 'pending'
    when a.fulfilled then 'fulfilled'
    else 'rejected'
  end as status
from public.solicitud_lineas l
left join (
  select x.line_id, sum(x.qty_base) as assigned,
    bool_or(x.kind = 'to_buy' and x.qty_base > app.assignment_ordered(x.id, true)) as to_buy,
    bool_or(x.kind = 'pending') as pending,
    bool_or(x.kind = 'fulfilled' or (x.kind = 'to_buy' and x.qty_base <= app.assignment_ordered(x.id, true))) as fulfilled
  from public.solicitud_asignaciones x group by x.line_id
) a on a.line_id = l.id;

CREATE OR REPLACE FUNCTION public.create_pedido(p_lines jsonb, p_currency uuid DEFAULT NULL::uuid, p_note text DEFAULT NULL::text, p_company uuid DEFAULT NULL::uuid)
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

  insert into public.pedidos (company_id, status, currency_id, note, created_by)
  values (v_company, 'open', coalesce(p_currency, (select c.id from public.currencies c
    where c.company_id = v_company and c.is_default and c.active and c.deleted_at is null)), nullif(trim(p_note), ''), auth.uid()) returning id into v_id;
  insert into public.pedido_eventos (company_id, order_id, kind, actor) values (v_company, v_id, 'created', auth.uid());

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

-- Existing orders: link them, then settle the ones already fulfilled.
do $$
declare
  r record;
begin
  for r in select l.id from public.pedido_lineas l join public.pedidos p on p.id = l.order_id
    where p.status <> 'cancelled' order by p.created_at, l.id loop
    perform app.link_bag(r.id);
  end loop;
end;
$$;
create trigger pedidos_settle_backfill after update of note on public.pedidos
  for each row when (new.status = 'fulfilled') execute function app.settle_bag();
update public.pedidos set note = note where status = 'fulfilled';
drop trigger pedidos_settle_backfill on public.pedidos;
