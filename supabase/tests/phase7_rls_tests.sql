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
 ('11111111-0000-0000-0000-000000000001','Content Mgr','department_manager',(select id from departments where code='content_creation')),
 ('11111111-0000-0000-0000-000000000002','Content Emp','employee',(select id from departments where code='content_creation')),
 ('11111111-0000-0000-0000-000000000003','Research Emp','employee',(select id from departments where code='market_research')),
 ('11111111-0000-0000-0000-000000000004','Finance Mgr','department_manager',(select id from departments where code='finance')),
 ('11111111-0000-0000-0000-000000000005','Sales Emp','employee',(select id from departments where code='sales'));
-- content
select pg_temp.t('content emp adds idea', pg_temp.w('11111111-0000-0000-0000-000000000002',$$insert into content_items(title) values('Lipgloss reel')$$),'ok=1');
select pg_temp.t('content emp cannot insert approved', pg_temp.w('11111111-0000-0000-0000-000000000002',$$insert into content_items(title,status) values('X','approved')$$),'ERR');
select pg_temp.t('content emp moves to review', pg_temp.w('11111111-0000-0000-0000-000000000002',$$update content_items set status='review'$$),'ok=1');
select pg_temp.t('content emp cannot approve', pg_temp.w('11111111-0000-0000-0000-000000000002',$$update content_items set status='approved'$$),'ERR');
select pg_temp.t('content mgr approves', pg_temp.w('11111111-0000-0000-0000-000000000001',$$update content_items set status='approved'$$),'ok=1');
select pg_temp.t('emp cannot edit approved', pg_temp.w('11111111-0000-0000-0000-000000000002',$$update content_items set caption='changed'$$),'ERR');
select pg_temp.t('sales emp sees no content', pg_temp.q('11111111-0000-0000-0000-000000000005','select * from content_items'),'rows=0');
select pg_temp.t('sales emp cannot add content', pg_temp.w('11111111-0000-0000-0000-000000000005',$$insert into content_items(title) values('Bad')$$),'ERR');
select pg_temp.t('finance mgr sees no content', pg_temp.q('11111111-0000-0000-0000-000000000004','select * from content_items'),'rows=0');
select pg_temp.t('outsider sees no content', pg_temp.q('11111111-0000-0000-0000-000000000006','select * from content_items'),'rows=0');
select pg_temp.t('content emp cannot delete', pg_temp.w('11111111-0000-0000-0000-000000000002',$$delete from content_items$$),'ok=0');
select pg_temp.t('created_by forced', (select (created_by='11111111-0000-0000-0000-000000000002')::text from content_items),'true');
-- competitors / research
select pg_temp.t('research emp adds competitor', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into competitors(name,instagram,website) values('Brand A','brand.a','https://a.com')$$),'ok=1');
select pg_temp.t('bad instagram handle rejected', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into competitors(name,instagram) values('B','bad handle!')$$),'ERR');
select pg_temp.t('javascript url rejected', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into competitors(name,website) values('B','javascript:alert(1)')$$),'ERR');
select pg_temp.t('research emp adds note', pg_temp.w('11111111-0000-0000-0000-000000000003',$$insert into research_notes(kind,title,body,competitor_id) select 'competitor','Pricing',' x',id from competitors$$),'ok=1');
select pg_temp.t('sales emp sees no research', pg_temp.q('11111111-0000-0000-0000-000000000005','select * from research_notes'),'rows=0');
select pg_temp.t('sales emp sees no competitors', pg_temp.q('11111111-0000-0000-0000-000000000005','select * from competitors'),'rows=0');
select pg_temp.t('sales emp cannot add note', pg_temp.w('11111111-0000-0000-0000-000000000005',$$insert into research_notes(title) values('Bad')$$),'ERR');
select pg_temp.t('outsider no competitors', pg_temp.q('11111111-0000-0000-0000-000000000006','select * from competitors'),'rows=0');
select pg_temp.t('research emp cannot delete competitor', pg_temp.w('11111111-0000-0000-0000-000000000003',$$delete from competitors$$),'ok=0');
select pg_temp.t('finance mgr reads research (bi/decision? no)', pg_temp.q('11111111-0000-0000-0000-000000000004','select * from research_notes'),'rows=0');
select pg_temp.t('owner sees all', pg_temp.q('cccccccc-0000-0000-0000-000000000003','select * from content_items'),'rows=1');
select pg_temp.t('owner deletes competitor', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$delete from competitors$$),'ok=1');
select pg_temp.t('note kept after competitor delete', (select (competitor_id is null)::text from research_notes),'true');
select pg_temp.t('anon no access', (select (has_table_privilege('anon','public.competitors','select') or has_table_privilege('anon','public.research_notes','select') or has_table_privilege('anon','public.content_items','select'))::text),'false');
select pg_temp.t('changes audited', (select (count(*)>=6)::text from audit_logs where table_name in ('competitors','research_notes','content_items')),'true');
select count(*) filter (where got=want) as pass, count(*) filter (where got<>want) as fail from res;
select n, name, got, want from res where got<>want;
rollback;
