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
-- 1 sales mgr, 2 sales emp, 3 ops mgr, 4 finance mgr, 5 marketing emp
insert into staff_members(user_id,full_name,role,department_id) values
 ('11111111-0000-0000-0000-000000000001','Sales Mgr','department_manager',(select id from departments where code='sales')),
 ('11111111-0000-0000-0000-000000000002','Sales Emp','employee',(select id from departments where code='sales')),
 ('11111111-0000-0000-0000-000000000003','Ops Mgr','department_manager',(select id from departments where code='operations')),
 ('11111111-0000-0000-0000-000000000004','Fin Mgr','department_manager',(select id from departments where code='finance')),
 ('11111111-0000-0000-0000-000000000005','Mkt Emp','employee',(select id from departments where code='marketing'));
-- items
select pg_temp.t('ops mgr adds item (stock forced 0)', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into inventory_items(name,cost,price,stock) values('Blush',3,7,99)$$),'ok=1');
select pg_temp.t('stock forced to 0', (select stock::text from inventory_items where name='Blush'),'0');
select pg_temp.t('marketing emp cannot add item', pg_temp.w('11111111-0000-0000-0000-000000000005',$$insert into inventory_items(name) values('Bad')$$),'ERR');
select pg_temp.t('sales emp cannot add item (no inventory.write)', pg_temp.w('11111111-0000-0000-0000-000000000002',$$insert into inventory_items(name) values('Bad')$$),'ERR');
select pg_temp.t('negative cost rejected', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into inventory_items(name,cost) values('Neg',-1)$$),'ERR');
select pg_temp.t('direct stock edit blocked', pg_temp.w('11111111-0000-0000-0000-000000000003',$$update inventory_items set stock=500$$),'ERR');
select pg_temp.t('price edit allowed', pg_temp.w('11111111-0000-0000-0000-000000000003',$$update inventory_items set price=8$$),'ok=1');
-- movements
select pg_temp.t('opening stock', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into stock_movements(item_id,qty,reason) select id,10,'opening' from inventory_items$$),'ok=1');
select pg_temp.t('stock is 10', (select stock::text from inventory_items),'10');
select pg_temp.t('purchase updates cost', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into stock_movements(item_id,qty,reason,unit_cost) select id,5,'purchase',4 from inventory_items$$),'ok=1');
select pg_temp.t('stock 15 cost 4', (select stock||'/'||cost from inventory_items),'15/4.00');
select pg_temp.t('cannot go negative via damage', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into stock_movements(item_id,qty,reason) select id,-100,'damage' from inventory_items$$),'ERR');
select pg_temp.t('stock unchanged after refusal', (select stock::text from inventory_items),'15');
select pg_temp.t('user cannot forge sale movement', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into stock_movements(item_id,qty,reason) select id,-1,'sale' from inventory_items$$),'ERR');
select pg_temp.t('wrong sign rejected', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into stock_movements(item_id,qty,reason) select id,-1,'purchase' from inventory_items$$),'ERR');
select pg_temp.t('movements immutable (update)', pg_temp.w('11111111-0000-0000-0000-000000000003',$$update stock_movements set qty=99$$),'ERR');
select pg_temp.t('movements immutable (delete)', pg_temp.w('11111111-0000-0000-0000-000000000003',$$delete from stock_movements$$),'ERR');
select pg_temp.t('marketing emp sees no items', pg_temp.q('11111111-0000-0000-0000-000000000005','select * from inventory_items'),'rows=0');
select pg_temp.t('sales emp reads items', pg_temp.q('11111111-0000-0000-0000-000000000002','select * from inventory_items'),'rows=1');
-- orders from inventory
select pg_temp.t('sales mgr creates order from lines', pg_temp.q('11111111-0000-0000-0000-000000000001',format($$select public.corp_create_order('Lina','0791234567','Amman','whatsapp','cash',null,%L::jsonb,1,2) o where true$$, (select jsonb_build_array(jsonb_build_object('item_id',id,'qty',3))::text from inventory_items))),'rows=1');
select pg_temp.t('stock deducted to 12', (select stock::text from inventory_items),'12');
select pg_temp.t('order totals: 3x8=24 -1 +2 = 25', (select total::text from sales_orders),'25.00');
select pg_temp.t('sale movement snapshots cost 4', (select unit_cost::text from stock_movements where reason='sale'),'4.00');
select pg_temp.t('sales emp cannot create order', pg_temp.q('11111111-0000-0000-0000-000000000002',format($$select public.corp_create_order('X',null,null,'whatsapp',null,null,%L::jsonb) o$$, (select jsonb_build_array(jsonb_build_object('item_id',id,'qty',1))::text from inventory_items))),'ERR');
select pg_temp.t('oversell refused and nothing changes', pg_temp.q('11111111-0000-0000-0000-000000000001',format($$select public.corp_create_order('Big',null,null,'whatsapp',null,null,%L::jsonb) o$$, (select jsonb_build_array(jsonb_build_object('item_id',id,'qty',50))::text from inventory_items))),'ERR');
select pg_temp.t('stock still 12', (select stock::text from inventory_items),'12');
select pg_temp.t('orders still 1', (select count(*)::text from sales_orders),'1');
select pg_temp.t('zero qty refused', pg_temp.q('11111111-0000-0000-0000-000000000001',format($$select public.corp_create_order('Z',null,null,'whatsapp',null,null,%L::jsonb) o$$, (select jsonb_build_array(jsonb_build_object('item_id',id,'qty',0))::text from inventory_items))),'ERR');
-- cancel restock exactly once
select pg_temp.t('cancel order', pg_temp.w('11111111-0000-0000-0000-000000000001',$$update sales_orders set status='cancelled'$$),'ok=1');
select pg_temp.t('stock restored to 15', (select stock::text from inventory_items),'15');
select pg_temp.t('update again does not double restock', pg_temp.w('11111111-0000-0000-0000-000000000001',$$update sales_orders set status='cancelled', notes='again'$$),'ok=1');
select pg_temp.t('stock still 15', (select stock::text from inventory_items),'15');
select pg_temp.t('cannot reopen cancelled order', pg_temp.w('11111111-0000-0000-0000-000000000001',$$update sales_orders set status='new'$$),'ERR');
-- finance
select pg_temp.t('mgr cannot add expense', pg_temp.w('11111111-0000-0000-0000-000000000004',$$insert into expenses(category,amount) values('ads',10)$$),'ERR');
select pg_temp.t('owner adds expense', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$insert into expenses(category,amount) values('ads',10)$$),'ok=1');
select pg_temp.t('finance mgr reads expenses', pg_temp.q('11111111-0000-0000-0000-000000000004','select * from expenses'),'rows=1');
select pg_temp.t('sales mgr cannot read expenses', pg_temp.q('11111111-0000-0000-0000-000000000001','select * from expenses'),'rows=0');
select pg_temp.t('zero expense rejected', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$insert into expenses(category,amount) values('ads',0)$$),'ERR');
-- a fresh order for profit numbers
select pg_temp.t('second order', pg_temp.q('11111111-0000-0000-0000-000000000001',format($$select public.corp_create_order('Noor',null,null,'whatsapp',null,null,%L::jsonb) o$$, (select jsonb_build_array(jsonb_build_object('item_id',id,'qty',2))::text from inventory_items))),'rows=1');
create temp table pr(r jsonb);
grant all on pr to authenticated;
select pg_temp.t('owner runs profit', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$insert into pr select public.corp_profit(current_date-1,current_date+1)$$),'ok=1');
select pg_temp.t('profit: revenue 16 cogs 8 exp 10 net -2', (select (r->>'revenue')||'/'||(r->>'cogs')||'/'||(r->>'expenses')||'/'||(r->>'net_profit') from pr),'16.00/8.00/10.00/-2.00');
select pg_temp.t('inventory value 13x4=52', (select r->>'inventory_value' from pr),'52.00');
select pg_temp.t('sales mgr cannot run profit', pg_temp.q('11111111-0000-0000-0000-000000000001','select 1 from (select public.corp_profit(current_date,current_date) r) s where r is not null'),'ERR');
select pg_temp.t('finance mgr can run profit', pg_temp.q('11111111-0000-0000-0000-000000000004','select 1 from (select public.corp_profit(current_date,current_date) r) s where r is not null'),'rows=1');
select pg_temp.t('anon has no access', (select (has_table_privilege('anon','public.inventory_items','select') or has_table_privilege('anon','public.stock_movements','select') or has_table_privilege('anon','public.expenses','select'))::text),'false');
select pg_temp.t('audited', (select (count(*)>=5)::text from audit_logs where table_name in ('inventory_items','expenses','stock_movements')),'true');
select count(*) filter (where got=want) as pass, count(*) filter (where got<>want) as fail from res;
select n, name, got, want from res where got<>want;
rollback;
