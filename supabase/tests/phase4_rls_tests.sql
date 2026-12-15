\set ON_ERROR_STOP off
begin;
create temp table res(n serial, name text, got text, want text);
create or replace function pg_temp.q(uid uuid, sql text) returns text language plpgsql as $f$
declare c int; begin perform set_config('request.jwt.claim.sub', uid::text, true); set local role authenticated;
  begin execute 'select count(*) from ('||sql||') s' into c; reset role; return 'rows='||c; exception when others then reset role; return 'ERR'; end; end $f$;
create or replace function pg_temp.w(uid uuid, sql text) returns text language plpgsql as $f$
declare c int; begin perform set_config('request.jwt.claim.sub', uid::text, true); set local role authenticated;
  begin execute sql; get diagnostics c = row_count; reset role; return 'ok='||c; exception when others then reset role; return 'ERR'; end; end $f$;
create or replace function pg_temp.t(name text, got text, want text) returns void language sql as $$ insert into res(name,got,want) values(name,got,want) $$;
insert into auth.users(id,email,email_confirmed_at) select ('11111111-0000-0000-0000-00000000000'||i)::uuid, 'u'||i||'@x.t', now() from generate_series(1,6) i;
-- 1 sales mgr, 2 sales emp, 3 cs emp, 4 finance mgr, 5 marketing emp, 6 outsider
insert into staff_members(user_id,full_name,role,department_id) values
 ('11111111-0000-0000-0000-000000000001','Sales Mgr','department_manager',(select id from departments where code='sales')),
 ('11111111-0000-0000-0000-000000000002','Sales Emp','employee',(select id from departments where code='sales')),
 ('11111111-0000-0000-0000-000000000003','CS Emp','employee',(select id from departments where code='customer_service')),
 ('11111111-0000-0000-0000-000000000004','Fin Mgr','department_manager',(select id from departments where code='finance')),
 ('11111111-0000-0000-0000-000000000005','Mkt Emp','employee',(select id from departments where code='marketing'));
-- leads
select pg_temp.t('sales emp adds lead', pg_temp.w('11111111-0000-0000-0000-000000000002',$$insert into leads(name,phone,source) values('Lina','0791234567','instagram')$$),'ok=1');
select pg_temp.t('cs emp adds lead', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into leads(name) values('Noor')$$),'ok=1');
select pg_temp.t('marketing emp cannot add lead', pg_temp.w('11111111-0000-0000-0000-000000000005',$$insert into leads(name) values('Bad')$$),'ERR');
select pg_temp.t('marketing emp sees no leads', pg_temp.q('11111111-0000-0000-0000-000000000005','select * from leads'),'rows=0');
select pg_temp.t('outsider sees no leads', pg_temp.q('11111111-0000-0000-0000-000000000006','select * from leads'),'rows=0');
select pg_temp.t('finance mgr sees no leads', pg_temp.q('11111111-0000-0000-0000-000000000004','select * from leads'),'rows=0');
select pg_temp.t('sales emp sees leads', pg_temp.q('11111111-0000-0000-0000-000000000002','select * from leads'),'rows=2');
select pg_temp.t('sales emp moves stage', pg_temp.w('11111111-0000-0000-0000-000000000002',$$update leads set stage='contacted' where name='Lina'$$),'ok=1');
select pg_temp.t('bad phone rejected', pg_temp.w('11111111-0000-0000-0000-000000000002',$$insert into leads(name,phone) values('Bad','abc')$$),'ERR');
select pg_temp.t('sales emp cannot delete lead', pg_temp.w('11111111-0000-0000-0000-000000000002',$$delete from leads$$),'ok=0');
select pg_temp.t('sales mgr deletes lead', pg_temp.w('11111111-0000-0000-0000-000000000001',$$delete from leads where name='Noor'$$),'ok=1');
-- sales orders
select pg_temp.t('sales emp cannot create order (no orders.write)', pg_temp.w('11111111-0000-0000-0000-000000000002',$$insert into sales_orders(customer_name,subtotal) values('Lina',20)$$),'ERR');
select pg_temp.t('sales mgr creates order', pg_temp.w('11111111-0000-0000-0000-000000000001',$$insert into sales_orders(customer_name,subtotal,discount,delivery_fee,total,order_no) values('Lina',20,2,3,999,'FORGED')$$),'ok=1');
select pg_temp.t('server computes total', (select total::text from sales_orders limit 1),'21.00');
select pg_temp.t('server assigns order_no', (select (order_no like 'W-%')::text from sales_orders limit 1),'true');
select pg_temp.t('discount > subtotal rejected', pg_temp.w('11111111-0000-0000-0000-000000000001',$$insert into sales_orders(customer_name,subtotal,discount) values('X',5,9)$$),'ERR');
select pg_temp.t('negative fee rejected', pg_temp.w('11111111-0000-0000-0000-000000000001',$$insert into sales_orders(customer_name,subtotal,delivery_fee) values('X',5,-1)$$),'ERR');
select pg_temp.t('sales emp reads orders', pg_temp.q('11111111-0000-0000-0000-000000000002','select * from sales_orders'),'rows=1');
select pg_temp.t('marketing emp reads no orders', pg_temp.q('11111111-0000-0000-0000-000000000005','select * from sales_orders'),'rows=0');
select pg_temp.t('mgr updates status and total recomputed', pg_temp.w('11111111-0000-0000-0000-000000000001',$$update sales_orders set status='confirmed', discount=5, total=1, order_no='HACK'$$),'ok=1');
select pg_temp.t('total recomputed after update', (select total::text from sales_orders),'18.00');
select pg_temp.t('order_no immutable', (select (order_no like 'W-%')::text from sales_orders),'true');
select pg_temp.t('sales mgr cannot delete order', pg_temp.w('11111111-0000-0000-0000-000000000001',$$delete from sales_orders$$),'ok=0');
select pg_temp.t('finance mgr reads orders', pg_temp.q('11111111-0000-0000-0000-000000000004','select * from sales_orders'),'rows=1');
select pg_temp.t('finance mgr cannot edit orders', pg_temp.w('11111111-0000-0000-0000-000000000004',$$update sales_orders set status='cancelled'$$),'ok=0');
-- support
select pg_temp.t('cs emp opens case', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into support_cases(customer_name,subject) values('Lina','Late delivery')$$),'ok=1');
select pg_temp.t('sales emp sees case', pg_temp.q('11111111-0000-0000-0000-000000000002','select * from support_cases'),'rows=1');
select pg_temp.t('marketing emp sees no cases', pg_temp.q('11111111-0000-0000-0000-000000000005','select * from support_cases'),'rows=0');
select pg_temp.t('cs emp resolves case', pg_temp.w('11111111-0000-0000-0000-000000000003',$$update support_cases set status='resolved'$$),'ok=1');
select pg_temp.t('resolved_at stamped', (select (resolved_at is not null)::text from support_cases),'true');
select pg_temp.t('cs emp reopens case', pg_temp.w('11111111-0000-0000-0000-000000000003',$$update support_cases set status='open'$$),'ok=1');
select pg_temp.t('reopen clears resolved_at', (select (resolved_at is null)::text from support_cases),'true');
select pg_temp.t('cs emp cannot delete case', pg_temp.w('11111111-0000-0000-0000-000000000003',$$delete from support_cases$$),'ok=0');
select pg_temp.t('owner leads', pg_temp.q('cccccccc-0000-0000-0000-000000000003','select * from leads'),'rows=1');
select pg_temp.t('owner orders', pg_temp.q('cccccccc-0000-0000-0000-000000000003','select * from sales_orders'),'rows=1');
select pg_temp.t('owner deletes order', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$delete from sales_orders$$),'ok=1');
select pg_temp.t('anon has no table access', (select (has_table_privilege('anon','public.leads','select') or has_table_privilege('anon','public.sales_orders','select') or has_table_privilege('anon','public.support_cases','select'))::text),'false');
select pg_temp.t('changes audited', (select (count(*)>=8)::text from audit_logs where table_name in ('leads','sales_orders','support_cases')),'true');
select pg_temp.t('old store orders hidden from sales mgr', pg_temp.q('11111111-0000-0000-0000-000000000001','select * from orders'),'rows=0');
select count(*) filter (where got=want) as pass, count(*) filter (where got<>want) as fail from res;
select n, name, got, want from res where got<>want;
rollback;
