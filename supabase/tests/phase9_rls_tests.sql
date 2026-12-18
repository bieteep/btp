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
insert into staff_members(user_id,full_name,role,department_id) values
 ('11111111-0000-0000-0000-000000000001','BI Mgr','department_manager',(select id from departments where code='business_intelligence')),
 ('11111111-0000-0000-0000-000000000002','Content Emp','employee',(select id from departments where code='business_intelligence')),
 ('11111111-0000-0000-0000-000000000003','Research Emp','employee',(select id from departments where code='decision_support')),
 ('11111111-0000-0000-0000-000000000004','Finance Mgr','department_manager',(select id from departments where code='finance')),
 ('11111111-0000-0000-0000-000000000005','Sales Emp','employee',(select id from departments where code='sales'));



select pg_temp.t('sales mgr no alerts fn needs staff', pg_temp.q('11111111-0000-0000-0000-000000000006',$$select 1 from (select public.corp_alerts() o) s where o is not null$$),'ERR');
select pg_temp.t('fixtures: stale order', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$insert into sales_orders(customer_name,subtotal,created_at) values('Old Order',10,now()-interval '2 days')$$),'ok=1');
select pg_temp.t('fixtures: stale case', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$insert into support_cases(customer_name,subject,created_at) values('Lina','Late',now()-interval '2 days')$$),'ok=1');
select pg_temp.t('fixtures: low stock', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$insert into inventory_items(name,price,cost,reorder_level) values('Gloss',7,3,5)$$),'ok=1');
select pg_temp.t('fixtures: pending approval', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$insert into approvals(department_id,kind,title) values((select id from departments where code='sales'),'budget','More budget')$$),'ok=1');
select set_config('request.jwt.claim.sub','cccccccc-0000-0000-0000-000000000003',true);
set local role authenticated;
create temp table al_owner as select public.corp_alerts() j;
reset role;
select set_config('request.jwt.claim.sub','11111111-0000-0000-0000-000000000005',true);
set local role authenticated;
create temp table al_sales as select public.corp_alerts() j;
reset role;
select set_config('request.jwt.claim.sub','11111111-0000-0000-0000-000000000004',true);
set local role authenticated;
create temp table al_fin as select public.corp_alerts() j;
reset role;
select pg_temp.t('owner sees approvals alert', (select (j::text like '%"approvals"%')::text from al_owner),'true');
select pg_temp.t('owner sees orders_stale', (select (j::text like '%orders_stale%')::text from al_owner),'true');
select pg_temp.t('owner sees low_stock', (select (j::text like '%low_stock%')::text from al_owner),'true');
select pg_temp.t('sales emp sees orders_stale', (select (j::text like '%orders_stale%')::text from al_sales),'true');
select pg_temp.t('sales emp sees support_stale', (select (j::text like '%support_stale%')::text from al_sales),'true');
select pg_temp.t('sales emp NOT approvals alert', (select (j::text like '%"approvals"%')::text from al_sales),'false');
select pg_temp.t('sales emp NOT low_stock', (select (j::text like '%low_stock%')::text from al_sales),'false');
select pg_temp.t('finance mgr sees low_stock', (select (j::text like '%low_stock%')::text from al_fin),'true');
select pg_temp.t('finance mgr NOT support alert', (select (j::text like '%support_stale%')::text from al_fin),'false');
select pg_temp.t('finance mgr NOT approvals alert', (select (j::text like '%"approvals"%')::text from al_fin),'false');
select pg_temp.t('anon cannot execute alerts', (has_function_privilege('anon','public.corp_alerts()','execute'))::text,'false');
-- reports
select pg_temp.t('owner saves report', pg_temp.q('cccccccc-0000-0000-0000-000000000003',$$select 1 from (select public.corp_save_report('weekly',current_date-7,current_date+1,'Weekly') o) s where o is not null$$),'rows=1');
select pg_temp.t('mgr cannot save report', pg_temp.q('11111111-0000-0000-0000-000000000001',$$select 1 from (select public.corp_save_report('weekly',current_date-7,current_date,'X') o) s where o is not null$$),'ERR');
select pg_temp.t('bi mgr cannot read reports', pg_temp.q('11111111-0000-0000-0000-000000000001','select * from reports'),'rows=0');
select pg_temp.t('finance mgr cannot read reports', pg_temp.q('11111111-0000-0000-0000-000000000004','select * from reports'),'rows=0');
select pg_temp.t('mgr cannot insert report directly', pg_temp.w('11111111-0000-0000-0000-000000000001',$$insert into reports(title,period_from,period_to) values('Bad',current_date,current_date)$$),'ERR');
select pg_temp.t('owner reads report', pg_temp.q('cccccccc-0000-0000-0000-000000000003','select * from reports'),'rows=1');
select pg_temp.t('report has profit metrics', (select (metrics ? 'profit' and metrics ? 'bi')::text from reports),'true');
select pg_temp.t('owner writes body', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$update reports set body='analysis'$$),'ok=1');
select pg_temp.t('owner deletes report', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$delete from reports$$),'ok=1');
select pg_temp.t('anon no reports access', (has_table_privilege('anon','public.reports','select'))::text,'false');
select pg_temp.t('report audited', (select (count(*)>=3)::text from audit_logs where table_name='reports'),'true');
select count(*) filter (where got=want) as pass, count(*) filter (where got<>want) as fail from res;
select n, name, got, want from res where got<>want;
rollback;
