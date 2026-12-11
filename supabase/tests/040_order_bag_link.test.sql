select plan(6);

create temp table ctx (k text primary key, v uuid);
grant all on ctx to public;

insert into ctx values ('ana', tests.create_user('admin', 'bl-ana@test.dev'));
insert into companies (id, name, code, founder_id) values
  ('00000000-0000-0000-0000-0000000000a1', 'Alfa', 'k7m2', (select v from ctx where k = 'ana'));
insert into company_admins (company_id, admin_id, granted_by) values
  ('00000000-0000-0000-0000-0000000000a1', (select v from ctx where k = 'ana'), (select v from ctx where k = 'ana'));
insert into sites (id, company_id, name) values ('00000000-0000-0000-0000-0000000000c1', '00000000-0000-0000-0000-0000000000a1', 'Norte');
insert into stores (id, company_id, site_id, name) values ('00000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000c1', 'Tienda 1');
insert into categories (id, company_id, name) values ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-0000000000a1', 'Granos');
insert into products (id, company_id, category_id, name) values ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000ca', 'Arroz');
insert into solicitudes (id, company_id, store_id) values ('00000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000f1');
insert into solicitud_lineas (id, company_id, request_id, product_id, qty, unit, qty_base) values
  ('00000000-0000-0000-0000-0000000000a9', '00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000b1', '00000000-0000-0000-0000-0000000000e1', 10, 'base', 10);
insert into solicitud_asignaciones (company_id, line_id, kind, qty_base, decided_at) values
  ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000a9', 'to_buy', 10, now() - interval '1 hour');

select tests.authenticate_as((select v from ctx where k = 'ana'));
insert into ctx values ('o1', public.create_pedido('[{"product_id":"00000000-0000-0000-0000-0000000000e1","dest":"store","store_id":"00000000-0000-0000-0000-0000000000f1","qty":10,"unit":"base","content":1}]', null, null, '00000000-0000-0000-0000-0000000000a1'));
select is((select count(*)::int from bolsa_por_comprar where company_id = '00000000-0000-0000-0000-0000000000a1'), 0, 'ordered quantity leaves the bag');
select is((select status from solicitud_estado where request_id = '00000000-0000-0000-0000-0000000000b1'), 'to_buy', 'still to buy while the order is open');
select tests.clear_auth();

update pedido_lineas set qty_received = 8 where order_id = (select v from ctx where k = 'o1');
update pedidos set status = 'fulfilled' where id = (select v from ctx where k = 'o1');
select is((select qty_base from bolsa_por_comprar where company_id = '00000000-0000-0000-0000-0000000000a1'), 2.000, 'the shortage returns to the bag');
select is((select status from solicitud_estado where request_id = '00000000-0000-0000-0000-0000000000b1'), 'to_buy', 'partly received stays to buy');

select tests.authenticate_as((select v from ctx where k = 'ana'));
insert into ctx values ('o2', public.create_pedido('[{"product_id":"00000000-0000-0000-0000-0000000000e1","dest":"store","store_id":"00000000-0000-0000-0000-0000000000f1","qty":2,"unit":"base","content":1}]', null, null, '00000000-0000-0000-0000-0000000000a1'));
select tests.clear_auth();
update pedido_lineas set qty_received = 2 where order_id = (select v from ctx where k = 'o2');
update pedidos set status = 'fulfilled' where id = (select v from ctx where k = 'o2');
select is((select count(*)::int from bolsa_por_comprar where company_id = '00000000-0000-0000-0000-0000000000a1'), 0, 'nothing left to buy');
select is((select status from solicitud_estado where request_id = '00000000-0000-0000-0000-0000000000b1'), 'fulfilled', 'the request is fulfilled');

select * from finish();
