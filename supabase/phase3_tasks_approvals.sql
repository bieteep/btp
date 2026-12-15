-- =====================================================================
-- BTP Corporate OS - PHASE 3: tasks + approvals inbox (additive only)
-- Depends on phase 2 (corp schema, staff_members, departments, audit_logs).
-- =====================================================================

create table if not exists public.tasks (
  id            uuid primary key default gen_random_uuid(),
  department_id uuid not null references public.departments(id) on delete restrict,
  title         text not null check (char_length(btrim(title)) between 2 and 160),
  description   text,
  status        text not null default 'open' check (status in ('open','in_progress','done','cancelled')),
  priority      text not null default 'normal' check (priority in ('low','normal','high')),
  assignee_id   uuid references public.staff_members(user_id) on delete set null,
  ai_agent_id   uuid references public.ai_agents(id) on delete set null,
  due_date      date,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index if not exists tasks_dept_idx on public.tasks(department_id, status);
create index if not exists tasks_assignee_idx on public.tasks(assignee_id);

create table if not exists public.approvals (
  id            uuid primary key default gen_random_uuid(),
  department_id uuid not null references public.departments(id) on delete restrict,
  kind          text not null check (kind ~ '^[a-z_]{2,40}$'),
  title         text not null check (char_length(btrim(title)) between 2 and 160),
  details       jsonb not null default '{}'::jsonb,
  requested_by  uuid,
  ai_agent_id   uuid references public.ai_agents(id) on delete set null,
  status        text not null default 'pending' check (status in ('pending','approved','rejected')),
  decided_by    uuid,
  decided_at    timestamptz,
  decision_note text,
  created_at    timestamptz not null default now(),
  constraint approvals_decision_consistent check ((status = 'pending') = (decided_at is null))
);
create index if not exists approvals_status_idx on public.approvals(status, created_at desc);

-- ---------- triggers
create or replace function corp.touch_task() returns trigger
language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;

-- non-managers may only change status of tasks assigned to them; nobody changes the department
create or replace function corp.guard_task() returns trigger
language plpgsql security definer set search_path = public as $$
declare r public.corp_role := corp.my_role();
begin
  if tg_op = 'INSERT' then
    new.created_by := coalesce(auth.uid(), new.created_by);
    return new;
  end if;
  if new.department_id <> old.department_id and r is distinct from 'owner' then
    raise exception 'only the owner can move a task between departments';
  end if;
  if r = 'employee' and (new.title is distinct from old.title or new.description is distinct from old.description
     or new.assignee_id is distinct from old.assignee_id or new.priority is distinct from old.priority
     or new.due_date is distinct from old.due_date or new.ai_agent_id is distinct from old.ai_agent_id
     or new.created_by is distinct from old.created_by) then
    raise exception 'employees can only change the status of their own tasks';
  end if;
  return new;
end $$;

-- approval decisions: stamped by the server, final, owner only
create or replace function corp.guard_approval() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.status := 'pending'; new.decided_by := null; new.decided_at := null; new.decision_note := null;
    new.requested_by := coalesce(auth.uid(), new.requested_by);
    return new;
  end if;
  if old.status <> 'pending' then raise exception 'a decided approval is final'; end if;
  if new.status = 'pending' then raise exception 'use approved or rejected'; end if;
  if not corp.is_owner() then raise exception 'only the owner can decide approvals'; end if;
  if new.title is distinct from old.title or new.details is distinct from old.details
     or new.kind is distinct from old.kind or new.department_id is distinct from old.department_id then
    raise exception 'approval content cannot change';
  end if;
  new.decided_by := auth.uid(); new.decided_at := now();
  return new;
end $$;

drop trigger if exists trg_touch_task on public.tasks;
create trigger trg_touch_task before update on public.tasks for each row execute function corp.touch_task();
drop trigger if exists trg_guard_task on public.tasks;
create trigger trg_guard_task before insert or update on public.tasks for each row execute function corp.guard_task();
drop trigger if exists trg_guard_approval on public.approvals;
create trigger trg_guard_approval before insert or update on public.approvals for each row execute function corp.guard_approval();
drop trigger if exists trg_audit_tasks on public.tasks;
create trigger trg_audit_tasks after insert or update or delete on public.tasks for each row execute function corp.audit_row();
drop trigger if exists trg_audit_approvals on public.approvals;
create trigger trg_audit_approvals after insert or update or delete on public.approvals for each row execute function corp.audit_row();

-- ---------- RLS
alter table public.tasks     enable row level security;
alter table public.approvals enable row level security;

-- tasks: owner all; manager = own department (full); employee = own department read-assigned/created, update own assigned
create policy tasks_select on public.tasks for select to authenticated using (
  corp.is_owner()
  or (corp.my_role() = 'department_manager' and department_id = corp.my_dept())
  or (corp.my_role() = 'employee' and department_id = corp.my_dept() and (assignee_id = auth.uid() or created_by = auth.uid())));
create policy tasks_insert on public.tasks for insert to authenticated with check (
  corp.is_owner()
  or (corp.my_role() in ('department_manager','employee') and department_id = corp.my_dept()
      and (corp.my_role() = 'department_manager' or assignee_id is null or assignee_id = auth.uid())));
create policy tasks_update on public.tasks for update to authenticated
  using (corp.is_owner()
         or (corp.my_role() = 'department_manager' and department_id = corp.my_dept())
         or (corp.my_role() = 'employee' and department_id = corp.my_dept() and assignee_id = auth.uid()))
  with check (corp.is_owner()
         or (corp.my_role() = 'department_manager' and department_id = corp.my_dept())
         or (corp.my_role() = 'employee' and department_id = corp.my_dept() and assignee_id = auth.uid()));
create policy tasks_delete on public.tasks for delete to authenticated using (
  corp.is_owner() or (corp.my_role() = 'department_manager' and department_id = corp.my_dept()));

-- approvals: owner sees and decides all; others see only what they requested; request needs the permission
create policy appr_select on public.approvals for select to authenticated using (
  corp.is_owner() or requested_by = auth.uid());
create policy appr_insert on public.approvals for insert to authenticated with check (
  corp.has_perm('approvals.request') and (corp.is_owner() or department_id = corp.my_dept()));
create policy appr_update on public.approvals for update to authenticated
  using (corp.is_owner()) with check (corp.is_owner());

-- ---------- privileges (no delete on approvals: they are a record)
revoke all on public.tasks, public.approvals from anon, authenticated;
grant select, insert, update, delete on public.tasks to authenticated;
grant select, insert, update on public.approvals to authenticated;

-- ---------- department overview for the owner dashboard (counts only, owner only)
create or replace function public.corp_overview() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not corp.is_owner() then raise exception 'owner_only'; end if;
  return jsonb_build_object(
    'departments', (select coalesce(jsonb_agg(jsonb_build_object(
        'id', d.id, 'code', d.code, 'name_ar', d.name_ar,
        'staff', (select count(*) from public.staff_members s where s.department_id = d.id and s.active),
        'agents', (select count(*) from public.ai_agents a where a.department_id = d.id and a.status = 'active'),
        'open_tasks', (select count(*) from public.tasks t where t.department_id = d.id and t.status in ('open','in_progress')),
        'pending_approvals', (select count(*) from public.approvals p where p.department_id = d.id and p.status = 'pending')
      ) order by d.created_at, d.code), '[]'::jsonb) from public.departments d where d.active),
    'orders_total', (select count(*) from public.orders),
    'orders_pending', (select count(*) from public.orders where status = 'pending'));
end $$;
revoke all on function public.corp_overview() from public, anon;
grant execute on function public.corp_overview() to authenticated;
