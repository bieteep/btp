-- =====================================================================
-- BTP Corporate OS - PHASE 7: content studio, market research, competitors
-- Additive only. No existing table is changed. No automatic AI runs:
-- drafts/analysis are written on request through Claude and stored here.
-- Reuses phase-2 permissions: content.write, research.read, research.write.
-- =====================================================================

create table if not exists public.competitors (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (char_length(btrim(name)) between 2 and 80),
  instagram  text check (instagram is null or instagram ~ '^[A-Za-z0-9._]{1,40}$'),
  website    text check (website is null or website ~* '^https?://'),
  price_level text check (price_level is null or price_level in ('low','mid','high')),
  strengths  text,
  weaknesses text,
  notes      text,
  created_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.research_notes (
  id            uuid primary key default gen_random_uuid(),
  kind          text not null default 'market' check (kind in ('market','competitor','trend','customer','idea')),
  title         text not null check (char_length(btrim(title)) between 2 and 160),
  body          text,
  source_url    text check (source_url is null or source_url ~* '^https?://'),
  competitor_id uuid references public.competitors(id) on delete set null,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index if not exists rn_kind_idx on public.research_notes(kind, created_at desc);

create table if not exists public.content_items (
  id            uuid primary key default gen_random_uuid(),
  title         text not null check (char_length(btrim(title)) between 2 and 160),
  platform      text not null default 'instagram' check (platform in ('instagram','facebook','tiktok','story','other')),
  format        text not null default 'reel' check (format in ('reel','post','story','carousel','ad')),
  caption       text,
  hashtags      text,
  status        text not null default 'idea' check (status in ('idea','draft','review','approved','scheduled','published')),
  scheduled_for date,
  assignee_id   uuid references public.staff_members(user_id) on delete set null,
  created_by    uuid,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create index if not exists ci_status_idx on public.content_items(status, scheduled_for);

-- ---------- triggers
create or replace function corp.guard_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then new.created_by := coalesce(auth.uid(), new.created_by);
  else new.created_by := old.created_by; end if;
  return new;
end $$;

-- only owner/manager can approve, schedule or publish; employees cannot edit approved content
create or replace function corp.guard_content() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and corp.my_role() is distinct from 'owner'
     and corp.my_role() is distinct from 'department_manager' then
    if new.status in ('approved','scheduled','published') then
      raise exception 'approval_required' using errcode = '42501';
    end if;
    if tg_op = 'UPDATE' and old.status in ('approved','scheduled','published') then
      raise exception 'approved_content_locked' using errcode = '42501';
    end if;
  end if;
  return new;
end $$;

do $$
declare t text;
begin
  foreach t in array array['competitors','research_notes','content_items'] loop
    execute format('drop trigger if exists trg_touch_%1$s on public.%1$I', t);
    execute format('create trigger trg_touch_%1$s before update on public.%1$I for each row execute function corp.touch_updated()', t);
    execute format('drop trigger if exists trg_stamp_%1$s on public.%1$I', t);
    execute format('create trigger trg_stamp_%1$s before insert or update on public.%1$I for each row execute function corp.guard_stamp()', t);
    execute format('drop trigger if exists trg_audit_%1$s on public.%1$I', t);
    execute format('create trigger trg_audit_%1$s after insert or update or delete on public.%1$I for each row execute function corp.audit_row()', t);
  end loop;
end $$;
drop trigger if exists trg_guard_content on public.content_items;
create trigger trg_guard_content before insert or update on public.content_items for each row execute function corp.guard_content();

-- ---------- RLS
alter table public.competitors    enable row level security;
alter table public.research_notes enable row level security;
alter table public.content_items  enable row level security;

drop policy if exists comp_select on public.competitors;
create policy comp_select on public.competitors for select to authenticated
  using (corp.in_depts(array['market_research','competitor_intelligence','marketing','business_intelligence','decision_support']) and corp.has_perm('research.read'));
drop policy if exists comp_insert on public.competitors;
create policy comp_insert on public.competitors for insert to authenticated
  with check (corp.in_depts(array['market_research','competitor_intelligence','marketing']) and corp.has_perm('research.write'));
drop policy if exists comp_update on public.competitors;
create policy comp_update on public.competitors for update to authenticated
  using (corp.in_depts(array['market_research','competitor_intelligence','marketing']) and corp.has_perm('research.write'))
  with check (corp.in_depts(array['market_research','competitor_intelligence','marketing']) and corp.has_perm('research.write'));
drop policy if exists comp_delete on public.competitors;
create policy comp_delete on public.competitors for delete to authenticated
  using (corp.is_owner() or (corp.my_role() = 'department_manager' and corp.in_depts(array['market_research','competitor_intelligence'])));

drop policy if exists rn_select on public.research_notes;
create policy rn_select on public.research_notes for select to authenticated
  using (corp.in_depts(array['market_research','competitor_intelligence','marketing','business_intelligence','decision_support']) and corp.has_perm('research.read'));
drop policy if exists rn_insert on public.research_notes;
create policy rn_insert on public.research_notes for insert to authenticated
  with check (corp.in_depts(array['market_research','competitor_intelligence','marketing','business_intelligence']) and corp.has_perm('research.write'));
drop policy if exists rn_update on public.research_notes;
create policy rn_update on public.research_notes for update to authenticated
  using (corp.in_depts(array['market_research','competitor_intelligence','marketing','business_intelligence']) and corp.has_perm('research.write'))
  with check (corp.in_depts(array['market_research','competitor_intelligence','marketing','business_intelligence']) and corp.has_perm('research.write'));
drop policy if exists rn_delete on public.research_notes;
create policy rn_delete on public.research_notes for delete to authenticated
  using (corp.is_owner() or (corp.my_role() = 'department_manager' and corp.in_depts(array['market_research','competitor_intelligence'])));

drop policy if exists ci_select on public.content_items;
create policy ci_select on public.content_items for select to authenticated
  using (corp.in_depts(array['content_creation','instagram_growth','marketing','meta_ads']) and (corp.has_perm('content.write') or corp.has_perm('instagram.read')));
drop policy if exists ci_insert on public.content_items;
create policy ci_insert on public.content_items for insert to authenticated
  with check (corp.in_depts(array['content_creation','instagram_growth','marketing']) and corp.has_perm('content.write'));
drop policy if exists ci_update on public.content_items;
create policy ci_update on public.content_items for update to authenticated
  using (corp.in_depts(array['content_creation','instagram_growth','marketing']) and corp.has_perm('content.write'))
  with check (corp.in_depts(array['content_creation','instagram_growth','marketing']) and corp.has_perm('content.write'));
drop policy if exists ci_delete on public.content_items;
create policy ci_delete on public.content_items for delete to authenticated
  using (corp.is_owner() or (corp.my_role() = 'department_manager' and corp.in_depts(array['content_creation','marketing'])));

revoke all on public.competitors, public.research_notes, public.content_items from anon;
grant select, insert, update, delete on public.competitors, public.research_notes, public.content_items to authenticated;
