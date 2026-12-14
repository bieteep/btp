-- =====================================================================
-- BTP Corporate OS - PHASE 2: roles, permissions, departments, audit logs
-- Additive only: no existing table is dropped or altered. The existing
-- chat/orders tables get ONE extra trigger (order status audit), nothing else.
-- =====================================================================

-- ---------- 0. private schema for helper functions (not exposed by the REST API)
create schema if not exists corp;
revoke all on schema corp from public, anon;
grant usage on schema corp to authenticated;

-- ---------- 1. role type
do $$ begin
  create type public.corp_role as enum ('owner','department_manager','employee','ai_agent');
exception when duplicate_object then null; end $$;

-- ---------- 2. tables
create table if not exists public.departments (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique check (code ~ '^[a-z_]{2,40}$'),
  name_ar     text not null,
  name_en     text not null,
  objectives  text,
  director_id uuid,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

create table if not exists public.staff_members (
  user_id       uuid primary key references auth.users(id) on delete restrict,
  full_name     text not null check (char_length(btrim(full_name)) between 2 and 80),
  role          public.corp_role not null,
  department_id uuid references public.departments(id) on delete restrict,
  active        boolean not null default true,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  constraint staff_dept_required check (role = 'owner' or department_id is not null),
  constraint staff_no_ai_login   check (role <> 'ai_agent')
);
-- an AI agent never signs in as a user, so it is not a staff_members row (see ai_agents)

alter table public.departments
  add constraint departments_director_fk foreign key (director_id)
  references public.staff_members(user_id) on delete set null;

create table if not exists public.staff_invites (
  id            uuid primary key default gen_random_uuid(),
  email         text not null check (email = lower(btrim(email)) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  full_name     text not null check (char_length(btrim(full_name)) between 2 and 80),
  role          public.corp_role not null check (role in ('department_manager','employee')),
  department_id uuid not null references public.departments(id) on delete restrict,
  status        text not null default 'pending' check (status in ('pending','accepted','revoked')),
  invited_by    uuid,
  accepted_by   uuid,
  created_at    timestamptz not null default now(),
  accepted_at   timestamptz
);
create unique index if not exists staff_invites_one_pending on public.staff_invites(email) where status = 'pending';

create table if not exists public.permissions (
  code           text primary key check (code ~ '^[a-z_]+\.[a-z_]+$'),
  description_ar text not null,
  owner_only     boolean not null default false
);

create table if not exists public.role_permissions (
  role            public.corp_role not null,
  permission_code text not null references public.permissions(code) on delete cascade,
  primary key (role, permission_code),
  constraint owner_row_is_implicit check (role <> 'owner')
);

create table if not exists public.ai_agents (
  id            uuid primary key default gen_random_uuid(),
  code          text not null unique check (code ~ '^[a-z0-9_]{3,50}$'),
  name_ar       text not null,
  department_id uuid not null references public.departments(id) on delete restrict,
  status        text not null default 'active' check (status in ('active','suspended')),
  description   text,
  config        jsonb not null default '{}'::jsonb,
  suspended_by  uuid,
  suspended_at  timestamptz,
  created_by    uuid,
  created_at    timestamptz not null default now()
);

create table if not exists public.audit_logs (
  id         bigint generated always as identity primary key,
  at         timestamptz not null default now(),
  actor_id   uuid,
  actor_role text,
  action     text not null,
  table_name text,
  record_id  text,
  old_data   jsonb,
  new_data   jsonb,
  meta       jsonb not null default '{}'::jsonb
);
create index if not exists audit_logs_at_idx    on public.audit_logs(at desc);
create index if not exists audit_logs_actor_idx on public.audit_logs(actor_id, at desc);
create index if not exists audit_logs_table_idx on public.audit_logs(table_name, at desc);
create index if not exists staff_dept_idx       on public.staff_members(department_id);
create index if not exists agents_dept_idx      on public.ai_agents(department_id);

-- ---------- 3. helper functions (schema corp, SECURITY DEFINER, fixed search_path)
create or replace function corp.my_role() returns public.corp_role
language sql stable security definer set search_path = public as $$
  select role from public.staff_members where user_id = auth.uid() and active
$$;

create or replace function corp.my_dept() returns uuid
language sql stable security definer set search_path = public as $$
  select department_id from public.staff_members where user_id = auth.uid() and active
$$;

create or replace function corp.is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(corp.my_role() = 'owner', false)
$$;

-- owner implicitly holds every permission; others only what role_permissions grants
create or replace function corp.has_perm(p_code text) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when corp.my_role() is null then false
    when corp.my_role() = 'owner' then exists (select 1 from public.permissions where code = p_code)
    else exists (select 1 from public.role_permissions where role = corp.my_role() and permission_code = p_code)
  end
$$;

-- for server-side agents (service role only): may this AI agent do this?
create or replace function corp.agent_can(p_agent text, p_perm text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.ai_agents a where a.code = p_agent and a.status = 'active')
     and exists (select 1 from public.role_permissions where role = 'ai_agent' and permission_code = p_perm)
$$;

create or replace function corp.log_event(p_action text, p_table text, p_record text, p_meta jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.audit_logs(actor_id, actor_role, action, table_name, record_id, meta)
  values (auth.uid(), coalesce(corp.my_role()::text, case when public.is_admin() then 'chat_admin' else 'system' end),
          p_action, p_table, p_record, coalesce(p_meta, '{}'::jsonb));
end $$;

-- ---------- 3b. seed data (before audit triggers, so seeding does not flood the log)
insert into public.departments(code, name_ar, name_en) values
 ('ceo_office','مكتب المدير التنفيذي','CEO Office'),
 ('marketing','قسم التسويق','Marketing'),
 ('meta_ads','قسم إعلانات Meta','Meta Advertising'),
 ('instagram_growth','قسم نمو انستغرام','Instagram Growth'),
 ('content_creation','قسم صناعة المحتوى','Content Creation'),
 ('sales','قسم المبيعات','Sales'),
 ('customer_service','قسم خدمة العملاء','Customer Service'),
 ('market_research','قسم أبحاث السوق','Market Research'),
 ('competitor_intelligence','قسم استخبارات المنافسين','Competitor Intelligence'),
 ('business_intelligence','قسم ذكاء الأعمال','Business Intelligence'),
 ('decision_support','دعم القرار الاستراتيجي','Strategic Decision Support'),
 ('finance','قسم المالية','Finance'),
 ('operations','قسم العمليات','Operations')
on conflict (code) do nothing;

insert into public.permissions(code, description_ar, owner_only) values
 ('dashboard.view','عرض لوحة القسم',false),
 ('staff.view','عرض موظفي القسم',false),
 ('staff.manage','إدارة الموظفين والدعوات',true),
 ('departments.manage','إدارة الأقسام',true),
 ('permissions.manage','إدارة الصلاحيات',true),
 ('audit.read','قراءة سجل التدقيق',true),
 ('agents.view','عرض الوكلاء الأذكياء',false),
 ('agents.manage','إنشاء وإيقاف الوكلاء الأذكياء',true),
 ('integrations.manage','إدارة التكاملات والمفاتيح',true),
 ('customers.read','قراءة العملاء',false),
 ('customers.write','تعديل العملاء',false),
 ('orders.read','قراءة الطلبات',false),
 ('orders.write','تعديل الطلبات',false),
 ('leads.read','قراءة العملاء المحتملين',false),
 ('leads.write','تعديل العملاء المحتملين',false),
 ('support.read','قراءة حالات الدعم',false),
 ('support.write','تعديل حالات الدعم',false),
 ('inventory.read','قراءة المخزون',false),
 ('inventory.write','تعديل المخزون',false),
 ('finance.read','قراءة البيانات المالية',false),
 ('finance.write','تعديل البيانات المالية',true),
 ('ads.read','قراءة بيانات الإعلانات',false),
 ('ads.manage','تعديل ميزانيات ونشر الحملات',true),
 ('instagram.read','قراءة بيانات انستغرام',false),
 ('content.write','كتابة مسودات المحتوى',false),
 ('research.read','قراءة الأبحاث',false),
 ('research.write','إضافة أبحاث',false),
 ('reports.read','قراءة التقارير',false),
 ('reports.write','كتابة التقارير',false),
 ('approvals.request','طلب موافقة',false),
 ('approvals.decide','الموافقة أو الرفض',true)
on conflict (code) do nothing;

insert into public.role_permissions(role, permission_code) values
 -- department manager
 ('department_manager','dashboard.view'),('department_manager','staff.view'),('department_manager','agents.view'),
 ('department_manager','customers.read'),('department_manager','customers.write'),
 ('department_manager','orders.read'),('department_manager','orders.write'),
 ('department_manager','leads.read'),('department_manager','leads.write'),
 ('department_manager','support.read'),('department_manager','support.write'),
 ('department_manager','inventory.read'),('department_manager','inventory.write'),
 ('department_manager','finance.read'),('department_manager','ads.read'),('department_manager','instagram.read'),
 ('department_manager','content.write'),('department_manager','research.read'),('department_manager','research.write'),
 ('department_manager','reports.read'),('department_manager','reports.write'),('department_manager','approvals.request'),
 -- employee
 ('employee','dashboard.view'),('employee','customers.read'),('employee','orders.read'),
 ('employee','leads.read'),('employee','leads.write'),('employee','support.read'),('employee','support.write'),
 ('employee','inventory.read'),('employee','content.write'),('employee','research.read'),('employee','research.write'),
 ('employee','reports.read'),('employee','approvals.request'),
 -- AI agent: read, draft, report, request approval. Never write operations or decide.
 ('ai_agent','customers.read'),('ai_agent','orders.read'),('ai_agent','leads.read'),('ai_agent','support.read'),
 ('ai_agent','inventory.read'),('ai_agent','finance.read'),('ai_agent','ads.read'),('ai_agent','instagram.read'),
 ('ai_agent','content.write'),('ai_agent','research.read'),('ai_agent','research.write'),
 ('ai_agent','reports.read'),('ai_agent','reports.write'),('ai_agent','approvals.request')
on conflict do nothing;


-- ---------- 4. triggers
create or replace function corp.audit_row() returns trigger
language plpgsql security definer set search_path = public as $$
declare rid text;
begin
  rid := coalesce(to_jsonb(case when tg_op = 'DELETE' then old else new end)->>'id',
                  to_jsonb(case when tg_op = 'DELETE' then old else new end)->>'user_id',
                  to_jsonb(case when tg_op = 'DELETE' then old else new end)->>'code');
  insert into public.audit_logs(actor_id, actor_role, action, table_name, record_id, old_data, new_data)
  values (auth.uid(), coalesce(corp.my_role()::text, case when public.is_admin() then 'chat_admin' else 'system' end),
          tg_table_name || '.' || lower(tg_op), tg_table_name, rid,
          case when tg_op in ('UPDATE','DELETE') then to_jsonb(old) end,
          case when tg_op in ('INSERT','UPDATE') then to_jsonb(new) end);
  return null;
end $$;

create or replace function corp.audit_order_status() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.status is distinct from old.status or new.admin_note is distinct from old.admin_note then
    insert into public.audit_logs(actor_id, actor_role, action, table_name, record_id, old_data, new_data)
    values (auth.uid(), coalesce(corp.my_role()::text, case when public.is_admin() then 'chat_admin' else 'system' end),
            'orders.status_change', 'orders', new.id::text,
            jsonb_build_object('status', old.status, 'admin_note', old.admin_note),
            jsonb_build_object('status', new.status, 'admin_note', new.admin_note));
  end if;
  return null;
end $$;

create or replace function corp.audit_immutable() returns trigger
language plpgsql as $$
begin raise exception 'audit_logs is append-only'; end $$;

create or replace function corp.touch_staff() returns trigger
language plpgsql as $$
begin new.updated_at := now(); return new; end $$;

create or replace function corp.guard_last_owner() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.role = 'owner' and old.active
     and (tg_op = 'DELETE' or new.role <> 'owner' or not new.active)
     and not exists (select 1 from public.staff_members s where s.role = 'owner' and s.active and s.user_id <> old.user_id) then
    raise exception 'cannot remove or demote the last active owner';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;

-- sensitive permissions can never be granted to a non-owner role
create or replace function corp.guard_owner_only_perm() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from public.permissions where code = new.permission_code and owner_only) then
    raise exception 'permission % is owner-only', new.permission_code;
  end if;
  return new;
end $$;

drop trigger if exists trg_audit_immutable_u on public.audit_logs;
create trigger trg_audit_immutable_u before update or delete on public.audit_logs
  for each row execute function corp.audit_immutable();
drop trigger if exists trg_audit_immutable_t on public.audit_logs;
create trigger trg_audit_immutable_t before truncate on public.audit_logs
  for each statement execute function corp.audit_immutable();

drop trigger if exists trg_touch_staff on public.staff_members;
create trigger trg_touch_staff before update on public.staff_members
  for each row execute function corp.touch_staff();
drop trigger if exists trg_guard_last_owner on public.staff_members;
create trigger trg_guard_last_owner before update or delete on public.staff_members
  for each row execute function corp.guard_last_owner();
drop trigger if exists trg_guard_owner_only_perm on public.role_permissions;
create trigger trg_guard_owner_only_perm before insert or update on public.role_permissions
  for each row execute function corp.guard_owner_only_perm();

do $$
declare t text;
begin
  foreach t in array array['departments','staff_members','staff_invites','permissions','role_permissions','ai_agents','admins'] loop
    execute format('drop trigger if exists trg_audit_%1$s on public.%1$I', t);
    execute format('create trigger trg_audit_%1$s after insert or update or delete on public.%1$I for each row execute function corp.audit_row()', t);
  end loop;
end $$;

drop trigger if exists trg_audit_orders_status on public.orders;
create trigger trg_audit_orders_status after update on public.orders
  for each row execute function corp.audit_order_status();

-- ---------- 5. RLS
alter table public.departments      enable row level security;
alter table public.staff_members    enable row level security;
alter table public.staff_invites    enable row level security;
alter table public.permissions      enable row level security;
alter table public.role_permissions enable row level security;
alter table public.ai_agents        enable row level security;
alter table public.audit_logs       enable row level security;

-- departments: owner sees all; everyone else only their own department
create policy dep_select on public.departments for select to authenticated
  using (corp.is_owner() or id = corp.my_dept());
create policy dep_insert on public.departments for insert to authenticated with check (corp.is_owner());
create policy dep_update on public.departments for update to authenticated using (corp.is_owner()) with check (corp.is_owner());
create policy dep_delete on public.departments for delete to authenticated using (corp.is_owner());

-- staff_members: owner all; manager = own department; employee = self only
create policy staff_select on public.staff_members for select to authenticated
  using (corp.is_owner() or user_id = auth.uid()
         or (corp.my_role() = 'department_manager' and department_id = corp.my_dept()));
create policy staff_insert on public.staff_members for insert to authenticated with check (corp.is_owner());
create policy staff_update on public.staff_members for update to authenticated using (corp.is_owner()) with check (corp.is_owner());
create policy staff_delete on public.staff_members for delete to authenticated using (corp.is_owner());

-- invites: owner only
create policy inv_all on public.staff_invites for all to authenticated
  using (corp.is_owner()) with check (corp.is_owner());

-- permission catalogue: any active staff may read it; only owner edits
create policy perm_select on public.permissions for select to authenticated using (corp.my_role() is not null);
create policy perm_insert on public.permissions for insert to authenticated with check (corp.is_owner());
create policy perm_update on public.permissions for update to authenticated using (corp.is_owner()) with check (corp.is_owner());
create policy perm_delete on public.permissions for delete to authenticated using (corp.is_owner());

-- role_permissions: owner sees all; others only their own role's grants
create policy rp_select on public.role_permissions for select to authenticated
  using (corp.is_owner() or role = corp.my_role());
create policy rp_insert on public.role_permissions for insert to authenticated with check (corp.is_owner());
create policy rp_update on public.role_permissions for update to authenticated using (corp.is_owner()) with check (corp.is_owner());
create policy rp_delete on public.role_permissions for delete to authenticated using (corp.is_owner());

-- ai_agents: owner all; department manager sees agents of own department; only owner changes/suspends
create policy ag_select on public.ai_agents for select to authenticated
  using (corp.is_owner() or (corp.my_role() = 'department_manager' and department_id = corp.my_dept()));
create policy ag_insert on public.ai_agents for insert to authenticated with check (corp.is_owner());
create policy ag_update on public.ai_agents for update to authenticated using (corp.is_owner()) with check (corp.is_owner());
create policy ag_delete on public.ai_agents for delete to authenticated using (corp.is_owner());

-- audit_logs: owner reads; nobody writes directly (only triggers/definer functions)
create policy audit_select on public.audit_logs for select to authenticated using (corp.is_owner());

-- ---------- 6. table privileges
revoke all on public.departments, public.staff_members, public.staff_invites, public.permissions,
              public.role_permissions, public.ai_agents, public.audit_logs from anon, authenticated;
grant select, insert, update, delete on public.departments, public.staff_members, public.staff_invites,
              public.permissions, public.role_permissions, public.ai_agents to authenticated;
grant select on public.audit_logs to authenticated;

revoke all on function corp.my_role(), corp.my_dept(), corp.is_owner(), corp.has_perm(text),
                       corp.agent_can(text,text), corp.log_event(text,text,text,jsonb) from public, anon, authenticated;
grant execute on function corp.my_role(), corp.my_dept(), corp.is_owner(), corp.has_perm(text) to authenticated;
-- agent_can / log_event: server side only -> service_role (Edge Functions), never the browser
grant usage on schema corp to service_role;
grant execute on function corp.agent_can(text,text), corp.log_event(text,text,text,jsonb) to service_role;

-- ---------- 7. public RPCs
-- profile + permission list for the signed-in user (drives the UI menu)
create or replace function public.corp_my_profile() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare s public.staff_members;
begin
  select * into s from public.staff_members where user_id = auth.uid() and active;
  if s.user_id is null then return null; end if;
  return jsonb_build_object('user_id', s.user_id, 'full_name', s.full_name, 'role', s.role,
    'department_id', s.department_id,
    'permissions', case when s.role = 'owner'
        then (select coalesce(jsonb_agg(code order by code), '[]') from public.permissions)
        else (select coalesce(jsonb_agg(permission_code order by permission_code), '[]') from public.role_permissions where role = s.role) end);
end $$;

-- a signed-in user with a CONFIRMED email claims the invite sent to that email
create or replace function public.corp_accept_invite() returns jsonb
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); mail text; confirmed timestamptz; inv public.staff_invites;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.staff_members where user_id = uid) then raise exception 'already_staff'; end if;
  select lower(btrim(email)), email_confirmed_at into mail, confirmed from auth.users where id = uid;
  if mail is null or confirmed is null then raise exception 'email_not_confirmed'; end if;
  select * into inv from public.staff_invites where email = mail and status = 'pending' for update;
  if inv.id is null then raise exception 'no_invite'; end if;
  insert into public.staff_members(user_id, full_name, role, department_id, created_by)
    values (uid, inv.full_name, inv.role, inv.department_id, inv.invited_by);
  update public.staff_invites set status = 'accepted', accepted_by = uid, accepted_at = now() where id = inv.id;
  perform corp.log_event('staff.invite_accepted', 'staff_invites', inv.id::text, jsonb_build_object('role', inv.role));
  return public.corp_my_profile();
end $$;

-- server-side wrapper: lets an Edge Function ask "may this AI agent do X?" (service_role only)
create or replace function public.corp_agent_can(p_agent text, p_perm text) returns boolean
language sql stable security definer set search_path = public as $$
  select corp.agent_can(p_agent, p_perm)
$$;
revoke all on function public.corp_agent_can(text,text) from public, anon, authenticated;
grant execute on function public.corp_agent_can(text,text) to service_role;

revoke all on function public.corp_my_profile(), public.corp_accept_invite() from public, anon;
grant execute on function public.corp_my_profile(), public.corp_accept_invite() to authenticated;


-- ---------- 9. backfill (audited)
-- the existing owner (public.admins) becomes the corporate owner, CEO office
insert into public.staff_members(user_id, full_name, role, department_id)
select a.user_id, coalesce(nullif(btrim(c.name), ''), 'المالكة'), 'owner', d.id
from public.admins a
join public.departments d on d.code = 'ceo_office'
left join public.customers c on c.id = a.user_id
where a.role = 'owner'
on conflict (user_id) do nothing;

select corp.log_event('phase2.owner_backfill','staff_members','owner','{"source":"public.admins"}'::jsonb);
