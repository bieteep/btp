-- =====================================================================
-- BTP Corporate OS - PHASE 4: CRM (leads), manual sales orders, support cases
-- Additive only. Existing store/chat tables are not touched.
-- Access = department (sales / customer_service) + the phase-2 permissions.
-- =====================================================================

-- helper: is the caller an active owner, or staff of one of these departments?
create or replace function corp.in_depts(p_codes text[]) returns boolean
language sql stable security definer set search_path = public as $$
  select corp.is_owner() or exists (
    select 1 from public.staff_members s join public.departments d on d.id = s.department_id
    where s.user_id = auth.uid() and s.active and d.code = any(p_codes))
$$;
revoke all on function corp.in_depts(text[]) from public, anon, authenticated;
grant execute on function corp.in_depts(text[]) to authenticated;

create table if not exists public.leads (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (char_length(btrim(name)) between 2 and 80),
  phone      text check (phone is null or phone ~ '^[0-9+ ]{6,20}$'),
  source     text not null default 'other' check (source in ('instagram','whatsapp','store','referral','other')),
  stage      text not null default 'new' check (stage in ('new','contacted','interested','ordered','lost')),
  notes      text,
  owner_id   uuid references public.staff_members(user_id) on delete set null,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists leads_stage_idx on public.leads(stage, created_at desc);

create table if not exists public.sales_orders (
  id            uuid primary key default gen_random_uuid(),
  order_no      text unique,
  lead_id       uuid references public.leads(id) on delete set null,
  customer_name text not null check (char_length(btrim(customer_name)) between 2 and 80),
  phone         text check (phone is null or phone ~ '^[0-9+ ]{6,20}$'),
  address       text,
  channel       text not null default 'whatsapp' check (channel in ('whatsapp','instagram','store','other')),
  items         jsonb not null default '[]'::jsonb check (jsonb_typeof(items) = 'array'),
  subtotal      numeric(10,2) not null check (subtotal >= 0),
  discount      numeric(10,2) not null default 0 check (discount >= 0),
  delivery_fee  numeric(10,2) not null default 0 check (delivery_fee >= 0),
  total         numeric(10,2) not null default 0,
  pay           text check (pay is null or pay in ('cash','click')),
  status        text not null default 'new' check (status in ('new','confirmed','preparing','shipped','delivered','cancelled')),
  notes         text,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  constraint so_discount_le_subtotal check (discount <= subtotal)
);
create sequence if not exists public.sales_order_seq start 2001;
create index if not exists so_status_idx on public.sales_orders(status, created_at desc);

create table if not exists public.support_cases (
  id            uuid primary key default gen_random_uuid(),
  customer_name text not null check (char_length(btrim(customer_name)) between 2 and 80),
  phone         text check (phone is null or phone ~ '^[0-9+ ]{6,20}$'),
  subject       text not null check (char_length(btrim(subject)) between 2 and 160),
  details       text,
  status        text not null default 'open' check (status in ('open','pending','resolved')),
  priority      text not null default 'normal' check (priority in ('low','normal','high')),
  assignee_id   uuid references public.staff_members(user_id) on delete set null,
  sales_order_id uuid references public.sales_orders(id) on delete set null,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  resolved_at   timestamptz
);
create index if not exists sc_status_idx on public.support_cases(status, created_at desc);

-- ---------- triggers
create or replace function corp.touch_updated() returns trigger
language plpgsql set search_path = '' as $$
begin new.updated_at := now(); return new; end $$;

create or replace function corp.guard_lead() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then new.created_by := coalesce(auth.uid(), new.created_by); end if;
  return new;
end $$;

-- the server computes order_no and total; clients cannot forge them
create or replace function corp.guard_sales_order() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.created_by := coalesce(auth.uid(), new.created_by);
    new.order_no := 'W-' || nextval('public.sales_order_seq');
  else
    new.order_no := old.order_no; new.created_by := old.created_by;
  end if;
  new.total := new.subtotal - new.discount + new.delivery_fee;
  return new;
end $$;

create or replace function corp.guard_support_case() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then new.created_by := coalesce(auth.uid(), new.created_by); end if;
  new.resolved_at := case when new.status = 'resolved' then coalesce(case when tg_op = 'UPDATE' then old.resolved_at end, now()) else null end;
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array['leads','sales_orders','support_cases'] loop
    execute format('drop trigger if exists trg_touch_%1$s on public.%1$I', t);
    execute format('create trigger trg_touch_%1$s before update on public.%1$I for each row execute function corp.touch_updated()', t);
    execute format('drop trigger if exists trg_audit_%1$s on public.%1$I', t);
    execute format('create trigger trg_audit_%1$s after insert or update or delete on public.%1$I for each row execute function corp.audit_row()', t);
  end loop;
end $$;
drop trigger if exists trg_guard_lead on public.leads;
create trigger trg_guard_lead before insert on public.leads for each row execute function corp.guard_lead();
drop trigger if exists trg_guard_sales_order on public.sales_orders;
create trigger trg_guard_sales_order before insert or update on public.sales_orders for each row execute function corp.guard_sales_order();
drop trigger if exists trg_guard_support_case on public.support_cases;
create trigger trg_guard_support_case before insert or update on public.support_cases for each row execute function corp.guard_support_case();

-- ---------- RLS
alter table public.leads         enable row level security;
alter table public.sales_orders  enable row level security;
alter table public.support_cases enable row level security;

-- leads: sales + customer service staff (and owner). read/write follow the phase-2 permissions.
create policy leads_select on public.leads for select to authenticated
  using (corp.in_depts(array['sales','customer_service']) and corp.has_perm('leads.read'));
create policy leads_insert on public.leads for insert to authenticated
  with check (corp.in_depts(array['sales','customer_service']) and corp.has_perm('leads.write'));
create policy leads_update on public.leads for update to authenticated
  using (corp.in_depts(array['sales','customer_service']) and corp.has_perm('leads.write'))
  with check (corp.in_depts(array['sales','customer_service']) and corp.has_perm('leads.write'));
create policy leads_delete on public.leads for delete to authenticated
  using (corp.is_owner() or (corp.my_role() = 'department_manager' and corp.in_depts(array['sales'])));

-- sales orders: read for orders.read; create/update only orders.write (managers + owner); delete owner only
create policy so_select on public.sales_orders for select to authenticated
  using (corp.in_depts(array['sales','customer_service','operations','finance']) and corp.has_perm('orders.read'));
create policy so_insert on public.sales_orders for insert to authenticated
  with check (corp.in_depts(array['sales','customer_service']) and corp.has_perm('orders.write'));
create policy so_update on public.sales_orders for update to authenticated
  using (corp.in_depts(array['sales','customer_service','operations']) and corp.has_perm('orders.write'))
  with check (corp.in_depts(array['sales','customer_service','operations']) and corp.has_perm('orders.write'));
create policy so_delete on public.sales_orders for delete to authenticated using (corp.is_owner());

-- support cases: customer service + sales (and owner), support.read / support.write
create policy sc_select on public.support_cases for select to authenticated
  using (corp.in_depts(array['customer_service','sales']) and corp.has_perm('support.read'));
create policy sc_insert on public.support_cases for insert to authenticated
  with check (corp.in_depts(array['customer_service','sales']) and corp.has_perm('support.write'));
create policy sc_update on public.support_cases for update to authenticated
  using (corp.in_depts(array['customer_service','sales']) and corp.has_perm('support.write'))
  with check (corp.in_depts(array['customer_service','sales']) and corp.has_perm('support.write'));
create policy sc_delete on public.support_cases for delete to authenticated using (corp.is_owner());

revoke all on public.leads, public.sales_orders, public.support_cases from anon, authenticated;
grant select, insert, update, delete on public.leads, public.sales_orders, public.support_cases to authenticated;
grant usage, select on sequence public.sales_order_seq to authenticated;
