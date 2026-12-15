-- Phase 3 access tests. Runs in a transaction and rolls back.
\set ON_ERROR_STOP off
begin;
create temp table res(n serial, name text, got text, want text);
create or replace function pg_temp.q(uid uuid, sql text) returns text language plpgsql as $f$
declare c int; begin
  perform set_config('request.jwt.claim.sub', uid::text, true);
  set local role authenticated;
  begin execute 'select count(*) from ('||sql||') s' into c; reset role; return 'rows='||c;
  exception when others then reset role; return 'ERR'; end; end $f$;
create or replace function pg_temp.w(uid uuid, sql text) returns text language plpgsql as $f$
declare c int; begin
  perform set_config('request.jwt.claim.sub', uid::text, true);
  set local role authenticated;
  begin execute sql; get diagnostics c = row_count; reset role; return 'ok='||c;
  exception when others then reset role; return 'ERR'; end; end $f$;

insert into auth.users(id,email,email_confirmed_at) values
 ('11111111-0000-0000-0000-000000000001','m1@x.t',now()),('11111111-0000-0000-0000-000000000002','m2@x.t',now()),
 ('11111111-0000-0000-0000-000000000003','e1@x.t',now()),('11111111-0000-0000-0000-000000000004','e2@x.t',now()),
 ('11111111-0000-0000-0000-000000000005','out@x.t',now());
insert into staff_members(user_id,full_name,role,department_id) values
 ('11111111-0000-0000-0000-000000000001','Mgr Sales','department_manager',(select id from departments where code='sales')),
 ('11111111-0000-0000-0000-000000000002','Mgr Fin','department_manager',(select id from departments where code='finance')),
 ('11111111-0000-0000-0000-000000000003','Emp Sales 1','employee',(select id from departments where code='sales')),
 ('11111111-0000-0000-0000-000000000004','Emp Sales 2','employee',(select id from departments where code='sales'));
select set_config('t.s',(select id::text from departments where code='sales'),false), set_config('t.f',(select id::text from departments where code='finance'),false);

create or replace function pg_temp.t(name text, got text, want text) returns void language sql as $$ insert into res(name,got,want) values(name,got,want) $$;
select pg_temp.t('mgr inserts task in own dept', pg_temp.w('11111111-0000-0000-0000-000000000001', format($$insert into tasks(department_id,title,assignee_id) values(%L,'T1','11111111-0000-0000-0000-000000000003')$$, current_setting('t.s'))), 'ok=1');
select pg_temp.t('mgr inserts task in other dept', pg_temp.w('11111111-0000-0000-0000-000000000001', format($$insert into tasks(department_id,title) values(%L,'X')$$, current_setting('t.f'))), 'ERR');
select pg_temp.t('mgr2 inserts finance task', pg_temp.w('11111111-0000-0000-0000-000000000002', format($$insert into tasks(department_id,title) values(%L,'F1')$$, current_setting('t.f'))), 'ok=1');
select pg_temp.t('emp1 inserts self-assigned task', pg_temp.w('11111111-0000-0000-0000-000000000003', format($$insert into tasks(department_id,title,assignee_id) values(%L,'E1','11111111-0000-0000-0000-000000000003')$$, current_setting('t.s'))), 'ok=1');
select pg_temp.t('emp1 inserts task assigned to someone else', pg_temp.w('11111111-0000-0000-0000-000000000003', format($$insert into tasks(department_id,title,assignee_id) values(%L,'E2','11111111-0000-0000-0000-000000000004')$$, current_setting('t.s'))), 'ERR');
select pg_temp.t('emp1 inserts task in finance', pg_temp.w('11111111-0000-0000-0000-000000000003', format($$insert into tasks(department_id,title) values(%L,'E3')$$, current_setting('t.f'))), 'ERR');
select pg_temp.t('mgr1 sees sales tasks only', pg_temp.q('11111111-0000-0000-0000-000000000001','select * from tasks'), 'rows=2');
select pg_temp.t('mgr2 sees finance tasks only', pg_temp.q('11111111-0000-0000-0000-000000000002','select * from tasks'), 'rows=1');
select pg_temp.t('emp1 sees own tasks (assigned+created)', pg_temp.q('11111111-0000-0000-0000-000000000003','select * from tasks'), 'rows=2');
select pg_temp.t('emp2 sees none', pg_temp.q('11111111-0000-0000-0000-000000000004','select * from tasks'), 'rows=0');
select pg_temp.t('outsider sees none', pg_temp.q('11111111-0000-0000-0000-000000000005','select * from tasks'), 'rows=0');
select pg_temp.t('owner sees all', pg_temp.q('cccccccc-0000-0000-0000-000000000003','select * from tasks'), 'rows=3');
select pg_temp.t('emp1 changes status of assigned task', pg_temp.w('11111111-0000-0000-0000-000000000003',$$update tasks set status='done' where title='T1'$$), 'ok=1');
select pg_temp.t('emp1 renames assigned task', pg_temp.w('11111111-0000-0000-0000-000000000003',$$update tasks set title='hack' where title='T1'$$), 'ERR');
select pg_temp.t('emp2 updates others task', pg_temp.w('11111111-0000-0000-0000-000000000004',$$update tasks set status='done' where title='E1'$$), 'ok=0');
select pg_temp.t('mgr1 moves task to finance', pg_temp.w('11111111-0000-0000-0000-000000000001', format($$update tasks set department_id=%L where title='T1'$$, current_setting('t.f'))), 'ERR');
select pg_temp.t('mgr2 deletes sales task', pg_temp.w('11111111-0000-0000-0000-000000000002',$$delete from tasks where title='T1'$$), 'ok=0');
select pg_temp.t('outsider inserts task', pg_temp.w('11111111-0000-0000-0000-000000000005', format($$insert into tasks(department_id,title) values(%L,'Z')$$, current_setting('t.s'))), 'ERR');
select pg_temp.t('anon reads tasks', (select case when has_table_privilege('anon','public.tasks','select') then 'allowed' else 'denied' end), 'denied');
-- approvals
select pg_temp.t('emp1 requests approval', pg_temp.w('11111111-0000-0000-0000-000000000003', format($$insert into approvals(department_id,kind,title,requested_by) values(%L,'budget','Raise budget','11111111-0000-0000-0000-000000000004')$$, current_setting('t.s'))), 'ok=1');
select pg_temp.t('requested_by forced to caller', (select requested_by::text from approvals where title='Raise budget'), '11111111-0000-0000-0000-000000000003');
select pg_temp.t('emp1 requests approval for finance', pg_temp.w('11111111-0000-0000-0000-000000000003', format($$insert into approvals(department_id,kind,title) values(%L,'budget','Sneaky')$$, current_setting('t.f'))), 'ERR');
select pg_temp.t('emp1 inserts pre-approved', pg_temp.w('11111111-0000-0000-0000-000000000003', format($$insert into approvals(department_id,kind,title,status,decided_at) values(%L,'budget','Pre','approved',now())$$, current_setting('t.s'))), 'ok=1');
select pg_temp.t('forged approved status is forced back to pending', (select count(*)::text from approvals where title='Pre' and status='pending' and decided_at is null and decided_by is null), '1');
select pg_temp.t('emp1 sees only own requests', pg_temp.q('11111111-0000-0000-0000-000000000003','select * from approvals'), 'rows=2');
select pg_temp.t('emp2 sees no approvals', pg_temp.q('11111111-0000-0000-0000-000000000004','select * from approvals'), 'rows=0');
select pg_temp.t('mgr1 sees no approvals of employee', pg_temp.q('11111111-0000-0000-0000-000000000001','select * from approvals'), 'rows=0');
select pg_temp.t('emp1 approves own request', pg_temp.w('11111111-0000-0000-0000-000000000003',$$update approvals set status='approved', decided_at=now() where title='Raise budget'$$), 'ok=0');
select pg_temp.t('mgr1 approves', pg_temp.w('11111111-0000-0000-0000-000000000001',$$update approvals set status='approved', decided_at=now() where title='Raise budget'$$), 'ok=0');
select pg_temp.t('mgr deletes approval', pg_temp.w('11111111-0000-0000-0000-000000000001',$$delete from approvals$$), 'ERR');
select pg_temp.t('owner sees all approvals', pg_temp.q('cccccccc-0000-0000-0000-000000000003','select * from approvals'), 'rows=2');
select pg_temp.t('owner approves', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$update approvals set status='approved', decision_note='ok' where title='Raise budget'$$), 'ok=1');
select pg_temp.t('decision stamped by server', (select (decided_by='cccccccc-0000-0000-0000-000000000003' and decided_at is not null)::text from approvals where title='Raise budget'), 'true');
select pg_temp.t('decided approval is final', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$update approvals set status='rejected' where title='Raise budget'$$), 'ERR');
select pg_temp.t('owner cannot edit approval content', pg_temp.w('cccccccc-0000-0000-0000-000000000003',$$update approvals set title='changed' where title='Raise budget'$$), 'ERR');
-- overview
select pg_temp.t('owner overview works', (select (pg_temp.q('cccccccc-0000-0000-0000-000000000003','select 1 from (select public.corp_overview() o) s where o is not null'))), 'rows=1');
select pg_temp.t('manager overview denied', pg_temp.q('11111111-0000-0000-0000-000000000001','select 1 from (select public.corp_overview() o) s where o is not null'), 'ERR');
select pg_temp.t('employee overview denied', pg_temp.q('11111111-0000-0000-0000-000000000003','select 1 from (select public.corp_overview() o) s where o is not null'), 'ERR');
-- audit
select pg_temp.t('task changes audited', (select (count(*)>=4)::text from audit_logs where table_name='tasks'), 'true');
select pg_temp.t('approval decision audited', (select (count(*)>=2)::text from audit_logs where table_name='approvals'), 'true');
select pg_temp.t('mgr cannot read audit', pg_temp.q('11111111-0000-0000-0000-000000000001','select * from audit_logs'), 'rows=0');
select pg_temp.t('old tables hidden from mgr', pg_temp.q('11111111-0000-0000-0000-000000000001','select * from orders'), 'rows=0');
select count(*) filter (where got=want) as pass, count(*) filter (where got<>want) as fail from res;
select n, name, got, want from res where got<>want;
rollback;
