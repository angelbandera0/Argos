select plan(5);

create temp table ctx (k text primary key, v uuid);
grant all on ctx to public;

insert into ctx values
  ('ana', tests.create_user('admin', 'pc-ana@test.dev')),
  ('dan', tests.create_user('admin', 'pc-dan@test.dev'));
insert into companies (id, name, code, founder_id) values
  ('00000000-0000-0000-0000-0000000000a1', 'Alfa', 'k7m2', (select v from ctx where k = 'ana')),
  ('00000000-0000-0000-0000-0000000000c3', 'Gamma', 'c3c3', (select v from ctx where k = 'ana')),
  ('00000000-0000-0000-0000-0000000000b2', 'Beta', 'b2b2', (select v from ctx where k = 'dan'));
insert into company_admins (company_id, admin_id, granted_by) values
  ('00000000-0000-0000-0000-0000000000a1', (select v from ctx where k = 'ana'), (select v from ctx where k = 'ana')),
  ('00000000-0000-0000-0000-0000000000c3', (select v from ctx where k = 'ana'), (select v from ctx where k = 'ana')),
  ('00000000-0000-0000-0000-0000000000b2', (select v from ctx where k = 'dan'), (select v from ctx where k = 'dan'));
insert into currencies (id, company_id, code, name, symbol, decimals, is_default) values ('00000000-0000-0000-0000-0000000000cc', '00000000-0000-0000-0000-0000000000c3', 'CUP', 'Peso', '$', 2, true);
insert into categories (id, company_id, name) values ('00000000-0000-0000-0000-0000000000ca', '00000000-0000-0000-0000-0000000000c3', 'Granos');
insert into products (id, company_id, category_id, name) values ('00000000-0000-0000-0000-0000000000e1', '00000000-0000-0000-0000-0000000000c3', '00000000-0000-0000-0000-0000000000ca', 'Arroz');

select tests.authenticate_as((select v from ctx where k = 'ana'));
insert into ctx values ('o1', public.create_pedido('[{"product_id":"00000000-0000-0000-0000-0000000000e1","dest":"warehouse","qty":5,"unit":"Saco","content":100}]', null, null, '00000000-0000-0000-0000-0000000000c3'));
select is((select company_id from pedidos where id = (select v from ctx where k = 'o1')), '00000000-0000-0000-0000-0000000000c3'::uuid, 'the order belongs to the requested company');
select is((select count(*)::int from pedido_lineas where order_id = (select v from ctx where k = 'o1')), 1, 'with its line');
select is((select currency_id from pedidos where id = (select v from ctx where k = 'o1')), '00000000-0000-0000-0000-0000000000cc'::uuid, 'and the default currency of the company');
select throws_ok($$select public.create_pedido('[{"product_id":"00000000-0000-0000-0000-0000000000e1","dest":"warehouse","qty":5,"unit":"Saco","content":100}]', null, null, '00000000-0000-0000-0000-0000000000b2')$$, '42501', 'FORBIDDEN', 'cannot order for a company you do not manage');
insert into ctx values ('o2', public.create_pedido('[{"product_id":"00000000-0000-0000-0000-0000000000e1","dest":"warehouse","qty":1,"unit":"Saco","content":100}]', null, null, '00000000-0000-0000-0000-0000000000c3', 500));
select is((select amount_given from pedido_costos where order_id = (select v from ctx where k = 'o2')), 500.00, 'stores the amount handed to the buyer');
select tests.clear_auth();

select * from finish();
