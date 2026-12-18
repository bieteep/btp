-- =====================================================================
-- BTP Corporate OS - PHASE 9: smart alerts + executive reports
-- Additive only. No scheduled/automatic runs, no paid services:
--  * corp_alerts()   = live, read-only checks evaluated when the dashboard opens,
--                      each alert shown only to people allowed to see its data.
--  * reports table   = executive reports, OWNER ONLY (they may include profit).
--  * corp_save_report() = owner takes a frozen snapshot of the numbers; the written
--                      analysis (body) is added on request through Claude.
-- =====================================================================

create or replace function public.corp_alerts() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare a jsonb := '[]'::jsonb; n int; today date := (now() at time zone 'Asia/Amman')::date;
begin
  if auth.uid() is null or corp.my_role() is null then raise exception 'forbidden'; end if;

  if corp.in_depts(array['operations','finance','business_intelligence']) and corp.has_perm('inventory.read') then
    select count(*) into n from public.inventory_items where active and stock <= reorder_level;
    if n > 0 then a := a || jsonb_build_array(jsonb_build_object('code','low_stock','level','warn','count',n,'text','منتجات قاربت على النفاد','tab','inv')); end if;
  end if;

  if corp.in_depts(array['sales','customer_service','operations']) and corp.has_perm('orders.read') then
    select count(*) into n from public.sales_orders where status = 'new' and created_at < now() - interval '24 hours';
    if n > 0 then a := a || jsonb_build_array(jsonb_build_object('code','orders_stale','level','high','count',n,'text','طلبات جديدة لم تُؤكَّد منذ أكثر من 24 ساعة','tab','sorders')); end if;
  end if;

  if corp.in_depts(array['customer_service','sales']) and corp.has_perm('support.read') then
    select count(*) into n from public.support_cases where status <> 'resolved' and created_at < now() - interval '24 hours';
    if n > 0 then a := a || jsonb_build_array(jsonb_build_object('code','support_stale','level','high','count',n,'text','حالات دعم مفتوحة أكثر من 24 ساعة','tab','cases')); end if;
  end if;

  if corp.in_depts(array['sales','customer_service']) and corp.has_perm('leads.read') then
    select count(*) into n from public.leads where stage = 'new' and created_at < now() - interval '3 days';
    if n > 0 then a := a || jsonb_build_array(jsonb_build_object('code','leads_stale','level','warn','count',n,'text','عملاء محتملون بلا تواصل منذ 3 أيام','tab','leads')); end if;
  end if;

  if corp.in_depts(array['content_creation','marketing','instagram_growth']) and corp.has_perm('content.write') then
    select count(*) into n from public.content_items where status = 'review' and updated_at < now() - interval '3 days';
    if n > 0 then a := a || jsonb_build_array(jsonb_build_object('code','content_review','level','warn','count',n,'text','محتوى ينتظر الاعتماد منذ 3 أيام','tab','content')); end if;
  end if;

  if corp.in_depts(array['meta_ads','marketing']) and corp.has_perm('ads.read') then
    select count(*) into n from (select distinct on (source_id) data from public.meta_snapshots where kind = 'ad_account' order by source_id, captured_at desc) s
      where coalesce(s.data->>'status','') <> 'ACTIVE';
    if n > 0 then a := a || jsonb_build_array(jsonb_build_object('code','ad_account','level','high','count',n,'text','حسابات إعلانات غير نشطة (راجعي Billing في Meta)','tab','meta')); end if;
  end if;

  if corp.is_owner() then
    select count(*) into n from public.approvals where status = 'pending';
    if n > 0 then a := a || jsonb_build_array(jsonb_build_object('code','approvals','level','high','count',n,'text','طلبات موافقة بانتظار قرارك','tab','appr')); end if;
    select count(*) into n from public.tasks where status in ('open','in_progress') and due_date < today;
    if n > 0 then a := a || jsonb_build_array(jsonb_build_object('code','tasks_overdue','level','warn','count',n,'text','مهام تجاوزت موعدها','tab','home')); end if;
  else
    select count(*) into n from public.tasks where status in ('open','in_progress') and due_date < today and assignee_id = auth.uid();
    if n > 0 then a := a || jsonb_build_array(jsonb_build_object('code','tasks_overdue','level','warn','count',n,'text','مهامك التي تجاوزت موعدها','tab','home')); end if;
  end if;
  return a;
end $$;
revoke all on function public.corp_alerts() from public, anon;
grant execute on function public.corp_alerts() to authenticated;

create table if not exists public.reports (
  id          uuid primary key default gen_random_uuid(),
  kind        text not null default 'weekly' check (kind in ('weekly','monthly','custom')),
  title       text not null check (char_length(btrim(title)) between 2 and 160),
  period_from date not null,
  period_to   date not null check (period_to >= period_from),
  metrics     jsonb not null default '{}'::jsonb,
  body        text,
  created_by  uuid,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
alter table public.reports enable row level security;

drop trigger if exists trg_touch_reports on public.reports;
create trigger trg_touch_reports before update on public.reports for each row execute function corp.touch_updated();
drop trigger if exists trg_stamp_reports on public.reports;
create trigger trg_stamp_reports before insert or update on public.reports for each row execute function corp.guard_stamp();
drop trigger if exists trg_audit_reports on public.reports;
create trigger trg_audit_reports after insert or update or delete on public.reports for each row execute function corp.audit_row();

drop policy if exists rep_owner on public.reports;
create policy rep_owner on public.reports for all to authenticated using (corp.is_owner()) with check (corp.is_owner());
revoke all on public.reports from anon;
grant select, insert, update, delete on public.reports to authenticated;

-- owner freezes today's numbers (sales analytics + profit) into a report row
create or replace function public.corp_save_report(p_kind text, p_from date, p_to date, p_title text) returns uuid
language plpgsql security definer set search_path = public as $$
declare rid uuid; m jsonb;
begin
  if not corp.is_owner() then raise exception 'owner_only'; end if;
  m := jsonb_build_object('bi', public.corp_bi(p_from, p_to), 'profit', public.corp_profit(p_from, p_to), 'saved_at', now());
  insert into public.reports(kind, title, period_from, period_to, metrics)
    values (p_kind, p_title, p_from, p_to, m) returning id into rid;
  return rid;
end $$;
revoke all on function public.corp_save_report(text,date,date,text) from public, anon;
grant execute on function public.corp_save_report(text,date,date,text) to authenticated;
