-- =====================================================================
-- BTP Corporate OS - PHASE 8: business intelligence + decision log
-- Additive only. corp_bi() is READ-ONLY and returns aggregates (no costs/profit:
-- those stay in corp_profit for finance). Decision log = new table.
-- =====================================================================

create or replace function public.corp_bi(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare res jsonb;
begin
  if not (corp.in_depts(array['business_intelligence','decision_support','finance']) and corp.has_perm('reports.read')) then
    raise exception 'forbidden';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then raise exception 'bad_range'; end if;
  with o as (
    select * from public.sales_orders
    where status <> 'cancelled' and (created_at at time zone 'Asia/Amman')::date between p_from and p_to),
  daily as (select (created_at at time zone 'Asia/Amman')::date d, count(*) n, sum(subtotal-discount) rev from o group by 1 order by 1),
  chan as (select channel, count(*) n, sum(subtotal-discount) rev from o group by 1 order by 3 desc),
  prod as (
    select x.name, sum(x.qty) qty, sum(x.qty * coalesce(x.price,0)) rev
    from o, jsonb_to_recordset(case when jsonb_typeof(o.items)='array' then o.items else '[]'::jsonb end) as x(name text, qty int, price numeric)
    where x.name is not null and x.qty is not null group by 1 order by 3 desc limit 10),
  rep as (select count(*) filter (where c>1) repeat_c, count(*) all_c from (select phone, count(*) c from o where phone is not null group by phone) t),
  lf as (select stage, count(*) n from public.leads where (created_at at time zone 'Asia/Amman')::date between p_from and p_to group by 1),
  sp as (select count(*) filter (where status<>'resolved') open_n, count(*) filter (where status='resolved') done_n,
                round(avg(extract(epoch from (resolved_at - created_at))/3600) filter (where resolved_at is not null)::numeric,1) avg_hours
         from public.support_cases where (created_at at time zone 'Asia/Amman')::date between p_from and p_to),
  ct as (select status, count(*) n from public.content_items group by 1),
  low as (select name, stock, reorder_level from public.inventory_items where active and stock <= reorder_level order by stock limit 20)
  select jsonb_build_object(
    'from', p_from, 'to', p_to,
    'orders', (select count(*) from o),
    'revenue', (select coalesce(sum(subtotal-discount),0) from o),
    'avg_order', (select coalesce(round(avg(subtotal-discount),2),0) from o),
    'daily', coalesce((select jsonb_agg(jsonb_build_object('d',d,'orders',n,'revenue',rev) order by d) from daily),'[]'),
    'by_channel', coalesce((select jsonb_agg(jsonb_build_object('channel',channel,'orders',n,'revenue',rev)) from chan),'[]'),
    'top_products', coalesce((select jsonb_agg(jsonb_build_object('name',name,'qty',qty,'revenue',rev)) from prod),'[]'),
    'customers', (select jsonb_build_object('buyers',all_c,'repeat',repeat_c) from rep),
    'leads', coalesce((select jsonb_object_agg(stage,n) from lf),'{}'),
    'support', (select jsonb_build_object('open',open_n,'resolved',done_n,'avg_hours',avg_hours) from sp),
    'content', coalesce((select jsonb_object_agg(status,n) from ct),'{}'),
    'low_stock', coalesce((select jsonb_agg(jsonb_build_object('name',name,'stock',stock,'reorder',reorder_level)) from low),'[]')
  ) into res;
  return res;
end $$;
revoke all on function public.corp_bi(date,date) from public, anon;
grant execute on function public.corp_bi(date,date) to authenticated;

create table if not exists public.decisions (
  id         uuid primary key default gen_random_uuid(),
  title      text not null check (char_length(btrim(title)) between 2 and 160),
  context    text,
  options    text,
  chosen     text,
  status     text not null default 'open' check (status in ('open','decided','dropped')),
  decided_on date,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.decisions enable row level security;

drop trigger if exists trg_touch_decisions on public.decisions;
create trigger trg_touch_decisions before update on public.decisions for each row execute function corp.touch_updated();
drop trigger if exists trg_stamp_decisions on public.decisions;
create trigger trg_stamp_decisions before insert or update on public.decisions for each row execute function corp.guard_stamp();
drop trigger if exists trg_audit_decisions on public.decisions;
create trigger trg_audit_decisions after insert or update or delete on public.decisions for each row execute function corp.audit_row();

drop policy if exists dec_select on public.decisions;
create policy dec_select on public.decisions for select to authenticated
  using (corp.in_depts(array['decision_support','business_intelligence','ceo_office']) and corp.has_perm('reports.read'));
drop policy if exists dec_insert on public.decisions;
create policy dec_insert on public.decisions for insert to authenticated
  with check (corp.in_depts(array['decision_support','business_intelligence']) and corp.has_perm('reports.write'));
drop policy if exists dec_update on public.decisions;
create policy dec_update on public.decisions for update to authenticated
  using (corp.in_depts(array['decision_support','business_intelligence']) and corp.has_perm('reports.write'))
  with check (corp.in_depts(array['decision_support','business_intelligence']) and corp.has_perm('reports.write'));
drop policy if exists dec_delete on public.decisions;
create policy dec_delete on public.decisions for delete to authenticated using (corp.is_owner());
revoke all on public.decisions from anon;
grant select, insert, update, delete on public.decisions to authenticated;
