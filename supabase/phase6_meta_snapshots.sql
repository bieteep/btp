-- PHASE 6: read-only snapshots of Meta Ads / Instagram data (pulled on demand through Claude).
-- Authenticated users cannot write; only the server side (service_role / migrations) can.
create table if not exists public.meta_snapshots (
  id          bigint generated always as identity primary key,
  kind        text not null check (kind in ('ad_account','campaign','ig_post')),
  source_id   text not null,
  captured_at timestamptz not null default now(),
  data        jsonb not null default '{}'::jsonb
);
create index if not exists meta_snap_idx on public.meta_snapshots(kind, source_id, captured_at desc);
alter table public.meta_snapshots enable row level security;
create policy meta_select on public.meta_snapshots for select to authenticated using (
  corp.in_depts(array['meta_ads','instagram_growth','marketing'])
  and ((kind in ('ad_account','campaign') and corp.has_perm('ads.read')) or (kind = 'ig_post' and corp.has_perm('instagram.read'))));
revoke all on public.meta_snapshots from anon, authenticated;
grant select on public.meta_snapshots to authenticated;
