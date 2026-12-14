-- Phase 2 access tests. Run on a COPY / inside a transaction that is rolled back.
-- Each test prints PASS or FAIL. Expected results are stated explicitly.
\set ON_ERROR_STOP 0
begin;

create temp table results(n serial, label text, expected text, got text, ok boolean);
grant all on results to public; grant usage on sequence results_n_seq to public;

-- run SQL as a given Postgres role + JWT subject; returns 'rows=N' or 'ERR'
create function pg_temp.run(p_uid uuid, p_role text, p_sql text, p_kind text default 'q') returns text
language plpgsql as $$
declare n bigint; v text;
begin
  execute 'set local role ' || p_role;
  perform set_config('request.jwt.claim.sub', coalesce(p_uid::text,''), true);
  begin
    if p_kind = 'q' then execute 'select count(*) from (' || p_sql || ') q' into n;
    elsif p_kind = 's' then execute 'select (' || p_sql || ')::text' into v; reset role; return coalesce(v,'null');
    else execute p_sql; get diagnostics n = row_count; end if;
    reset role; return 'rows=' || n;
  exception when others then
    reset role; return 'ERR';
  end;
end $$;

create function pg_temp.t(p_label text, p_expected text, p_got text) returns void
language sql as $$
  insert into pg_temp.results(label, expected, got, ok) values (p_label, p_expected, p_got, p_expected = p_got);
$$;

-- ---- fixtures (as superuser)
insert into auth.users(id,email,email_confirmed_at) values
 ('11111111-0000-0000-0000-000000000001','m1@x.com',now()),
 ('11111111-0000-0000-0000-000000000002','m2@x.com',now()),
 ('11111111-0000-0000-0000-000000000003','e1@x.com',now()),
 ('11111111-0000-0000-0000-000000000004','e2@x.com',now()),
 ('11111111-0000-0000-0000-000000000005','outsider@x.com',now()),
 ('11111111-0000-0000-0000-000000000006','newhire@x.com',now()),
 ('11111111-0000-0000-0000-000000000007','unconfirmed@x.com',null),
 ('11111111-0000-0000-0000-000000000008','noinvite@x.com',now())
on conflict do nothing;
insert into public.staff_members(user_id,full_name,role,department_id) values
 ('11111111-0000-0000-0000-000000000001','Manager Sales','department_manager',(select id from departments where code='sales')),
 ('11111111-0000-0000-0000-000000000002','Manager Finance','department_manager',(select id from departments where code='finance')),
 ('11111111-0000-0000-0000-000000000003','Employee Sales','employee',(select id from departments where code='sales')),
 ('11111111-0000-0000-0000-000000000004','Employee Finance','employee',(select id from departments where code='finance'));
insert into public.ai_agents(code,name_ar,department_id) values
 ('sales_bot','وكيل مبيعات',(select id from departments where code='sales')),
 ('finance_bot','وكيل مالية',(select id from departments where code='finance'));
-- one customer + order that existed before Phase 2 style data
insert into public.customers(id,name,email,phone) values ('11111111-0000-0000-0000-000000000005','Out','outsider@x.com','0791234567');
insert into public.conversations(customer_id) values ('11111111-0000-0000-0000-000000000005');
insert into public.orders(customer_id,conversation_id,name,phone,items,address,subtotal,delivery_fee,total)
  select '11111111-0000-0000-0000-000000000005', id, 'Out','0791234567','[{"n":"G","qty":1,"price":5}]','Amman addr', 5, 2, 7 from conversations limit 1;

\set O 'cccccccc-0000-0000-0000-000000000003'
\set M1 '11111111-0000-0000-0000-000000000001'
\set M2 '11111111-0000-0000-0000-000000000002'
\set E1 '11111111-0000-0000-0000-000000000003'
\set E2 '11111111-0000-0000-0000-000000000004'
\set X  '11111111-0000-0000-0000-000000000005'

-- 1 departments visibility
select pg_temp.t('departments: owner sees all 13','rows=13',pg_temp.run(:'O','authenticated','select * from departments'));
select pg_temp.t('departments: sales manager sees only own','rows=1',pg_temp.run(:'M1','authenticated','select * from departments'));
select pg_temp.t('departments: employee sees only own','rows=1',pg_temp.run(:'E1','authenticated','select * from departments'));
select pg_temp.t('departments: non-staff user sees none','rows=0',pg_temp.run(:'X','authenticated','select * from departments'));
select pg_temp.t('departments: anon denied','ERR',pg_temp.run(null,'anon','select * from departments'));
select pg_temp.t('departments: manager cannot create','ERR',pg_temp.run(:'M1','authenticated',$q$insert into departments(code,name_ar,name_en) values ('hack','x','x')$q$,'d'));
select pg_temp.t('departments: employee cannot rename','rows=0',pg_temp.run(:'E1','authenticated',$q$update departments set name_en='pwned'$q$,'d'));

-- 2 staff visibility
select pg_temp.t('staff: owner sees 5','rows=5',pg_temp.run(:'O','authenticated','select * from staff_members'));
select pg_temp.t('staff: manager sees own dept (self + 1 employee)','rows=2',pg_temp.run(:'M1','authenticated','select * from staff_members'));
select pg_temp.t('staff: employee sees only self','rows=1',pg_temp.run(:'E1','authenticated','select * from staff_members'));
select pg_temp.t('staff: non-staff sees none','rows=0',pg_temp.run(:'X','authenticated','select * from staff_members'));
select pg_temp.t('staff: employee cannot self-promote to owner','rows=0',pg_temp.run(:'E1','authenticated',$q$update staff_members set role='owner', department_id=null where user_id='11111111-0000-0000-0000-000000000003'$q$,'d'));
select pg_temp.t('staff: manager cannot promote employee','rows=0',pg_temp.run(:'M1','authenticated',$q$update staff_members set role='department_manager' where user_id='11111111-0000-0000-0000-000000000003'$q$,'d'));
select pg_temp.t('staff: manager cannot add staff','ERR',pg_temp.run(:'M1','authenticated',$q$insert into staff_members(user_id,full_name,role,department_id) values ('11111111-0000-0000-0000-000000000005','Evil','employee',(select id from departments where code='sales'))$q$,'d'));
select pg_temp.t('staff: employee cannot add staff','ERR',pg_temp.run(:'E1','authenticated',$q$insert into staff_members(user_id,full_name,role) values ('11111111-0000-0000-0000-000000000005','Evil','owner')$q$,'d'));
select pg_temp.t('staff: owner cannot create ai_agent as a login user','ERR',pg_temp.run(:'O','authenticated',$q$insert into staff_members(user_id,full_name,role,department_id) values ('11111111-0000-0000-0000-000000000005','Bot','ai_agent',(select id from departments where code='sales'))$q$,'d'));
select pg_temp.t('staff: last owner cannot be demoted','ERR',pg_temp.run(:'O','authenticated',$q$update staff_members set role='employee', department_id=(select id from departments where code='sales') where user_id='cccccccc-0000-0000-0000-000000000003'$q$,'d'));
select pg_temp.t('staff: last owner cannot be deleted','ERR',pg_temp.run(:'O','authenticated',$q$delete from staff_members where user_id='cccccccc-0000-0000-0000-000000000003'$q$,'d'));
select pg_temp.t('staff: owner can deactivate an employee','rows=1',pg_temp.run(:'O','authenticated',$q$update staff_members set active=false where user_id='11111111-0000-0000-0000-000000000004'$q$,'d'));
select pg_temp.t('staff: deactivated employee loses all access','rows=0',pg_temp.run(:'E2','authenticated','select * from departments'));
select pg_temp.t('staff: owner can reactivate','rows=1',pg_temp.run(:'O','authenticated',$q$update staff_members set active=true where user_id='11111111-0000-0000-0000-000000000004'$q$,'d'));

-- 3 permissions
select pg_temp.t('role_permissions: owner sees all','rows=49',pg_temp.run(:'O','authenticated','select * from role_permissions'));
select pg_temp.t('role_permissions: employee sees only own role (13)','rows=13',pg_temp.run(:'E1','authenticated','select * from role_permissions'));
select pg_temp.t('role_permissions: employee cannot grant self a permission','ERR',pg_temp.run(:'E1','authenticated',$q$insert into role_permissions values ('employee','inventory.write')$q$,'d'));
select pg_temp.t('role_permissions: manager cannot grant','ERR',pg_temp.run(:'M1','authenticated',$q$insert into role_permissions values ('department_manager','inventory.write')$q$,'d'));
select pg_temp.t('role_permissions: owner CANNOT grant owner-only perm (approvals.decide) to AI','ERR',pg_temp.run(:'O','authenticated',$q$insert into role_permissions values ('ai_agent','approvals.decide')$q$,'d'));
select pg_temp.t('role_permissions: owner CANNOT grant finance.write to employee','ERR',pg_temp.run(:'O','authenticated',$q$insert into role_permissions values ('employee','finance.write')$q$,'d'));
select pg_temp.t('role_permissions: owner can grant a normal permission','rows=1',pg_temp.run(:'O','authenticated',$q$insert into role_permissions values ('employee','inventory.write')$q$,'d'));
select pg_temp.t('role_permissions: owner can revoke it again','rows=1',pg_temp.run(:'O','authenticated',$q$delete from role_permissions where role='employee' and permission_code='inventory.write'$q$,'d'));
select pg_temp.t('permissions: employee can read catalogue','rows=31',pg_temp.run(:'E1','authenticated','select * from permissions'));
select pg_temp.t('permissions: non-staff cannot read catalogue','rows=0',pg_temp.run(:'X','authenticated','select * from permissions'));
select pg_temp.t('profile: owner has 31 permissions',  '31',pg_temp.run(:'O','authenticated',$q$select jsonb_array_length(public.corp_my_profile()->'permissions')$q$,'s'));
select pg_temp.t('profile: employee lacks finance.write','false',pg_temp.run(:'E1','authenticated',$q$select (public.corp_my_profile()->'permissions') ? 'finance.write'$q$,'s'));
select pg_temp.t('profile: manager lacks approvals.decide','false',pg_temp.run(:'M1','authenticated',$q$select (public.corp_my_profile()->'permissions') ? 'approvals.decide'$q$,'s'));
select pg_temp.t('profile: non-staff gets null','null',pg_temp.run(:'X','authenticated',$q$select public.corp_my_profile()$q$,'s'));

-- 4 AI agents
select pg_temp.t('agents: owner sees 2','rows=2',pg_temp.run(:'O','authenticated','select * from ai_agents'));
select pg_temp.t('agents: sales manager sees only sales agent','rows=1',pg_temp.run(:'M1','authenticated','select * from ai_agents'));
select pg_temp.t('agents: employee sees none','rows=0',pg_temp.run(:'E1','authenticated','select * from ai_agents'));
select pg_temp.t('agents: manager cannot suspend','rows=0',pg_temp.run(:'M1','authenticated',$q$update ai_agents set status='suspended' where code='sales_bot'$q$,'d'));
select pg_temp.t('agents: manager cannot create','ERR',pg_temp.run(:'M1','authenticated',$q$insert into ai_agents(code,name_ar,department_id) values ('rogue_bot','x',(select id from departments where code='sales'))$q$,'d'));
select pg_temp.t('agents: agent_can(active, reports.write)','true',pg_temp.run(null,'service_role',$q$select public.corp_agent_can('sales_bot','reports.write')$q$,'s'));
select pg_temp.t('agents: agent_can(active, orders.write) is false','false',pg_temp.run(null,'service_role',$q$select public.corp_agent_can('sales_bot','orders.write')$q$,'s'));
select pg_temp.t('agents: agent_can(approvals.decide) is false','false',pg_temp.run(null,'service_role',$q$select public.corp_agent_can('sales_bot','approvals.decide')$q$,'s'));
select pg_temp.t('agents: logged-in user cannot call agent_can','ERR',pg_temp.run(:'E1','authenticated',$q$select public.corp_agent_can('sales_bot','reports.write')$q$,'s'));
select pg_temp.t('agents: owner can suspend','rows=1',pg_temp.run(:'O','authenticated',$q$update ai_agents set status='suspended', suspended_by='cccccccc-0000-0000-0000-000000000003', suspended_at=now() where code='sales_bot'$q$,'d'));
select pg_temp.t('agents: suspended agent has no permissions','false',pg_temp.run(null,'service_role',$q$select public.corp_agent_can('sales_bot','reports.write')$q$,'s'));

-- 5 audit log
select pg_temp.t('audit: owner can read','true',pg_temp.run(:'O','authenticated','select (select count(*) from audit_logs) > 5','s'));
select pg_temp.t('audit: manager sees nothing','rows=0',pg_temp.run(:'M1','authenticated','select * from audit_logs'));
select pg_temp.t('audit: employee sees nothing','rows=0',pg_temp.run(:'E1','authenticated','select * from audit_logs'));
select pg_temp.t('audit: owner cannot edit','ERR',pg_temp.run(:'O','authenticated',$q$update audit_logs set action='x'$q$,'d'));
select pg_temp.t('audit: owner cannot delete','ERR',pg_temp.run(:'O','authenticated',$q$delete from audit_logs$q$,'d'));
select pg_temp.t('audit: owner cannot truncate','ERR',pg_temp.run(:'O','authenticated',$q$truncate audit_logs$q$,'d'));
select pg_temp.t('audit: nobody can insert directly (employee)','ERR',pg_temp.run(:'E1','authenticated',$q$insert into audit_logs(action) values ('fake')$q$,'d'));
select pg_temp.t('audit: nobody can insert directly (owner)','ERR',pg_temp.run(:'O','authenticated',$q$insert into audit_logs(action) values ('fake')$q$,'d'));
select pg_temp.t('audit: anon denied','ERR',pg_temp.run(null,'anon','select * from audit_logs'));
select pg_temp.t('audit: even superuser cannot UPDATE (trigger)','ERR',pg_temp.run(null,'postgres',$q$update audit_logs set action='x'$q$,'d'));

-- 6 invites
select pg_temp.t('invites: employee cannot read','rows=0',pg_temp.run(:'E1','authenticated','select * from staff_invites'));
select pg_temp.t('invites: manager cannot invite','ERR',pg_temp.run(:'M1','authenticated',$q$insert into staff_invites(email,full_name,role,department_id) values ('a@x.com','Aaa','employee',(select id from departments where code='sales'))$q$,'d'));
select pg_temp.t('invites: owner cannot invite another owner','ERR',pg_temp.run(:'O','authenticated',$q$insert into staff_invites(email,full_name,role,department_id) values ('b@x.com','Bbb','owner',(select id from departments where code='sales'))$q$,'d'));
select pg_temp.t('invites: owner invites newhire','rows=1',pg_temp.run(:'O','authenticated',$q$insert into staff_invites(email,full_name,role,department_id,invited_by) values ('newhire@x.com','New Hire','employee',(select id from departments where code='sales'),'cccccccc-0000-0000-0000-000000000003')$q$,'d'));
select pg_temp.t('invites: owner invites unconfirmed user','rows=1',pg_temp.run(:'O','authenticated',$q$insert into staff_invites(email,full_name,role,department_id) values ('unconfirmed@x.com','Unconf','employee',(select id from departments where code='sales'))$q$,'d'));
select pg_temp.t('invites: unconfirmed email cannot accept','ERR',pg_temp.run('11111111-0000-0000-0000-000000000007','authenticated',$q$select public.corp_accept_invite()$q$,'s'));
select pg_temp.t('invites: user without invite cannot accept','ERR',pg_temp.run('11111111-0000-0000-0000-000000000008','authenticated',$q$select public.corp_accept_invite()$q$,'s'));
select pg_temp.t('invites: anon cannot accept','ERR',pg_temp.run(null,'anon',$q$select public.corp_accept_invite()$q$,'s'));
select pg_temp.t('invites: newhire accepts -> employee','employee',pg_temp.run('11111111-0000-0000-0000-000000000006','authenticated',$q$select public.corp_accept_invite()->>'role'$q$,'s'));
select pg_temp.t('invites: cannot accept twice','ERR',pg_temp.run('11111111-0000-0000-0000-000000000006','authenticated',$q$select public.corp_accept_invite()$q$,'s'));
select pg_temp.t('invites: newhire sees only self','rows=1',pg_temp.run('11111111-0000-0000-0000-000000000006','authenticated','select * from staff_members'));

-- 7 existing store data must NOT leak to the new roles
select pg_temp.t('existing: sales manager cannot read orders','rows=0',pg_temp.run(:'M1','authenticated','select * from orders'));
select pg_temp.t('existing: employee cannot read messages','rows=0',pg_temp.run(:'E1','authenticated','select * from messages'));
select pg_temp.t('existing: employee cannot read customers','rows=0',pg_temp.run(:'E1','authenticated','select * from customers'));
select pg_temp.t('existing: chat admin (owner) still reads orders','rows=1',pg_temp.run(:'O','authenticated','select * from orders'));
select pg_temp.t('existing: customer still sees own order','rows=1',pg_temp.run(:'X','authenticated','select * from orders'));
select pg_temp.t('existing: non-admin cannot change order status','rows=0',pg_temp.run(:'X','authenticated',$q$update orders set status='delivered'$q$,'d'));
select pg_temp.t('existing: chat admin can accept order','rows=1',pg_temp.run(:'O','authenticated',$q$update orders set status='accepted', admin_note='ok'$q$,'d'));

-- 8 audit coverage of sensitive operations (read as superuser)
select pg_temp.t('audit trail: invite created','true',(select (count(*)>0)::text from audit_logs where action='staff_invites.insert' and actor_id='cccccccc-0000-0000-0000-000000000003'));
select pg_temp.t('audit trail: invite accepted','true',(select (count(*)>0)::text from audit_logs where action='staff.invite_accepted' and actor_id='11111111-0000-0000-0000-000000000006'));
select pg_temp.t('audit trail: staff created by accept','true',(select (count(*)>0)::text from audit_logs where action='staff_members.insert' and record_id='11111111-0000-0000-0000-000000000006'));
select pg_temp.t('audit trail: staff deactivated','true',(select (count(*)>0)::text from audit_logs where action='staff_members.update' and record_id='11111111-0000-0000-0000-000000000004' and actor_id='cccccccc-0000-0000-0000-000000000003'));
select pg_temp.t('audit trail: permission grant','true',(select (count(*)>0)::text from audit_logs where action='role_permissions.insert' and new_data->>'permission_code'='inventory.write'));
select pg_temp.t('audit trail: permission revoke','true',(select (count(*)>0)::text from audit_logs where action='role_permissions.delete' and old_data->>'permission_code'='inventory.write'));
select pg_temp.t('audit trail: agent suspension','true',(select (count(*)>0)::text from audit_logs where action='ai_agents.update' and new_data->>'status'='suspended'));
select pg_temp.t('audit trail: order status change','true',(select (count(*)>0)::text from audit_logs where action='orders.status_change' and new_data->>'status'='accepted' and actor_id='cccccccc-0000-0000-0000-000000000003'));
select pg_temp.t('audit trail: rejected attempts do NOT write rows (employee self-promotion left no change)','owner=1',(select 'owner='||count(*) from staff_members where role='owner'));

select n, case when ok then 'PASS' else 'FAIL' end as res, label, expected, got from results order by n;
select count(*) filter (where ok) as passed, count(*) filter (where not ok) as failed from results;
rollback;
