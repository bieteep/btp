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


select pg_temp.t('sales order fixture', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$insert into sales_orders(customer_name,phone,subtotal,discount,channel,items) values('Lina','0791234567',20,2,'whatsapp','[{"name":"Blush","qty":2,"price":10}]'),('Lina','0791234567',10,0,'instagram','[{"name":"Gloss","qty":1,"price":10}]')$$),'ok=2');
select pg_temp.t('bi emp reads bi', pg_temp.q('11111111-0000-0000-0000-000000000002',$$select 1 from (select public.corp_bi(current_date-30,current_date) o) s where o is not null$$),'rows=1');
select pg_temp.t('revenue correct (28)', (select ((select set_config('request.jwt.claim.sub','cccccccc-0000-0000-0000-000000000003',true)) is not null)::text),'true');
select set_config('request.jwt.claim.sub','cccccccc-0000-0000-0000-000000000003',true);
set local role authenticated;
create temp table bi_out as select public.corp_bi(current_date-30,current_date) j;
reset role;
select pg_temp.t('revenue = 28', (select (j->>'revenue') from bi_out),'28.00');
select pg_temp.t('2 orders', (select (j->>'orders') from bi_out),'2');
select pg_temp.t('top product Blush qty 2', (select j->'top_products'->0->>'qty' from bi_out),'2');
select pg_temp.t('repeat buyer detected', (select j->'customers'->>'repeat' from bi_out),'1');
select pg_temp.t('sales emp forbidden bi', pg_temp.q('11111111-0000-0000-0000-000000000005',$$select 1 from (select public.corp_bi(current_date-30,current_date) o) s where o is not null$$),'ERR');
select pg_temp.t('outsider forbidden bi', pg_temp.q('11111111-0000-0000-0000-000000000006',$$select 1 from (select public.corp_bi(current_date-30,current_date) o) s where o is not null$$),'ERR');
select pg_temp.t('finance mgr reads bi', pg_temp.q('11111111-0000-0000-0000-000000000004',$$select 1 from (select public.corp_bi(current_date-30,current_date) o) s where o is not null$$),'rows=1');
select pg_temp.t('bad range rejected', pg_temp.q('11111111-0000-0000-0000-000000000002',$$select 1 from (select public.corp_bi(current_date,current_date-5) o) s where o is not null$$),'ERR');
select pg_temp.t('range > 1y rejected', pg_temp.q('cccccccc-0000-0000-0000-000000000003',$$select 1 from (select public.corp_bi(current_date-400,current_date) o) s where o is not null$$),'ERR');
select pg_temp.t('anon cannot execute bi', (has_function_privilege('anon','public.corp_bi(date,date)','execute'))::text,'false');
select pg_temp.t('bi emp cannot add decision (needs reports.write)', pg_temp.w('11111111-0000-0000-0000-000000000002',$$insert into decisions(title) values('Nope')$$),'ERR');
select pg_temp.t('bi mgr adds decision', pg_temp.w('11111111-0000-0000-0000-000000000001',$$insert into decisions(title,context) values('Raise ad budget?','x')$$),'ok=1');
select pg_temp.t('bi mgr updates decision', pg_temp.w('11111111-0000-0000-0000-000000000001',$$update decisions set status='decided',chosen='yes'$$),'ok=1');
select pg_temp.t('sales emp no decisions', pg_temp.q('11111111-0000-0000-0000-000000000005','select * from decisions'),'rows=0');
select pg_temp.t('sales emp cannot add decision', pg_temp.w('11111111-0000-0000-0000-000000000005',$$insert into decisions(title) values('Bad')$$),'ERR');
select pg_temp.t('bi emp cannot delete decision', pg_temp.w('11111111-0000-0000-0000-000000000002',$$delete from decisions$$),'ok=0');
select pg_temp.t('owner sees decision', pg_temp.q('cccccccc-0000-0000-0000-000000000003','select * from decisions'),'rows=1');
select pg_temp.t('anon no decisions access', (has_table_privilege('anon','public.decisions','select'))::text,'false');
select pg_temp.t('decision audited', (select (count(*)>=2)::text from audit_logs where table_name='decisions'),'true');
select count(*) filter (where got=want) as pass, count(*) filter (where got<>want) as fail from res;
select n, name, got, want from res where got<>want;
rollback;
