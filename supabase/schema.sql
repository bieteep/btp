-- ============================================================
-- BTP chat + orders schema  (run once in Supabase > SQL Editor)
-- ============================================================
create extension if not exists pgcrypto;

-- ---------- roles ----------
create table if not exists public.admins(
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'staff' check (role in ('owner','staff')),
  created_at timestamptz not null default now());

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path=public as
$$ select exists(select 1 from public.admins where user_id=auth.uid()) $$;
create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path=public as
$$ select exists(select 1 from public.admins where user_id=auth.uid() and role='owner') $$;

-- ---------- customers / conversations / messages ----------
create table if not exists public.customers(
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null check (char_length(name) between 2 and 80),
  email text,
  phone text check (phone is null or phone ~ '^[0-9+ -]{7,20}$'),
  created_at timestamptz not null default now());

create table if not exists public.conversations(
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null unique references public.customers(id) on delete cascade,
  last_message_at timestamptz not null default now(),
  last_preview text,
  unread_admin int not null default 0,
  unread_customer int not null default 0,
  created_at timestamptz not null default now());

create table if not exists public.messages(
  id bigint generated always as identity primary key,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  sender_id uuid,
  sender_role text not null check (sender_role in ('customer','admin','system')),
  body text not null check (char_length(body) between 1 and 2000),
  product jsonb check (product is null or pg_column_size(product) < 30000),
  order_id uuid,
  created_at timestamptz not null default now());
create index if not exists messages_conv_idx on public.messages(conversation_id, created_at);

-- ---------- orders ----------
create sequence if not exists public.order_seq start 1001;
create table if not exists public.orders(
  id uuid primary key default gen_random_uuid(),
  order_no text not null unique default ('BTP-' || nextval('public.order_seq')),
  customer_id uuid not null references public.customers(id) on delete cascade,
  conversation_id uuid references public.conversations(id) on delete set null,
  name text not null check (char_length(name) between 2 and 80),
  phone text not null check (phone ~ '^[0-9+ -]{7,20}$'),
  items jsonb not null check (jsonb_typeof(items)='array' and jsonb_array_length(items) between 1 and 20),
  address text not null check (char_length(address) between 5 and 400),
  delivery_pref text check (delivery_pref is null or char_length(delivery_pref) <= 200),
  notes text check (notes is null or char_length(notes) <= 500),
  subtotal numeric(10,2) not null check (subtotal >= 0),
  delivery_fee numeric(10,2) not null default 0 check (delivery_fee between 0 and 100),
  total numeric(10,2) not null check (total >= 0),
  status text not null default 'pending' check (status in ('pending','accepted','rejected','preparing','shipped','delivered','cancelled')),
  admin_note text check (admin_note is null or char_length(admin_note) <= 500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now());
create index if not exists orders_customer_idx on public.orders(customer_id, created_at desc);
create index if not exists orders_status_idx on public.orders(status, created_at desc);

-- ---------- store online status ----------
create table if not exists public.store_status(
  id int primary key default 1 check (id = 1),
  online boolean not null default false,
  heartbeat timestamptz not null default now());
insert into public.store_status(id) values (1) on conflict do nothing;

-- ---------- triggers ----------
create or replace function public.trg_messages_before() returns trigger
language plpgsql as $$
begin
  if new.sender_role='customer' and (select count(*) from public.messages
       where conversation_id=new.conversation_id and sender_role='customer' and created_at > now()-interval '1 minute') >= 20 then
    raise exception 'too_many_messages';
  end if;
  return new;
end $$;
drop trigger if exists messages_before on public.messages;
create trigger messages_before before insert on public.messages for each row execute function public.trg_messages_before();

create or replace function public.trg_messages_after() returns trigger
language plpgsql security definer set search_path=public as $$
begin
  update public.conversations set
    last_message_at=new.created_at,
    last_preview=left(new.body,120),
    unread_admin = unread_admin + (case when new.sender_role='customer' then 1 else 0 end),
    unread_customer = unread_customer + (case when new.sender_role in ('admin','system') then 1 else 0 end)
  where id=new.conversation_id;
  return new;
end $$;
drop trigger if exists messages_after on public.messages;
create trigger messages_after after insert on public.messages for each row execute function public.trg_messages_after();

create or replace function public.trg_orders_status() returns trigger
language plpgsql security definer set search_path=public as $$
declare lbl text;
begin
  new.updated_at := now();
  if new.status is distinct from old.status and new.conversation_id is not null then
    lbl := case new.status when 'accepted' then 'تم قبول طلبك' when 'rejected' then 'نعتذر، تعذّر تنفيذ طلبك'
      when 'preparing' then 'طلبك قيد التجهيز' when 'shipped' then 'طلبك في الطريق إليك'
      when 'delivered' then 'تم تسليم طلبك، شكراً لك' when 'cancelled' then 'تم إلغاء طلبك' else 'تم تحديث حالة طلبك' end;
    insert into public.messages(conversation_id, sender_role, body, order_id)
      values (new.conversation_id, 'system', lbl || ' (' || new.order_no || ')', new.id);
  end if;
  return new;
end $$;
drop trigger if exists orders_status on public.orders;
create trigger orders_status before update on public.orders for each row execute function public.trg_orders_status();

-- ---------- RPCs ----------
create or replace function public.upsert_customer(p_name text, p_phone text default null)
returns uuid language plpgsql security definer set search_path=public as $$
declare uid uuid := auth.uid(); mail text; cid uuid;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  p_name := btrim(coalesce(p_name,''));
  if char_length(p_name) < 2 or char_length(p_name) > 80 then raise exception 'invalid_name'; end if;
  if p_phone is not null and btrim(p_phone)='' then p_phone := null; end if;
  select email into mail from auth.users where id=uid;
  insert into public.customers(id,name,email,phone) values (uid,p_name,mail,p_phone)
    on conflict (id) do update set name=excluded.name, phone=coalesce(excluded.phone, public.customers.phone);
  insert into public.conversations(customer_id) values (uid) on conflict (customer_id) do nothing;
  select id into cid from public.conversations where customer_id=uid;
  return cid;
end $$;

create or replace function public.place_order(p_name text, p_phone text, p_items jsonb, p_address text,
  p_pref text default null, p_notes text default null, p_fee numeric default 0)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid := auth.uid(); conv uuid; it jsonb; sub numeric := 0; q int; pr numeric; o public.orders; clean jsonb := '[]'::jsonb; summary text := '';
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  select id into conv from public.conversations where customer_id=uid;
  if conv is null then raise exception 'no_profile'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 20 then raise exception 'invalid_items'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    q := (it->>'qty')::int; pr := coalesce((it->>'price')::numeric,0);
    if q is null or q not between 1 and 99 or pr < 0 or pr > 100000 or coalesce(btrim(it->>'n'),'')='' then raise exception 'invalid_items'; end if;
    sub := sub + q*pr;
    clean := clean || jsonb_build_array(jsonb_build_object('n',left(it->>'n',120),'qty',q,'price',pr,
        'variant',left(coalesce(it->>'variant',''),200),'img',case when length(coalesce(it->>'img',''))<20000 then it->>'img' else null end));
    summary := summary || E'\n• ' || left(it->>'n',60) || ' × ' || q || coalesce(' (' || nullif(left(it->>'variant',80),'') || ')','');
  end loop;
  p_fee := least(greatest(coalesce(p_fee,0),0),100);
  insert into public.orders(customer_id,conversation_id,name,phone,items,address,delivery_pref,notes,subtotal,delivery_fee,total)
    values (uid,conv,btrim(p_name),btrim(p_phone),clean,btrim(p_address),nullif(btrim(coalesce(p_pref,'')),''),nullif(btrim(coalesce(p_notes,'')),''),sub,p_fee,sub+p_fee)
    returning * into o;
  insert into public.messages(conversation_id,sender_id,sender_role,body,order_id)
    values (conv,uid,'customer','طلب جديد ' || o.order_no || summary || E'\nالإجمالي: ' || o.total || ' د.أ', o.id);
  return jsonb_build_object('order_no',o.order_no,'id',o.id,'total',o.total);
end $$;

create or replace function public.mark_read(p_conv uuid) returns void
language plpgsql security definer set search_path=public as $$
begin
  if public.is_admin() then update public.conversations set unread_admin=0 where id=p_conv;
  else update public.conversations set unread_customer=0 where id=p_conv and customer_id=auth.uid(); end if;
end $$;

create or replace function public.store_heartbeat(p_online boolean) returns void
language plpgsql security definer set search_path=public as $$
begin
  if not public.is_admin() then raise exception 'forbidden'; end if;
  update public.store_status set online=p_online, heartbeat=now() where id=1;
end $$;

-- first owner: run once after you sign in to admin.html (see setup guide)
create or replace function public.claim_owner() returns boolean
language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if exists(select 1 from public.admins) then return false; end if;
  insert into public.admins(user_id,role) values (auth.uid(),'owner');
  return true;
end $$;

-- ---------- row level security ----------
alter table public.admins enable row level security;
alter table public.customers enable row level security;
alter table public.conversations enable row level security;
alter table public.messages enable row level security;
alter table public.orders enable row level security;
alter table public.store_status enable row level security;

drop policy if exists admins_sel on public.admins;     create policy admins_sel on public.admins for select to authenticated using (user_id=auth.uid() or public.is_owner());
drop policy if exists admins_ins on public.admins;     create policy admins_ins on public.admins for insert to authenticated with check (public.is_owner());
drop policy if exists admins_del on public.admins;     create policy admins_del on public.admins for delete to authenticated using (public.is_owner() and user_id<>auth.uid());
drop policy if exists cust_sel on public.customers;    create policy cust_sel on public.customers for select to authenticated using (id=auth.uid() or public.is_admin());
drop policy if exists conv_sel on public.conversations;create policy conv_sel on public.conversations for select to authenticated using (customer_id=auth.uid() or public.is_admin());
drop policy if exists msg_sel on public.messages;      create policy msg_sel on public.messages for select to authenticated
  using (public.is_admin() or exists(select 1 from public.conversations c where c.id=conversation_id and c.customer_id=auth.uid()));
drop policy if exists msg_ins_c on public.messages;    create policy msg_ins_c on public.messages for insert to authenticated
  with check (sender_role='customer' and sender_id=auth.uid() and order_id is null and exists(select 1 from public.conversations c where c.id=conversation_id and c.customer_id=auth.uid()));
drop policy if exists msg_ins_a on public.messages;    create policy msg_ins_a on public.messages for insert to authenticated
  with check (public.is_admin() and sender_role='admin' and sender_id=auth.uid() and order_id is null);
drop policy if exists ord_sel on public.orders;        create policy ord_sel on public.orders for select to authenticated using (customer_id=auth.uid() or public.is_admin());
drop policy if exists ord_upd on public.orders;        create policy ord_upd on public.orders for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists st_sel on public.store_status;   create policy st_sel on public.store_status for select to anon, authenticated using (true);

-- ---------- privileges (defence in depth) ----------
revoke all on public.admins, public.customers, public.conversations, public.messages, public.orders, public.store_status from anon, authenticated;
grant select on public.store_status to anon, authenticated;
grant select on public.customers, public.conversations, public.messages, public.orders to authenticated;
grant select, insert, delete on public.admins to authenticated;
grant insert (conversation_id, sender_id, sender_role, body, product) on public.messages to authenticated;
grant update (status, admin_note) on public.orders to authenticated;
revoke all on function public.upsert_customer(text,text), public.place_order(text,text,jsonb,text,text,text,numeric), public.mark_read(uuid),
  public.store_heartbeat(boolean), public.claim_owner() from public, anon;
grant execute on function public.upsert_customer(text,text), public.place_order(text,text,jsonb,text,text,text,numeric), public.mark_read(uuid),
  public.store_heartbeat(boolean), public.claim_owner() to authenticated;

-- ---------- realtime ----------
do $$ begin
  begin alter publication supabase_realtime add table public.messages; exception when others then null; end;
  begin alter publication supabase_realtime add table public.orders; exception when others then null; end;
  begin alter publication supabase_realtime add table public.conversations; exception when others then null; end;
  begin alter publication supabase_realtime add table public.store_status; exception when others then null; end;
end $$;
