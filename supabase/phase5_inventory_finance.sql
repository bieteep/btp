-- =====================================================================
-- BTP Corporate OS - PHASE 5: inventory, stock movements, expenses, profit
-- Additive only. The store (index.html / its products) is NOT connected to
-- these tables yet: they hold data the owner enters through the system.
-- =====================================================================

create table if not exists public.inventory_items (
  id            uuid primary key default gen_random_uuid(),
  sku           text unique check (sku is null or sku ~ '^[A-Za-z0-9_-]{2,40}$'),
  name          text not null check (char_length(btrim(name)) between 2 and 120),
  category      text,
  cost          numeric(10,2) not null default 0 check (cost >= 0),
  price         numeric(10,2) not null default 0 check (price >= 0),
  stock         integer not null default 0 check (stock >= 0),
  reorder_level integer not null default 3 check (reorder_level >= 0),
  active        boolean not null default true,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create table if not exists public.stock_movements (
  id         bigint generated always as identity primary key,
  item_id    uuid not null references public.inventory_items(id) on delete restrict,
  qty        integer not null check (qty <> 0),
  reason     text not null check (reason in ('opening','purchase','sale','return','adjustment','damage')),
  unit_cost  numeric(10,2) check (unit_cost is null or unit_cost >= 0),
  order_id   uuid references public.sales_orders(id) on delete restrict,
  note       text,
  created_by uuid,
  at         timestamptz not null default now(),
  constraint sm_sign check ((reason in ('opening','purchase','return') and qty > 0) or (reason in ('sale','damage') and qty < 0) or reason = 'adjustment')
);
create index if not exists sm_item_idx  on public.stock_movements(item_id, at desc);
create index if not exists sm_order_idx on public.stock_movements(order_id);

create table if not exists public.expenses (
  id         uuid primary key default gen_random_uuid(),
  category   text not null check (char_length(btrim(category)) between 2 and 40),
  amount     numeric(10,2) not null check (amount > 0),
  note       text,
  spent_on   date not null default current_date,
  created_by uuid,
  created_at timestamptz not null default now()
);
create index if not exists exp_date_idx on public.expenses(spent_on desc);

-- ---------- triggers
create or replace function corp.guard_item() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.stock := 0; new.created_by := coalesce(auth.uid(), new.created_by);
  else
    if new.stock is distinct from old.stock and coalesce(current_setting('corp.mv', true), '') <> '1' then
      raise exception 'stock can only change through stock movements';
    end if;
    new.updated_at := now();
  end if;
  return new;
end $$;

-- every movement locks the item, refuses negative stock, snapshots the cost, then updates stock
create or replace function corp.apply_movement() returns trigger
language plpgsql security definer set search_path = public as $$
declare it public.inventory_items;
begin
  select * into it from public.inventory_items where id = new.item_id for update;
  if it.id is null then raise exception 'item_not_found'; end if;
  if it.stock + new.qty < 0 then raise exception 'insufficient_stock'; end if;
  new.created_by := coalesce(auth.uid(), new.created_by);
  if new.reason = 'purchase' and new.unit_cost is not null then
    perform set_config('corp.mv', '1', true);
    update public.inventory_items set cost = new.unit_cost where id = it.id;
  elsif new.unit_cost is null then
    new.unit_cost := it.cost;
  end if;
  perform set_config('corp.mv', '1', true);
  update public.inventory_items set stock = stock + new.qty where id = it.id;
  perform set_config('corp.mv', '', true);
  return new;
end $$;

create or replace function corp.immutable() returns trigger
language plpgsql set search_path = '' as $$
begin raise exception '% is append-only', tg_table_name; end $$;

create or replace function corp.guard_expense() returns trigger
language plpgsql security definer set search_path = public as $$
begin if tg_op = 'INSERT' then new.created_by := coalesce(auth.uid(), new.created_by); end if; return new; end $$;

-- a cancelled order returns its stock exactly once; it can never be un-cancelled
create or replace function corp.order_cancel_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.status = 'cancelled' and new.status <> 'cancelled' then
    raise exception 'a cancelled order cannot be reopened';
  end if;
  return new;
end $$;
create or replace function corp.order_cancel_restock() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record;
begin
  if old.status <> 'cancelled' and new.status = 'cancelled' then
    for r in select item_id, -sum(qty) as q from public.stock_movements
             where order_id = new.id and reason in ('sale') group by item_id having -sum(qty) > 0 loop
      insert into public.stock_movements(item_id, qty, reason, order_id, note)
      values (r.item_id, r.q, 'return', new.id, 'order cancelled ' || coalesce(new.order_no, ''));
    end loop;
  end if;
  return null;
end $$;

drop trigger if exists trg_guard_item on public.inventory_items;
create trigger trg_guard_item before insert or update on public.inventory_items for each row execute function corp.guard_item();
drop trigger if exists trg_apply_movement on public.stock_movements;
create trigger trg_apply_movement before insert on public.stock_movements for each row execute function corp.apply_movement();
drop trigger if exists trg_sm_immutable on public.stock_movements;
create trigger trg_sm_immutable before update or delete on public.stock_movements for each row execute function corp.immutable();
drop trigger if exists trg_sm_immutable_t on public.stock_movements;
create trigger trg_sm_immutable_t before truncate on public.stock_movements for each statement execute function corp.immutable();
drop trigger if exists trg_guard_expense on public.expenses;
create trigger trg_guard_expense before insert on public.expenses for each row execute function corp.guard_expense();
drop trigger if exists trg_order_cancel_guard on public.sales_orders;
create trigger trg_order_cancel_guard before update on public.sales_orders for each row execute function corp.order_cancel_guard();
drop trigger if exists trg_order_cancel_restock on public.sales_orders;
create trigger trg_order_cancel_restock after update on public.sales_orders for each row execute function corp.order_cancel_restock();
do $$
declare t text;
begin
  foreach t in array array['inventory_items','stock_movements','expenses'] loop
    execute format('drop trigger if exists trg_audit_%1$s on public.%1$I', t);
    execute format('create trigger trg_audit_%1$s after insert or update or delete on public.%1$I for each row execute function corp.audit_row()', t);
  end loop;
end $$;

-- ---------- RLS
alter table public.inventory_items enable row level security;
alter table public.stock_movements enable row level security;
alter table public.expenses        enable row level security;

create policy inv_select on public.inventory_items for select to authenticated
  using (corp.in_depts(array['operations','sales','customer_service','finance']) and corp.has_perm('inventory.read'));
create policy inv_insert on public.inventory_items for insert to authenticated
  with check (corp.in_depts(array['operations','sales']) and corp.has_perm('inventory.write'));
create policy inv_update on public.inventory_items for update to authenticated
  using (corp.in_depts(array['operations','sales']) and corp.has_perm('inventory.write'))
  with check (corp.in_depts(array['operations','sales']) and corp.has_perm('inventory.write'));
create policy inv_delete on public.inventory_items for delete to authenticated using (corp.is_owner());

create policy sm_select on public.stock_movements for select to authenticated
  using (corp.in_depts(array['operations','sales','customer_service','finance']) and corp.has_perm('inventory.read'));
create policy sm_insert on public.stock_movements for insert to authenticated
  with check (reason in ('opening','purchase','adjustment','damage')
              and corp.in_depts(array['operations','sales']) and corp.has_perm('inventory.write'));

create policy exp_select on public.expenses for select to authenticated
  using (corp.in_depts(array['finance']) and corp.has_perm('finance.read'));
create policy exp_insert on public.expenses for insert to authenticated with check (corp.has_perm('finance.write'));
create policy exp_update on public.expenses for update to authenticated using (corp.has_perm('finance.write')) with check (corp.has_perm('finance.write'));
create policy exp_delete on public.expenses for delete to authenticated using (corp.has_perm('finance.write'));

revoke all on public.inventory_items, public.stock_movements, public.expenses from anon, authenticated;
grant select, insert, update, delete on public.inventory_items to authenticated;
grant select, insert on public.stock_movements to authenticated;
grant select, insert, update, delete on public.expenses to authenticated;

-- ---------- RPC: create an order from inventory lines (atomic: order + stock deduction)
create or replace function public.corp_create_order(
  p_name text, p_phone text, p_address text, p_channel text, p_pay text, p_notes text,
  p_lines jsonb, p_discount numeric default 0, p_fee numeric default 0) returns uuid
language plpgsql security definer set search_path = public as $$
declare l jsonb; it public.inventory_items; q int; sub numeric := 0; snap jsonb := '[]'::jsonb; oid uuid;
begin
  if not (corp.in_depts(array['sales','customer_service']) and corp.has_perm('orders.write')) then raise exception 'forbidden'; end if;
  if jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) = 0 then raise exception 'no_lines'; end if;
  for l in select * from jsonb_array_elements(p_lines) loop
    q := (l->>'qty')::int;
    if q is null or q <= 0 then raise exception 'bad_qty'; end if;
    select * into it from public.inventory_items where id = (l->>'item_id')::uuid and active;
    if it.id is null then raise exception 'item_not_found'; end if;
    sub := sub + it.price * q;
    snap := snap || jsonb_build_array(jsonb_build_object('item_id', it.id, 'name', it.name, 'qty', q, 'price', it.price));
  end loop;
  insert into public.sales_orders(customer_name, phone, address, channel, pay, notes, items, subtotal, discount, delivery_fee)
    values (p_name, p_phone, p_address, coalesce(p_channel,'whatsapp'), p_pay, p_notes, snap, sub, coalesce(p_discount,0), coalesce(p_fee,0))
    returning id into oid;
  for l in select * from jsonb_array_elements(p_lines) loop
    insert into public.stock_movements(item_id, qty, reason, order_id)
      values ((l->>'item_id')::uuid, -((l->>'qty')::int), 'sale', oid);
  end loop;
  return oid;
end $$;
revoke all on function public.corp_create_order(text,text,text,text,text,text,jsonb,numeric,numeric) from public, anon;
grant execute on function public.corp_create_order(text,text,text,text,text,text,jsonb,numeric,numeric) to authenticated;

-- ---------- RPC: profit report (owner, or finance department with finance.read)
create or replace function public.corp_profit(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare rev numeric; cogs numeric; exp numeric; invv numeric; low int; ords int; dlv numeric;
begin
  if not (corp.in_depts(array['finance']) and corp.has_perm('finance.read')) then raise exception 'forbidden'; end if;
  select coalesce(sum(subtotal - discount),0), count(*), coalesce(sum(delivery_fee),0) into rev, ords, dlv from public.sales_orders
    where status <> 'cancelled' and (created_at at time zone 'Asia/Amman')::date between p_from and p_to;
  select coalesce(sum(-qty * coalesce(unit_cost,0)),0) into cogs from public.stock_movements
    where reason in ('sale','return') and (at at time zone 'Asia/Amman')::date between p_from and p_to;
  select coalesce(sum(amount),0) into exp from public.expenses where spent_on between p_from and p_to;
  select coalesce(sum(stock * cost),0), count(*) filter (where stock <= reorder_level and active) into invv, low from public.inventory_items;
  return jsonb_build_object('from', p_from, 'to', p_to, 'orders', ords, 'revenue', rev, 'delivery_fees', dlv, 'cogs', cogs,
    'gross_profit', rev - cogs, 'expenses', exp, 'net_profit', rev - cogs - exp, 'inventory_value', invv, 'low_stock_items', low);
end $$;
revoke all on function public.corp_profit(date,date) from public, anon;
grant execute on function public.corp_profit(date,date) to authenticated;
