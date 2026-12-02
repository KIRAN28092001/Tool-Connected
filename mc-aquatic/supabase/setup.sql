-- =====================================================================
-- MC Aquatic tool-tracking database: full setup (all 10 migrations + seed)
-- Paste this whole file into the NEW Supabase project's SQL Editor and click Run, once.
-- Generated from supabase/migrations/*.sql and supabase/seed.sql; do not run it on the ToolConnected database.
-- =====================================================================

-- >>> migrations/20261117052432_schema.sql
-- =====================================================================
-- Tool Connected App — core schema
-- =====================================================================
create extension if not exists pgcrypto;

create type public.tool_status as enum (
  'available', 'reserved', 'pending_approval', 'checked_out', 'in_transfer',
  'maintenance', 'damaged', 'missing', 'retired'
);
create type public.tool_condition as enum ('good', 'fair', 'damaged', 'needs_maintenance', 'missing');
create type public.request_status as enum ('pending', 'approved', 'waitlisted', 'rejected', 'cancelled', 'fulfilled', 'expired');
create type public.transfer_status as enum ('pending_acknowledgment', 'completed', 'declined', 'rejected', 'cancelled');
create type public.lead_review_status as enum ('pending', 'approved', 'rejected', 'flagged');
create type public.checkout_status as enum ('active', 'returned', 'transferred');
create type public.return_condition as enum ('good', 'damaged', 'needs_maintenance', 'missing');
create type public.maintenance_status as enum ('open', 'in_progress', 'completed', 'cancelled');
create type public.maintenance_type as enum ('scheduled', 'repair', 'inspection', 'calibration');
create type public.project_status as enum ('planning', 'active', 'on_hold', 'completed');
create type public.member_role as enum ('lead', 'member');

create or replace function public.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  if auth.uid() is not null and to_jsonb(new) ? 'updated_by' then
    new := jsonb_populate_record(new, jsonb_build_object('updated_by', auth.uid()));
  end if;
  return new;
end $$;

create table public.roles (
  id          text primary key check (id in ('admin', 'project_lead', 'labor', 'inventory_manager')),
  name        text not null,
  description text,
  created_at  timestamptz not null default now()
);

insert into public.roles (id, name, description) values
  ('admin', 'Admin', 'Full access to users, projects, inventory, approvals, reports, settings and audit history.'),
  ('project_lead', 'Project Lead', 'Approves requests and transfers for assigned projects; manages project tools.'),
  ('inventory_manager', 'Inventory Manager', 'Manages inventory, labels, check-outs/check-ins and audits.'),
  ('labor', 'Labor / Employee', 'Requests, collects, transfers and returns tools on assigned projects.');

create table public.profiles (
  id             uuid primary key references auth.users (id) on delete cascade,
  email          text not null,
  full_name      text not null default '',
  role           text not null default 'labor' references public.roles (id),
  employee_code  text unique,
  phone          text,
  job_title      text,
  avatar_url     text,
  is_active      boolean not null default true,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  created_by     uuid references auth.users (id) on delete set null,
  updated_by     uuid references auth.users (id) on delete set null
);
create index profiles_role_idx on public.profiles (role);
create trigger profiles_updated_at before update on public.profiles
  for each row execute function public.set_updated_at();

create table public.app_settings (
  key         text primary key,
  value       jsonb not null,
  description text,
  updated_at  timestamptz not null default now(),
  updated_by  uuid references auth.users (id) on delete set null
);
create trigger app_settings_updated_at before update on public.app_settings
  for each row execute function public.set_updated_at();

-- MC Aquatic: organization name changed from the ToolConnected default.
insert into public.app_settings (key, value, description) values
  ('organization_name', '"MC Aquatic"', 'Company name shown on labels and reports'),
  ('reservation_hold_hours', '24', 'Hours an approved tool stays reserved before returning to stock'),
  ('default_loan_days', '7', 'Default number of days between checkout and expected return'),
  ('email_notifications_enabled', 'true', 'Send email for important events (requires the email Edge Function)'),
  ('support_email', '"tool-support@example.com"', 'Shown on the login page for account support'),
  ('label_size', '"2x1"', 'Default barcode label size: 2x1, 3x2 or 4x6 (inches)');

create table public.projects (
  id          uuid primary key default gen_random_uuid(),
  code        text not null unique,
  name        text not null,
  description text,
  location    text,
  status      public.project_status not null default 'active',
  start_date  date,
  end_date    date,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  created_by  uuid references auth.users (id) on delete set null,
  updated_by  uuid references auth.users (id) on delete set null,
  constraint project_dates check (end_date is null or start_date is null or end_date >= start_date)
);
create trigger projects_updated_at before update on public.projects
  for each row execute function public.set_updated_at();

create table public.project_members (
  id          uuid primary key default gen_random_uuid(),
  project_id  uuid not null references public.projects (id) on delete cascade,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  member_role public.member_role not null default 'member',
  created_at  timestamptz not null default now(),
  created_by  uuid references auth.users (id) on delete set null,
  unique (project_id, user_id)
);
create index project_members_user_idx on public.project_members (user_id);

create table public.tool_categories (
  id          uuid primary key default gen_random_uuid(),
  name        text not null unique,
  code        text not null unique check (code ~ '^[A-Z]{2,4}$'),
  description text,
  image_url   text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  created_by  uuid references auth.users (id) on delete set null,
  updated_by  uuid references auth.users (id) on delete set null
);
create trigger tool_categories_updated_at before update on public.tool_categories
  for each row execute function public.set_updated_at();

create table public.parent_tools (
  id                        uuid primary key default gen_random_uuid(),
  parent_code               text not null unique,
  name                      text not null check (length(trim(name)) > 1),
  brand                     text not null check (length(trim(brand)) > 0),
  category_id               uuid not null references public.tool_categories (id),
  model_number              text,
  description               text,
  quantity                  integer not null default 0 check (quantity >= 0),
  purchase_date             date,
  purchase_value            numeric(12, 2) check (purchase_value is null or purchase_value >= 0),
  supplier                  text,
  min_stock_threshold       integer not null default 1 check (min_stock_threshold >= 0),
  maintenance_interval_days integer check (maintenance_interval_days is null or maintenance_interval_days > 0),
  home_project_id           uuid references public.projects (id) on delete set null,
  storage_location          text,
  notes                     text,
  image_url                 text,
  times_requested           integer not null default 0,
  is_archived               boolean not null default false,
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now(),
  created_by                uuid references auth.users (id) on delete set null,
  updated_by                uuid references auth.users (id) on delete set null
);
create index parent_tools_category_idx on public.parent_tools (category_id);
create index parent_tools_home_project_idx on public.parent_tools (home_project_id);
create index parent_tools_search_idx on public.parent_tools using gin (
  to_tsvector('simple', coalesce(name, '') || ' ' || coalesce(brand, '') || ' ' || coalesce(parent_code, '') || ' ' || coalesce(model_number, ''))
);
create trigger parent_tools_updated_at before update on public.parent_tools
  for each row execute function public.set_updated_at();

create table public.tool_units (
  id                      uuid primary key default gen_random_uuid(),
  parent_tool_id          uuid not null references public.parent_tools (id) on delete cascade,
  unit_number             integer not null check (unit_number > 0),
  unit_code               text not null unique,
  serial_number           text,
  status                  public.tool_status not null default 'available',
  condition               public.tool_condition not null default 'good',
  current_holder_id       uuid references public.profiles (id) on delete set null,
  current_project_id      uuid references public.projects (id) on delete set null,
  location                text,
  reserved_for_request_id uuid,
  reserved_until          timestamptz,
  last_maintenance_at     timestamptz,
  next_maintenance_due    date,
  maintenance_notified_at timestamptz,
  notes                   text,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  created_by              uuid references auth.users (id) on delete set null,
  updated_by              uuid references auth.users (id) on delete set null,
  unique (parent_tool_id, unit_number)
);
create index tool_units_parent_idx on public.tool_units (parent_tool_id);
create index tool_units_status_idx on public.tool_units (status);
create index tool_units_holder_idx on public.tool_units (current_holder_id);
create index tool_units_project_idx on public.tool_units (current_project_id);
create unique index tool_units_serial_uidx on public.tool_units (serial_number) where serial_number is not null;
create trigger tool_units_updated_at before update on public.tool_units
  for each row execute function public.set_updated_at();

create table public.tool_images (
  id             uuid primary key default gen_random_uuid(),
  parent_tool_id uuid references public.parent_tools (id) on delete cascade,
  unit_id        uuid references public.tool_units (id) on delete cascade,
  storage_path   text,
  url            text not null,
  caption        text,
  is_primary     boolean not null default false,
  created_at     timestamptz not null default now(),
  created_by     uuid references auth.users (id) on delete set null,
  constraint tool_images_owner check (parent_tool_id is not null or unit_id is not null)
);
create index tool_images_parent_idx on public.tool_images (parent_tool_id);

create table public.barcode_labels (
  id              uuid primary key default gen_random_uuid(),
  parent_tool_id  uuid references public.parent_tools (id) on delete cascade,
  unit_id         uuid references public.tool_units (id) on delete cascade,
  code            text not null unique,
  symbology       text not null default 'CODE128',
  label_type      text not null default 'unit' check (label_type in ('unit', 'parent')),
  print_count     integer not null default 0,
  last_printed_at timestamptz,
  last_printed_by uuid references auth.users (id) on delete set null,
  created_at      timestamptz not null default now(),
  created_by      uuid references auth.users (id) on delete set null
);

create sequence public.request_number_seq start 1001;
create table public.tool_requests (
  id                     uuid primary key default gen_random_uuid(),
  request_number         text not null unique default ('REQ-' || nextval('public.request_number_seq')),
  parent_tool_id         uuid not null references public.parent_tools (id) on delete restrict,
  requester_id           uuid not null references public.profiles (id) on delete cascade,
  project_id             uuid not null references public.projects (id),
  reason                 text not null check (length(trim(reason)) >= 3),
  note                   text,
  expected_return_date   date not null,
  status                 public.request_status not null default 'pending',
  reserved_unit_id       uuid references public.tool_units (id) on delete set null,
  reservation_expires_at timestamptz,
  decided_by             uuid references public.profiles (id) on delete set null,
  decided_at             timestamptz,
  decision_comment       text,
  fulfilled_at           timestamptz,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  created_by             uuid references auth.users (id) on delete set null,
  updated_by             uuid references auth.users (id) on delete set null
);
create index tool_requests_requester_idx on public.tool_requests (requester_id);
create index tool_requests_project_idx on public.tool_requests (project_id, status);
create index tool_requests_parent_idx on public.tool_requests (parent_tool_id, status, created_at);
create trigger tool_requests_updated_at before update on public.tool_requests
  for each row execute function public.set_updated_at();

alter table public.tool_units
  add constraint tool_units_reserved_request_fk
  foreign key (reserved_for_request_id) references public.tool_requests (id) on delete set null;

create table public.request_approvals (
  id          uuid primary key default gen_random_uuid(),
  request_id  uuid not null references public.tool_requests (id) on delete cascade,
  approver_id uuid not null references public.profiles (id),
  decision    text not null check (decision in ('approved', 'rejected')),
  comment     text,
  created_at  timestamptz not null default now()
);
create index request_approvals_request_idx on public.request_approvals (request_id);

create table public.checkouts (
  id                   uuid primary key default gen_random_uuid(),
  unit_id              uuid not null references public.tool_units (id) on delete restrict,
  request_id           uuid references public.tool_requests (id) on delete set null,
  transfer_id          uuid,
  holder_id            uuid not null references public.profiles (id),
  project_id           uuid not null references public.projects (id),
  approved_by          uuid references public.profiles (id) on delete set null,
  processed_by         uuid references public.profiles (id) on delete set null,
  checked_out_at       timestamptz not null default now(),
  expected_return_date date not null,
  returned_at          timestamptz,
  status               public.checkout_status not null default 'active',
  overdue_notified_at  timestamptz,
  notes                text,
  created_at           timestamptz not null default now()
);
create unique index checkouts_one_active_per_unit on public.checkouts (unit_id) where status = 'active';
create index checkouts_holder_idx on public.checkouts (holder_id, status);
create index checkouts_project_idx on public.checkouts (project_id, status);

create sequence public.transfer_number_seq start 501;
create table public.transfers (
  id                    uuid primary key default gen_random_uuid(),
  transfer_number       text not null unique default ('TRF-' || nextval('public.transfer_number_seq')),
  unit_id               uuid not null references public.tool_units (id) on delete restrict,
  from_user_id          uuid not null references public.profiles (id),
  to_user_id            uuid not null references public.profiles (id),
  project_id            uuid not null references public.projects (id),
  reason                text not null check (length(trim(reason)) >= 3),
  condition_at_transfer public.tool_condition not null default 'good',
  notes                 text,
  photo_urls            text[] not null default '{}',
  status                public.transfer_status not null default 'pending_acknowledgment',
  lead_review           public.lead_review_status not null default 'pending',
  reviewed_by           uuid references public.profiles (id) on delete set null,
  reviewed_at           timestamptz,
  review_comment        text,
  from_checkout_id      uuid references public.checkouts (id) on delete set null,
  to_checkout_id        uuid references public.checkouts (id) on delete set null,
  completed_at          timestamptz,
  created_by            uuid references auth.users (id) on delete set null,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  constraint transfer_different_people check (from_user_id <> to_user_id)
);
create index transfers_unit_idx on public.transfers (unit_id, created_at);
create index transfers_from_idx on public.transfers (from_user_id);
create index transfers_to_idx on public.transfers (to_user_id);
create index transfers_project_idx on public.transfers (project_id, status);
create trigger transfers_updated_at before update on public.transfers
  for each row execute function public.set_updated_at();

alter table public.checkouts
  add constraint checkouts_transfer_fk foreign key (transfer_id) references public.transfers (id) on delete set null;

create table public.transfer_acknowledgments (
  id           uuid primary key default gen_random_uuid(),
  transfer_id  uuid not null references public.transfers (id) on delete cascade,
  user_id      uuid not null references public.profiles (id),
  method       text not null check (method in ('scan', 'confirm')),
  scanned_code text,
  accepted     boolean not null,
  comment      text,
  created_at   timestamptz not null default now()
);
create index transfer_ack_transfer_idx on public.transfer_acknowledgments (transfer_id);

create table public.returns (
  id          uuid primary key default gen_random_uuid(),
  unit_id     uuid not null references public.tool_units (id) on delete restrict,
  checkout_id uuid references public.checkouts (id) on delete set null,
  project_id  uuid references public.projects (id) on delete set null,
  returned_by uuid not null references public.profiles (id),
  holder_id   uuid references public.profiles (id),
  condition   public.return_condition not null,
  notes       text,
  photo_urls  text[] not null default '{}',
  created_at  timestamptz not null default now()
);
create index returns_unit_idx on public.returns (unit_id);
create index returns_project_idx on public.returns (project_id);

create table public.maintenance_records (
  id                uuid primary key default gen_random_uuid(),
  unit_id           uuid not null references public.tool_units (id) on delete cascade,
  type              public.maintenance_type not null default 'repair',
  status            public.maintenance_status not null default 'open',
  description       text not null check (length(trim(description)) >= 3),
  resolution        text,
  cost              numeric(12, 2) check (cost is null or cost >= 0),
  vendor            text,
  opened_by         uuid references public.profiles (id) on delete set null,
  completed_by      uuid references public.profiles (id) on delete set null,
  opened_at         timestamptz not null default now(),
  completed_at      timestamptz,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
create index maintenance_unit_idx on public.maintenance_records (unit_id, status);
create trigger maintenance_records_updated_at before update on public.maintenance_records
  for each row execute function public.set_updated_at();

create table public.notifications (
  id           uuid primary key default gen_random_uuid(),
  user_id      uuid not null references public.profiles (id) on delete cascade,
  type         text not null,
  title        text not null,
  body         text,
  link         text,
  entity_type  text,
  entity_id    uuid,
  is_read      boolean not null default false,
  read_at      timestamptz,
  send_email   boolean not null default false,
  email_status text not null default 'skipped' check (email_status in ('pending', 'sent', 'skipped', 'failed')),
  created_at   timestamptz not null default now()
);
create index notifications_user_idx on public.notifications (user_id, is_read, created_at desc);

create table public.audit_logs (
  id          bigint generated always as identity primary key,
  actor_id    uuid references public.profiles (id) on delete set null,
  action      text not null,
  entity_type text not null,
  entity_id   uuid,
  unit_id     uuid references public.tool_units (id) on delete set null,
  project_id  uuid references public.projects (id) on delete set null,
  summary     text,
  details     jsonb not null default '{}'::jsonb,
  created_at  timestamptz not null default now()
);
create index audit_logs_unit_idx on public.audit_logs (unit_id, created_at desc);
create index audit_logs_entity_idx on public.audit_logs (entity_type, entity_id);
create index audit_logs_project_idx on public.audit_logs (project_id, created_at desc);
create index audit_logs_created_idx on public.audit_logs (created_at desc);
create index audit_logs_actor_idx on public.audit_logs (actor_id);

-- >>> migrations/20261117052619_functions_part1_helpers_inventory.sql
create or replace function public.app_role()
returns text language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid() and is_active
$$;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.app_role() = 'admin', false)
$$;

create or replace function public.is_staff()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.app_role() in ('admin', 'inventory_manager'), false)
$$;

create or replace function public.is_project_lead_role()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(public.app_role() = 'project_lead', false)
$$;

create or replace function public.is_project_member(p_project uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.project_members where project_id = p_project and user_id = auth.uid())
$$;

create or replace function public.is_project_lead(p_project uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.project_members pm
    join public.profiles p on p.id = pm.user_id
    where pm.project_id = p_project and pm.user_id = auth.uid()
      and pm.member_role = 'lead' and p.role = 'project_lead' and p.is_active)
$$;

create or replace function public.can_manage_project(p_project uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_staff() or public.is_project_lead(p_project)
$$;

create or replace function public.shares_project_with(p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.project_members a
    join public.project_members b on a.project_id = b.project_id
    where a.user_id = auth.uid() and b.user_id = p_user)
$$;

create or replace function public.setting(p_key text)
returns jsonb language sql stable security definer set search_path = public as $$
  select value from public.app_settings where key = p_key
$$;

create or replace function public.log_audit(
  p_action text, p_entity_type text, p_entity_id uuid,
  p_unit_id uuid default null, p_project_id uuid default null,
  p_summary text default null, p_details jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.audit_logs (actor_id, action, entity_type, entity_id, unit_id, project_id, summary, details)
  values (auth.uid(), p_action, p_entity_type, p_entity_id, p_unit_id, p_project_id, p_summary, coalesce(p_details, '{}'::jsonb));
end $$;

create or replace function public.notify(
  p_user uuid, p_type text, p_title text, p_body text, p_link text,
  p_entity_type text default null, p_entity_id uuid default null, p_email boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_email boolean := p_email and coalesce((public.setting('email_notifications_enabled'))::boolean, true);
begin
  if p_user is null then return; end if;
  insert into public.notifications (user_id, type, title, body, link, entity_type, entity_id, send_email, email_status)
  values (p_user, p_type, p_title, p_body, p_link, p_entity_type, p_entity_id, v_email,
          case when v_email then 'pending' else 'skipped' end);
end $$;

create or replace function public.notify_project_leads(
  p_project uuid, p_type text, p_title text, p_body text, p_link text,
  p_entity_type text, p_entity_id uuid, p_email boolean default true, p_exclude uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in
    select pm.user_id from public.project_members pm
    join public.profiles p on p.id = pm.user_id
    where pm.project_id = p_project and pm.member_role = 'lead' and p.is_active
      and pm.user_id is distinct from p_exclude
  loop
    perform public.notify(r.user_id, p_type, p_title, p_body, p_link, p_entity_type, p_entity_id, p_email);
  end loop;
end $$;

create or replace function public.notify_role(
  p_role text, p_type text, p_title text, p_body text, p_link text,
  p_entity_type text, p_entity_id uuid, p_email boolean default true, p_exclude uuid default null)
returns void language plpgsql security definer set search_path = public as $$
declare r record;
begin
  for r in select id from public.profiles where role = p_role and is_active and id is distinct from p_exclude loop
    perform public.notify(r.id, p_type, p_title, p_body, p_link, p_entity_type, p_entity_id, p_email);
  end loop;
end $$;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_role text := coalesce(new.raw_app_meta_data ->> 'role', 'labor');
begin
  if v_role not in ('admin', 'project_lead', 'labor', 'inventory_manager') then v_role := 'labor'; end if;
  insert into public.profiles (id, email, full_name, role, employee_code, job_title, phone)
  values (
    new.id, new.email,
    coalesce(new.raw_user_meta_data ->> 'full_name', split_part(new.email, '@', 1)),
    v_role,
    nullif(new.raw_app_meta_data ->> 'employee_code', ''),
    nullif(new.raw_user_meta_data ->> 'job_title', ''),
    nullif(new.raw_user_meta_data ->> 'phone', ''))
  on conflict (id) do nothing;
  return new;
end $$;

create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

create or replace function public.guard_profile_update()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return new; end if;
  if not public.is_admin() then
    if new.role is distinct from old.role or new.is_active is distinct from old.is_active
       or new.employee_code is distinct from old.employee_code or new.email is distinct from old.email then
      raise exception 'Only administrators can change role, status, email or employee code';
    end if;
  end if;
  if new.id = auth.uid() and old.role = 'admin' and new.role <> 'admin' then
    raise exception 'You cannot remove your own admin role';
  end if;
  return new;
end $$;
create trigger profiles_guard before update on public.profiles
  for each row execute function public.guard_profile_update();

create or replace function public.audit_row_change()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  v_old jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) else null end;
  v_changes jsonb := '{}'::jsonb;
  k text;
  v_project uuid;
  v_label text;
begin
  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(v_row) loop
      if k not in ('updated_at', 'updated_by') and (v_row -> k) is distinct from (v_old -> k) then
        v_changes := v_changes || jsonb_build_object(k, jsonb_build_object('from', v_old -> k, 'to', v_row -> k));
      end if;
    end loop;
    if v_changes = '{}'::jsonb then return new; end if;
  end if;

  v_project := case
    when tg_table_name = 'projects' then (v_row ->> 'id')::uuid
    when tg_table_name = 'project_members' then (v_row ->> 'project_id')::uuid
    when tg_table_name = 'parent_tools' then (v_row ->> 'home_project_id')::uuid
    else null end;
  v_label := coalesce(v_row ->> 'name', v_row ->> 'full_name', v_row ->> 'key', v_row ->> 'parent_code', tg_table_name);

  insert into public.audit_logs (actor_id, action, entity_type, entity_id, project_id, summary, details)
  values (
    auth.uid(), lower(tg_op), tg_table_name,
    case when tg_table_name = 'app_settings' then null else (v_row ->> 'id')::uuid end,
    v_project,
    initcap(lower(tg_op)) || 'd ' || replace(tg_table_name, '_', ' ') || ': ' || v_label,
    case when tg_op = 'UPDATE' then jsonb_build_object('changes', v_changes) else jsonb_build_object('row', v_row) end);
  return coalesce(new, old);
end $$;

create trigger audit_projects after insert or update or delete on public.projects
  for each row execute function public.audit_row_change();
create trigger audit_project_members after insert or update or delete on public.project_members
  for each row execute function public.audit_row_change();
create trigger audit_parent_tools after insert or update or delete on public.parent_tools
  for each row execute function public.audit_row_change();
create trigger audit_tool_categories after insert or update or delete on public.tool_categories
  for each row execute function public.audit_row_change();
create trigger audit_profiles after update on public.profiles
  for each row execute function public.audit_row_change();
create trigger audit_app_settings after update on public.app_settings
  for each row execute function public.audit_row_change();

create or replace function public.generate_parent_code(p_brand text, p_category uuid)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_brand text := upper(left(regexp_replace(coalesce(p_brand, ''), '[^A-Za-z0-9]', '', 'g') || 'XXX', 3));
  v_cat text;
  v_prefix text;
  v_next int;
begin
  select code into v_cat from public.tool_categories where id = p_category;
  if v_cat is null then raise exception 'Unknown tool category'; end if;
  v_prefix := v_brand || '-' || v_cat || '-';
  perform pg_advisory_xact_lock(hashtext('parent_code:' || v_prefix));
  select coalesce(max((substring(parent_code from length(v_prefix) + 1))::int), 100) + 1 into v_next
  from public.parent_tools
  where parent_code like v_prefix || '%' and substring(parent_code from length(v_prefix) + 1) ~ '^[0-9]+$';
  return v_prefix || v_next::text;
end $$;

create or replace function public.create_tool_units(p_parent uuid, p_count int)
returns int language plpgsql security definer set search_path = public as $$
declare
  v_parent public.parent_tools;
  v_start int;
  i int;
  v_unit_id uuid;
  v_code text;
begin
  if p_count < 1 or p_count > 500 then raise exception 'Unit count must be between 1 and 500'; end if;
  select * into v_parent from public.parent_tools where id = p_parent for update;
  if not found then raise exception 'Tool not found'; end if;
  select coalesce(max(unit_number), 0) into v_start from public.tool_units where parent_tool_id = p_parent;
  for i in 1 .. p_count loop
    v_code := v_parent.parent_code || '-' || lpad((v_start + i)::text, 2, '0');
    insert into public.tool_units (parent_tool_id, unit_number, unit_code, status, condition, current_project_id, location,
                                   next_maintenance_due, created_by)
    values (p_parent, v_start + i, v_code, 'available', 'good', v_parent.home_project_id, v_parent.storage_location,
            case when v_parent.maintenance_interval_days is not null
                 then current_date + v_parent.maintenance_interval_days end, auth.uid())
    returning id into v_unit_id;
    insert into public.barcode_labels (parent_tool_id, unit_id, code, label_type, created_by)
    values (p_parent, v_unit_id, v_code, 'unit', auth.uid());
    perform public.log_audit('unit_created', 'tool_unit', v_unit_id, v_unit_id, v_parent.home_project_id,
      'Unit ' || v_code || ' created', jsonb_build_object('parent_code', v_parent.parent_code));
  end loop;
  update public.parent_tools
     set quantity = (select count(*) from public.tool_units where parent_tool_id = p_parent and status <> 'retired')
   where id = p_parent;
  return p_count;
end $$;

create or replace function public.create_parent_tool(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_id uuid;
  v_code text;
  v_qty int := coalesce((p ->> 'quantity')::int, 0);
  v_category uuid := (p ->> 'category_id')::uuid;
begin
  if not (public.is_staff() or public.is_project_lead_role()) then
    raise exception 'Only Admins, Inventory Managers and Project Leads can add tools';
  end if;
  if coalesce(trim(p ->> 'name'), '') = '' then raise exception 'Tool name is required'; end if;
  if coalesce(trim(p ->> 'brand'), '') = '' then raise exception 'Brand is required'; end if;
  if v_category is null then raise exception 'Category is required'; end if;
  if v_qty < 1 or v_qty > 500 then raise exception 'Quantity must be between 1 and 500'; end if;

  v_code := public.generate_parent_code(p ->> 'brand', v_category);

  insert into public.parent_tools (
    parent_code, name, brand, category_id, model_number, description, purchase_date, purchase_value, supplier,
    min_stock_threshold, maintenance_interval_days, home_project_id, storage_location, notes, image_url,
    created_by, updated_by)
  values (
    v_code, trim(p ->> 'name'), trim(p ->> 'brand'), v_category, nullif(p ->> 'model_number', ''),
    nullif(p ->> 'description', ''), nullif(p ->> 'purchase_date', '')::date, nullif(p ->> 'purchase_value', '')::numeric,
    nullif(p ->> 'supplier', ''), coalesce(nullif(p ->> 'min_stock_threshold', '')::int, 1),
    nullif(p ->> 'maintenance_interval_days', '')::int, nullif(p ->> 'home_project_id', '')::uuid,
    nullif(p ->> 'storage_location', ''), nullif(p ->> 'notes', ''), nullif(p ->> 'image_url', ''),
    auth.uid(), auth.uid())
  returning id into v_id;

  insert into public.barcode_labels (parent_tool_id, code, label_type, created_by)
  values (v_id, v_code, 'parent', auth.uid());

  if nullif(p ->> 'image_url', '') is not null then
    insert into public.tool_images (parent_tool_id, url, storage_path, is_primary, created_by)
    values (v_id, p ->> 'image_url', nullif(p ->> 'image_path', ''), true, auth.uid());
  end if;

  perform public.create_tool_units(v_id, v_qty);
  return jsonb_build_object('id', v_id, 'parent_code', v_code, 'units', v_qty);
end $$;

create or replace function public.add_tool_units(p_parent uuid, p_count int)
returns int language plpgsql security definer set search_path = public as $$
declare v_code text;
begin
  if not (public.is_staff() or public.is_project_lead_role()) then raise exception 'Not authorized'; end if;
  select parent_code into v_code from public.parent_tools where id = p_parent;
  perform public.create_tool_units(p_parent, p_count);
  perform public.log_audit('units_added', 'parent_tool', p_parent, null, null,
    p_count || ' unit(s) added to ' || v_code, jsonb_build_object('count', p_count));
  return p_count;
end $$;

create or replace function public.update_tool_unit(
  p_unit uuid, p_serial text, p_location text, p_notes text, p_condition public.tool_condition default null)
returns void language plpgsql security definer set search_path = public as $$
declare v public.tool_units;
begin
  select * into v from public.tool_units where id = p_unit for update;
  if not found then raise exception 'Unit not found'; end if;
  if not (public.is_staff() or public.is_project_lead_role()) then raise exception 'Not authorized'; end if;
  update public.tool_units
     set serial_number = nullif(trim(p_serial), ''), location = nullif(trim(p_location), ''),
         notes = nullif(trim(p_notes), ''), condition = coalesce(p_condition, condition)
   where id = p_unit;
  perform public.log_audit('unit_updated', 'tool_unit', p_unit, p_unit, v.current_project_id,
    'Unit details updated', jsonb_build_object('serial', p_serial, 'location', p_location, 'condition', p_condition));
end $$;

create or replace function public.offer_unit_to_queue(p_unit uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_unit public.tool_units;
  v_req public.tool_requests;
  v_hours int := coalesce((public.setting('reservation_hold_hours'))::int, 24);
begin
  select * into v_unit from public.tool_units where id = p_unit for update;
  if not found or v_unit.status <> 'available' then return; end if;

  select * into v_req from public.tool_requests
   where parent_tool_id = v_unit.parent_tool_id and status = 'waitlisted'
   order by created_at limit 1 for update skip locked;
  if found then
    update public.tool_units set status = 'reserved', reserved_for_request_id = v_req.id,
           reserved_until = now() + make_interval(hours => v_hours) where id = p_unit;
    update public.tool_requests set status = 'approved', reserved_unit_id = p_unit,
           reservation_expires_at = now() + make_interval(hours => v_hours) where id = v_req.id;
    perform public.notify(v_req.requester_id, 'request_ready', 'Tool ready for collection',
      v_unit.unit_code || ' is reserved for ' || v_req.request_number || '. Scan it to collect.',
      '/requests/' || v_req.id, 'tool_request', v_req.id, true);
    perform public.log_audit('reserved_from_queue', 'tool_unit', p_unit, p_unit, v_req.project_id,
      'Reserved for waitlisted ' || v_req.request_number, jsonb_build_object('request_id', v_req.id));
    return;
  end if;

  select * into v_req from public.tool_requests
   where parent_tool_id = v_unit.parent_tool_id and status = 'pending' and reserved_unit_id is null
   order by created_at limit 1 for update skip locked;
  if found then
    update public.tool_units set status = 'pending_approval', reserved_for_request_id = v_req.id where id = p_unit;
    update public.tool_requests set reserved_unit_id = p_unit where id = v_req.id;
    perform public.log_audit('held_for_request', 'tool_unit', p_unit, p_unit, v_req.project_id,
      'Held for pending ' || v_req.request_number, jsonb_build_object('request_id', v_req.id));
  end if;
end $$;

create or replace function public.release_unit(p_unit uuid, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare v public.tool_units;
begin
  select * into v from public.tool_units where id = p_unit for update;
  if not found then return; end if;
  if v.status in ('reserved', 'pending_approval') then
    update public.tool_units set status = 'available', reserved_for_request_id = null, reserved_until = null where id = p_unit;
    perform public.log_audit('released', 'tool_unit', p_unit, p_unit, v.current_project_id, p_reason, '{}'::jsonb);
    perform public.offer_unit_to_queue(p_unit);
  end if;
end $$;

-- >>> migrations/20261117052723_functions_part2_requests_checkout_returns.sql
create or replace function public.submit_tool_request(
  p_parent_tool uuid, p_project uuid, p_reason text, p_expected_return date,
  p_note text default null, p_unit_code text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_me public.profiles;
  v_parent public.parent_tools;
  v_project public.projects;
  v_unit public.tool_units;
  v_req public.tool_requests;
  v_queue int;
begin
  select * into v_me from public.profiles where id = auth.uid() and is_active;
  if not found then raise exception 'Your account is inactive or missing a profile'; end if;

  if p_unit_code is not null and trim(p_unit_code) <> '' then
    select * into v_unit from public.tool_units where upper(unit_code) = upper(trim(p_unit_code)) for update;
    if not found then raise exception 'No tool unit matches barcode %', p_unit_code; end if;
    if v_unit.status <> 'available' then
      raise exception 'Unit % is not available (status: %)', v_unit.unit_code, replace(v_unit.status::text, '_', ' ');
    end if;
    p_parent_tool := v_unit.parent_tool_id;
  end if;

  select * into v_parent from public.parent_tools where id = p_parent_tool and not is_archived;
  if not found then raise exception 'Tool not found'; end if;

  select * into v_project from public.projects where id = p_project;
  if not found then raise exception 'Project not found'; end if;
  if v_project.status not in ('active', 'planning') then raise exception 'Project % is not active', v_project.name; end if;
  if not (public.is_staff() or public.is_project_member(p_project)) then
    raise exception 'You are not assigned to project %', v_project.name;
  end if;
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Please describe the reason (at least 3 characters)'; end if;
  if p_expected_return is null or p_expected_return < current_date then
    raise exception 'Expected return date must be today or later';
  end if;
  if p_expected_return > current_date + 180 then raise exception 'Expected return date cannot be more than 180 days out'; end if;
  if exists (select 1 from public.tool_requests where requester_id = auth.uid() and parent_tool_id = p_parent_tool
             and status in ('pending', 'approved', 'waitlisted')) then
    raise exception 'You already have an open request for %', v_parent.name;
  end if;

  if v_unit.id is null then
    select * into v_unit from public.tool_units
     where parent_tool_id = p_parent_tool and status = 'available'
     order by unit_number limit 1 for update skip locked;
  end if;

  insert into public.tool_requests (parent_tool_id, requester_id, project_id, reason, note, expected_return_date,
                                    reserved_unit_id, created_by)
  values (p_parent_tool, auth.uid(), p_project, trim(p_reason), nullif(trim(p_note), ''), p_expected_return,
          v_unit.id, auth.uid())
  returning * into v_req;

  if v_unit.id is not null then
    update public.tool_units set status = 'pending_approval', reserved_for_request_id = v_req.id where id = v_unit.id;
    perform public.log_audit('held_for_request', 'tool_unit', v_unit.id, v_unit.id, p_project,
      'Held pending approval of ' || v_req.request_number, jsonb_build_object('request_id', v_req.id));
  end if;

  update public.parent_tools set times_requested = times_requested + 1 where id = p_parent_tool;

  select count(*) into v_queue from public.tool_requests
   where parent_tool_id = p_parent_tool and status in ('pending', 'waitlisted') and reserved_unit_id is null
     and created_at <= v_req.created_at;

  perform public.log_audit('request_submitted', 'tool_request', v_req.id, v_unit.id, p_project,
    v_me.full_name || ' requested ' || v_parent.name || ' (' || v_req.request_number || ')',
    jsonb_build_object('reason', p_reason, 'expected_return_date', p_expected_return, 'queued', v_unit.id is null));

  perform public.notify_project_leads(p_project, 'request_submitted', 'New tool request ' || v_req.request_number,
    v_me.full_name || ' requested ' || v_parent.name || ' for ' || v_project.name || '. Reason: ' || trim(p_reason),
    '/requests/' || v_req.id, 'tool_request', v_req.id, true, auth.uid());

  return jsonb_build_object('id', v_req.id, 'request_number', v_req.request_number,
    'unit_code', v_unit.unit_code, 'queued', v_unit.id is null,
    'queue_position', case when v_unit.id is null then v_queue else null end);
end $$;

create or replace function public.decide_tool_request(p_request uuid, p_approve boolean, p_comment text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_req public.tool_requests;
  v_parent public.parent_tools;
  v_unit public.tool_units;
  v_hours int := coalesce((public.setting('reservation_hold_hours'))::int, 24);
  v_new_status public.request_status;
begin
  select * into v_req from public.tool_requests where id = p_request for update;
  if not found then raise exception 'Request not found'; end if;
  if not (public.is_admin() or public.is_project_lead(v_req.project_id)) then
    raise exception 'Only the project lead or an admin can decide this request';
  end if;
  if v_req.status <> 'pending' then raise exception 'Request is already %', v_req.status; end if;
  if v_req.requester_id = auth.uid() and not public.is_admin() then
    raise exception 'You cannot approve your own request';
  end if;
  if not p_approve and coalesce(trim(p_comment), '') = '' then
    raise exception 'Please add a comment explaining the rejection';
  end if;
  select * into v_parent from public.parent_tools where id = v_req.parent_tool_id;

  insert into public.request_approvals (request_id, approver_id, decision, comment)
  values (p_request, auth.uid(), case when p_approve then 'approved' else 'rejected' end, nullif(trim(p_comment), ''));

  if not p_approve then
    update public.tool_requests set status = 'rejected', decided_by = auth.uid(), decided_at = now(),
           decision_comment = trim(p_comment), reserved_unit_id = null where id = p_request;
    if v_req.reserved_unit_id is not null then
      perform public.release_unit(v_req.reserved_unit_id, 'Released: ' || v_req.request_number || ' rejected');
    end if;
    perform public.notify(v_req.requester_id, 'request_rejected', 'Request ' || v_req.request_number || ' rejected',
      v_parent.name || ': ' || trim(p_comment), '/requests/' || p_request, 'tool_request', p_request, true);
    perform public.log_audit('request_rejected', 'tool_request', p_request, v_req.reserved_unit_id, v_req.project_id,
      v_req.request_number || ' rejected', jsonb_build_object('comment', p_comment));
    return jsonb_build_object('status', 'rejected');
  end if;

  if v_req.reserved_unit_id is not null then
    select * into v_unit from public.tool_units where id = v_req.reserved_unit_id for update;
  end if;
  if v_unit.id is null or v_unit.status not in ('pending_approval', 'available') then
    v_unit := null;
    select * into v_unit from public.tool_units
     where parent_tool_id = v_req.parent_tool_id and status = 'available'
     order by unit_number limit 1 for update skip locked;
  end if;

  if v_unit.id is not null then
    v_new_status := 'approved';
    update public.tool_units set status = 'reserved', reserved_for_request_id = p_request,
           reserved_until = now() + make_interval(hours => v_hours) where id = v_unit.id;
    update public.tool_requests set status = 'approved', reserved_unit_id = v_unit.id, decided_by = auth.uid(),
           decided_at = now(), decision_comment = nullif(trim(p_comment), ''),
           reservation_expires_at = now() + make_interval(hours => v_hours) where id = p_request;
    perform public.notify(v_req.requester_id, 'request_ready', 'Approved — ready for collection',
      v_parent.name || ' (' || v_unit.unit_code || ') is reserved for you for ' || v_hours || ' hours. Scan the barcode to collect.',
      '/requests/' || p_request, 'tool_request', p_request, true);
    perform public.log_audit('request_approved', 'tool_request', p_request, v_unit.id, v_req.project_id,
      v_req.request_number || ' approved; ' || v_unit.unit_code || ' reserved',
      jsonb_build_object('comment', p_comment, 'unit_code', v_unit.unit_code, 'hold_hours', v_hours));
  else
    v_new_status := 'waitlisted';
    update public.tool_requests set status = 'waitlisted', reserved_unit_id = null, decided_by = auth.uid(),
           decided_at = now(), decision_comment = nullif(trim(p_comment), '') where id = p_request;
    perform public.notify(v_req.requester_id, 'request_approved', 'Request ' || v_req.request_number || ' approved',
      v_parent.name || ' is approved. No unit is free yet — you will be notified when one is reserved for you.',
      '/requests/' || p_request, 'tool_request', p_request, true);
    perform public.log_audit('request_approved', 'tool_request', p_request, null, v_req.project_id,
      v_req.request_number || ' approved (waitlisted)', jsonb_build_object('comment', p_comment));
  end if;
  return jsonb_build_object('status', v_new_status, 'unit_code', v_unit.unit_code);
end $$;

create or replace function public.cancel_tool_request(p_request uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_req public.tool_requests;
begin
  select * into v_req from public.tool_requests where id = p_request for update;
  if not found then raise exception 'Request not found'; end if;
  if v_req.requester_id <> auth.uid() and not public.can_manage_project(v_req.project_id) then
    raise exception 'Not authorized to cancel this request';
  end if;
  if v_req.status not in ('pending', 'approved', 'waitlisted') then raise exception 'Request is already %', v_req.status; end if;
  update public.tool_requests set status = 'cancelled', reserved_unit_id = null where id = p_request;
  if v_req.reserved_unit_id is not null then
    perform public.release_unit(v_req.reserved_unit_id, 'Released: ' || v_req.request_number || ' cancelled');
  end if;
  perform public.log_audit('request_cancelled', 'tool_request', p_request, v_req.reserved_unit_id, v_req.project_id,
    v_req.request_number || ' cancelled', '{}'::jsonb);
end $$;

create or replace function public.checkout_scan(p_code text, p_request uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_unit public.tool_units;
  v_req public.tool_requests;
  v_parent public.parent_tools;
  v_checkout uuid;
  v_old uuid;
  v_holder_name text;
  v_staff boolean;
begin
  select * into v_unit from public.tool_units where upper(unit_code) = upper(trim(p_code)) for update;
  if not found then raise exception 'No tool unit matches barcode %', p_code; end if;
  select * into v_parent from public.parent_tools where id = v_unit.parent_tool_id;

  select * into v_req from public.tool_requests
   where reserved_unit_id = v_unit.id and status = 'approved' and (p_request is null or id = p_request)
   for update;

  if v_req.id is not null then
    v_staff := public.can_manage_project(v_req.project_id);
    if v_req.requester_id <> auth.uid() and not v_staff then
      raise exception 'Unit % is reserved for another employee', v_unit.unit_code;
    end if;
  else
    select * into v_req from public.tool_requests
     where parent_tool_id = v_unit.parent_tool_id and status = 'approved'
       and (p_request is null or id = p_request)
       and (requester_id = auth.uid() or (p_request is not null and public.can_manage_project(project_id)))
     order by created_at limit 1 for update;
    if v_req.id is null then
      raise exception 'No approved request found for % (%). Request the tool first.', v_parent.name, v_unit.unit_code;
    end if;
    if v_unit.status <> 'available' then
      raise exception 'Wrong unit scanned. Your request % is reserved on %, and % is %.', v_req.request_number,
        (select unit_code from public.tool_units where id = v_req.reserved_unit_id), v_unit.unit_code,
        replace(v_unit.status::text, '_', ' ');
    end if;
    v_old := v_req.reserved_unit_id;
    update public.tool_requests set reserved_unit_id = v_unit.id where id = v_req.id;
    update public.tool_units set status = 'reserved', reserved_for_request_id = v_req.id where id = v_unit.id;
    if v_old is not null then
      perform public.release_unit(v_old, 'Released: swapped to ' || v_unit.unit_code || ' at collection');
    end if;
  end if;

  if v_req.reservation_expires_at is not null and v_req.reservation_expires_at < now() then
    raise exception 'Reservation for % expired at %. Ask your lead to re-approve.', v_req.request_number,
      to_char(v_req.reservation_expires_at, 'YYYY-MM-DD HH24:MI');
  end if;

  insert into public.checkouts (unit_id, request_id, holder_id, project_id, approved_by, processed_by, expected_return_date)
  values (v_unit.id, v_req.id, v_req.requester_id, v_req.project_id, v_req.decided_by, auth.uid(), v_req.expected_return_date)
  returning id into v_checkout;

  update public.tool_units set status = 'checked_out', current_holder_id = v_req.requester_id,
         current_project_id = v_req.project_id, reserved_for_request_id = null, reserved_until = null
   where id = v_unit.id;
  update public.tool_requests set status = 'fulfilled', fulfilled_at = now() where id = v_req.id;

  select full_name into v_holder_name from public.profiles where id = v_req.requester_id;
  perform public.log_audit('checked_out', 'checkout', v_checkout, v_unit.id, v_req.project_id,
    v_unit.unit_code || ' checked out to ' || v_holder_name,
    jsonb_build_object('request', v_req.request_number, 'expected_return_date', v_req.expected_return_date));
  if v_req.requester_id <> auth.uid() then
    perform public.notify(v_req.requester_id, 'checked_out', 'Tool checked out to you',
      v_unit.unit_code || ' — due back ' || v_req.expected_return_date, '/units/' || v_unit.id, 'tool_unit', v_unit.id, false);
  end if;
  return jsonb_build_object('checkout_id', v_checkout, 'unit_code', v_unit.unit_code, 'tool', v_parent.name,
    'holder', v_holder_name, 'expected_return_date', v_req.expected_return_date);
end $$;

create or replace function public.direct_checkout(
  p_code text, p_holder uuid, p_project uuid, p_expected_return date, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_unit public.tool_units;
  v_holder public.profiles;
  v_checkout uuid;
begin
  if not public.can_manage_project(p_project) then
    raise exception 'Only Inventory Managers, Admins or the project lead can issue tools directly';
  end if;
  select * into v_unit from public.tool_units where upper(unit_code) = upper(trim(p_code)) for update;
  if not found then raise exception 'No tool unit matches barcode %', p_code; end if;
  if v_unit.status <> 'available' then
    raise exception 'Unit % cannot be checked out (status: %)', v_unit.unit_code, replace(v_unit.status::text, '_', ' ');
  end if;
  select * into v_holder from public.profiles where id = p_holder and is_active;
  if not found then raise exception 'Employee not found or inactive'; end if;
  if not exists (select 1 from public.project_members where project_id = p_project and user_id = p_holder)
     and v_holder.role not in ('admin', 'inventory_manager') then
    raise exception '% is not assigned to this project', v_holder.full_name;
  end if;
  if p_expected_return is null or p_expected_return < current_date then raise exception 'Expected return date must be today or later'; end if;

  insert into public.checkouts (unit_id, holder_id, project_id, approved_by, processed_by, expected_return_date, notes)
  values (v_unit.id, p_holder, p_project, auth.uid(), auth.uid(), p_expected_return, nullif(trim(p_note), ''))
  returning id into v_checkout;
  update public.tool_units set status = 'checked_out', current_holder_id = p_holder, current_project_id = p_project
   where id = v_unit.id;
  perform public.log_audit('checked_out', 'checkout', v_checkout, v_unit.id, p_project,
    v_unit.unit_code || ' issued directly to ' || v_holder.full_name,
    jsonb_build_object('expected_return_date', p_expected_return, 'note', p_note, 'direct', true));
  perform public.notify(p_holder, 'checked_out', 'Tool issued to you',
    v_unit.unit_code || ' — due back ' || p_expected_return, '/units/' || v_unit.id, 'tool_unit', v_unit.id, false);
  return jsonb_build_object('checkout_id', v_checkout, 'unit_code', v_unit.unit_code, 'holder', v_holder.full_name);
end $$;

create or replace function public.return_tool(
  p_code text, p_condition public.return_condition, p_notes text default null, p_photos text[] default '{}')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_unit public.tool_units;
  v_co public.checkouts;
  v_return uuid;
  v_status public.tool_status;
  v_cond public.tool_condition;
  v_holder_name text;
begin
  select * into v_unit from public.tool_units where upper(unit_code) = upper(trim(p_code)) for update;
  if not found then raise exception 'No tool unit matches barcode %', p_code; end if;
  if v_unit.status = 'in_transfer' then raise exception 'Unit % has a pending transfer. Cancel or complete it first.', v_unit.unit_code; end if;
  if v_unit.status <> 'checked_out' then
    raise exception 'Unit % is not checked out (status: %)', v_unit.unit_code, replace(v_unit.status::text, '_', ' ');
  end if;
  select * into v_co from public.checkouts where unit_id = v_unit.id and status = 'active' for update;
  if v_unit.current_holder_id <> auth.uid() and not public.can_manage_project(coalesce(v_co.project_id, v_unit.current_project_id)) then
    raise exception 'Only the current holder, the project lead or inventory staff can return this tool';
  end if;
  if p_condition <> 'good' and coalesce(trim(p_notes), '') = '' then
    raise exception 'Please describe the issue when returning a tool that is not in good condition';
  end if;

  v_status := case p_condition when 'good' then 'available' when 'damaged' then 'damaged'
                               when 'needs_maintenance' then 'maintenance' else 'missing' end;
  v_cond := case p_condition when 'good' then 'good' when 'damaged' then 'damaged'
                             when 'needs_maintenance' then 'needs_maintenance' else 'missing' end;

  if v_co.id is not null then
    update public.checkouts set status = 'returned', returned_at = now() where id = v_co.id;
  end if;
  insert into public.returns (unit_id, checkout_id, project_id, returned_by, holder_id, condition, notes, photo_urls)
  values (v_unit.id, v_co.id, coalesce(v_co.project_id, v_unit.current_project_id), auth.uid(),
          v_unit.current_holder_id, p_condition, nullif(trim(p_notes), ''), coalesce(p_photos, '{}'))
  returning id into v_return;

  update public.tool_units set status = v_status, condition = v_cond, current_holder_id = null
   where id = v_unit.id;

  if p_condition = 'needs_maintenance' then
    insert into public.maintenance_records (unit_id, type, description, opened_by)
    values (v_unit.id, 'repair', 'Returned needing maintenance: ' || trim(p_notes), auth.uid());
  end if;

  select full_name into v_holder_name from public.profiles where id = v_unit.current_holder_id;
  perform public.log_audit('returned', 'return', v_return, v_unit.id, coalesce(v_co.project_id, v_unit.current_project_id),
    v_unit.unit_code || ' returned (' || replace(p_condition::text, '_', ' ') || ') by ' || coalesce(v_holder_name, 'holder'),
    jsonb_build_object('condition', p_condition, 'notes', p_notes, 'photos', p_photos));

  if p_condition <> 'good' then
    perform public.notify_project_leads(coalesce(v_co.project_id, v_unit.current_project_id), 'tool_' || p_condition,
      'Tool returned ' || replace(p_condition::text, '_', ' ') || ': ' || v_unit.unit_code,
      coalesce(trim(p_notes), ''), '/units/' || v_unit.id, 'tool_unit', v_unit.id, true);
    perform public.notify_role('inventory_manager', 'tool_' || p_condition,
      'Tool returned ' || replace(p_condition::text, '_', ' ') || ': ' || v_unit.unit_code,
      coalesce(trim(p_notes), ''), '/units/' || v_unit.id, 'tool_unit', v_unit.id, true);
  else
    perform public.offer_unit_to_queue(v_unit.id);
  end if;
  return jsonb_build_object('return_id', v_return, 'unit_code', v_unit.unit_code, 'new_status', v_status);
end $$;

-- >>> migrations/20261117052905_functions_part3_transfers_maintenance_admin.sql
create or replace function public.initiate_transfer(
  p_code text, p_to_user uuid, p_project uuid, p_reason text,
  p_condition public.tool_condition default 'good', p_notes text default null, p_photos text[] default '{}')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_unit public.tool_units;
  v_co public.checkouts;
  v_to public.profiles;
  v_from public.profiles;
  v_t public.transfers;
  v_project uuid;
begin
  select * into v_unit from public.tool_units where upper(unit_code) = upper(trim(p_code)) for update;
  if not found then raise exception 'No tool unit matches barcode %', p_code; end if;
  if v_unit.status <> 'checked_out' then
    raise exception 'Only checked-out tools can be transferred (% is %)', v_unit.unit_code, replace(v_unit.status::text, '_', ' ');
  end if;
  select * into v_co from public.checkouts where unit_id = v_unit.id and status = 'active';
  v_project := coalesce(p_project, v_co.project_id, v_unit.current_project_id);
  if v_unit.current_holder_id <> auth.uid() and not public.can_manage_project(v_project) then
    raise exception 'Only the current holder can transfer this tool';
  end if;
  select * into v_to from public.profiles where id = p_to_user and is_active;
  if not found then raise exception 'Receiving employee not found or inactive'; end if;
  if p_to_user = v_unit.current_holder_id then raise exception 'The receiving employee already holds this tool'; end if;
  if not exists (select 1 from public.project_members where project_id = v_project and user_id = p_to_user)
     and v_to.role not in ('admin', 'inventory_manager') then
    raise exception '% is not assigned to the selected project', v_to.full_name;
  end if;
  if p_reason is null or length(trim(p_reason)) < 3 then raise exception 'Transfer reason is required'; end if;
  select * into v_from from public.profiles where id = v_unit.current_holder_id;

  insert into public.transfers (unit_id, from_user_id, to_user_id, project_id, reason, condition_at_transfer, notes,
                                photo_urls, from_checkout_id, created_by)
  values (v_unit.id, v_unit.current_holder_id, p_to_user, v_project, trim(p_reason), p_condition,
          nullif(trim(p_notes), ''), coalesce(p_photos, '{}'), v_co.id, auth.uid())
  returning * into v_t;
  update public.tool_units set status = 'in_transfer' where id = v_unit.id;

  perform public.log_audit('transfer_initiated', 'transfer', v_t.id, v_unit.id, v_project,
    v_t.transfer_number || ': ' || v_from.full_name || ' → ' || v_to.full_name,
    jsonb_build_object('reason', p_reason, 'condition', p_condition));
  perform public.notify(p_to_user, 'transfer_initiated', 'Incoming tool transfer ' || v_t.transfer_number,
    v_from.full_name || ' is transferring ' || v_unit.unit_code || ' to you. Scan or confirm receipt.',
    '/transfers/' || v_t.id, 'transfer', v_t.id, true);
  perform public.notify_project_leads(v_project, 'transfer_initiated', 'Transfer ' || v_t.transfer_number || ' initiated',
    v_unit.unit_code || ': ' || v_from.full_name || ' → ' || v_to.full_name || '. ' || trim(p_reason),
    '/transfers/' || v_t.id, 'transfer', v_t.id, true, auth.uid());
  perform public.notify_role('inventory_manager', 'transfer_initiated', 'Transfer ' || v_t.transfer_number || ' initiated',
    v_unit.unit_code || ': ' || v_from.full_name || ' → ' || v_to.full_name,
    '/transfers/' || v_t.id, 'transfer', v_t.id, false, auth.uid());
  return jsonb_build_object('id', v_t.id, 'transfer_number', v_t.transfer_number);
end $$;

create or replace function public.acknowledge_transfer(
  p_transfer uuid, p_accept boolean, p_scanned_code text default null, p_comment text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_t public.transfers;
  v_unit public.tool_units;
  v_old public.checkouts;
  v_new uuid;
  v_to text;
begin
  select * into v_t from public.transfers where id = p_transfer for update;
  if not found then raise exception 'Transfer not found'; end if;
  if v_t.to_user_id <> auth.uid() then raise exception 'Only the receiving employee can acknowledge this transfer'; end if;
  if v_t.status <> 'pending_acknowledgment' then raise exception 'Transfer is already %', replace(v_t.status::text, '_', ' '); end if;
  select * into v_unit from public.tool_units where id = v_t.unit_id for update;
  if p_accept and p_scanned_code is not null and trim(p_scanned_code) <> ''
     and upper(trim(p_scanned_code)) <> upper(v_unit.unit_code) then
    raise exception 'Scanned barcode % does not match transfer unit %', p_scanned_code, v_unit.unit_code;
  end if;

  insert into public.transfer_acknowledgments (transfer_id, user_id, method, scanned_code, accepted, comment)
  values (p_transfer, auth.uid(), case when coalesce(trim(p_scanned_code), '') <> '' then 'scan' else 'confirm' end,
          nullif(trim(p_scanned_code), ''), p_accept, nullif(trim(p_comment), ''));
  select full_name into v_to from public.profiles where id = v_t.to_user_id;

  if not p_accept then
    update public.transfers set status = 'declined', review_comment = coalesce(review_comment, nullif(trim(p_comment), ''))
     where id = p_transfer;
    update public.tool_units set status = 'checked_out' where id = v_unit.id;
    perform public.log_audit('transfer_declined', 'transfer', p_transfer, v_unit.id, v_t.project_id,
      v_t.transfer_number || ' declined by ' || v_to, jsonb_build_object('comment', p_comment));
    perform public.notify(v_t.from_user_id, 'transfer_rejected', 'Transfer ' || v_t.transfer_number || ' declined',
      v_to || ' declined ' || v_unit.unit_code || '. ' || coalesce(p_comment, ''), '/transfers/' || p_transfer, 'transfer', p_transfer, true);
    return jsonb_build_object('status', 'declined');
  end if;

  select * into v_old from public.checkouts where unit_id = v_unit.id and status = 'active' for update;
  if v_old.id is not null then
    update public.checkouts set status = 'transferred', returned_at = now() where id = v_old.id;
  end if;
  insert into public.checkouts (unit_id, request_id, transfer_id, holder_id, project_id, approved_by, processed_by,
                                expected_return_date, notes)
  values (v_unit.id, v_old.request_id, p_transfer, v_t.to_user_id, v_t.project_id, v_old.approved_by, auth.uid(),
          coalesce(v_old.expected_return_date, current_date + coalesce((public.setting('default_loan_days'))::int, 7)),
          'Received via ' || v_t.transfer_number)
  returning id into v_new;
  update public.tool_units set status = 'checked_out', current_holder_id = v_t.to_user_id,
         current_project_id = v_t.project_id, condition = v_t.condition_at_transfer where id = v_unit.id;
  update public.transfers set status = 'completed', completed_at = now(), to_checkout_id = v_new where id = p_transfer;

  perform public.log_audit('transfer_completed', 'transfer', p_transfer, v_unit.id, v_t.project_id,
    v_t.transfer_number || ' received by ' || v_to,
    jsonb_build_object('method', case when coalesce(trim(p_scanned_code), '') <> '' then 'scan' else 'confirm' end));
  perform public.notify(v_t.from_user_id, 'transfer_completed', 'Transfer ' || v_t.transfer_number || ' completed',
    v_to || ' received ' || v_unit.unit_code || '.', '/transfers/' || p_transfer, 'transfer', p_transfer, true);
  perform public.notify_project_leads(v_t.project_id, 'transfer_completed', 'Transfer ' || v_t.transfer_number || ' completed',
    v_unit.unit_code || ' is now with ' || v_to || '. Review if needed.', '/transfers/' || p_transfer, 'transfer', p_transfer, true);
  perform public.notify_role('inventory_manager', 'transfer_completed', 'Transfer ' || v_t.transfer_number || ' completed',
    v_unit.unit_code || ' is now with ' || v_to, '/transfers/' || p_transfer, 'transfer', p_transfer, false);
  return jsonb_build_object('status', 'completed', 'unit_code', v_unit.unit_code);
end $$;

create or replace function public.review_transfer(p_transfer uuid, p_decision public.lead_review_status, p_comment text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_t public.transfers;
  v_unit public.tool_units;
  v_cur public.checkouts;
  v_new uuid;
begin
  select * into v_t from public.transfers where id = p_transfer for update;
  if not found then raise exception 'Transfer not found'; end if;
  if not (public.is_admin() or public.is_project_lead(v_t.project_id)
          or (p_decision = 'flagged' and public.is_staff())) then
    raise exception 'Only the project lead or an admin can review this transfer';
  end if;
  if p_decision = 'pending' then raise exception 'Choose approve, reject or flag'; end if;
  if p_decision in ('rejected', 'flagged') and coalesce(trim(p_comment), '') = '' then
    raise exception 'Please add a comment';
  end if;
  if v_t.status in ('declined', 'rejected', 'cancelled') then
    raise exception 'Transfer is already %', v_t.status;
  end if;
  select * into v_unit from public.tool_units where id = v_t.unit_id for update;

  update public.transfers set lead_review = p_decision, reviewed_by = auth.uid(), reviewed_at = now(),
         review_comment = nullif(trim(p_comment), '') where id = p_transfer;

  if p_decision = 'rejected' then
    update public.transfers set status = 'rejected' where id = p_transfer;
    if v_t.status = 'pending_acknowledgment' then
      update public.tool_units set status = 'checked_out' where id = v_unit.id;
    elsif v_t.status = 'completed' and v_unit.current_holder_id = v_t.to_user_id and v_unit.status = 'checked_out' then
      select * into v_cur from public.checkouts where unit_id = v_unit.id and status = 'active' for update;
      update public.checkouts set status = 'transferred', returned_at = now() where id = v_cur.id;
      insert into public.checkouts (unit_id, request_id, transfer_id, holder_id, project_id, approved_by, processed_by,
                                    expected_return_date, notes)
      values (v_unit.id, v_cur.request_id, p_transfer, v_t.from_user_id, v_t.project_id, auth.uid(), auth.uid(),
              v_cur.expected_return_date, 'Custody reverted: ' || v_t.transfer_number || ' rejected')
      returning id into v_new;
      update public.tool_units set current_holder_id = v_t.from_user_id where id = v_unit.id;
    end if;
    perform public.notify(v_t.from_user_id, 'transfer_rejected', 'Transfer ' || v_t.transfer_number || ' rejected',
      trim(p_comment), '/transfers/' || p_transfer, 'transfer', p_transfer, true);
    perform public.notify(v_t.to_user_id, 'transfer_rejected', 'Transfer ' || v_t.transfer_number || ' rejected',
      trim(p_comment), '/transfers/' || p_transfer, 'transfer', p_transfer, true);
  elsif p_decision = 'flagged' then
    perform public.notify_role('admin', 'transfer_flagged', 'Transfer ' || v_t.transfer_number || ' flagged',
      v_unit.unit_code || ': ' || trim(p_comment), '/transfers/' || p_transfer, 'transfer', p_transfer, true, auth.uid());
    perform public.notify_role('inventory_manager', 'transfer_flagged', 'Transfer ' || v_t.transfer_number || ' flagged',
      v_unit.unit_code || ': ' || trim(p_comment), '/transfers/' || p_transfer, 'transfer', p_transfer, true, auth.uid());
  end if;

  perform public.log_audit('transfer_' || p_decision::text, 'transfer', p_transfer, v_unit.id, v_t.project_id,
    v_t.transfer_number || ' ' || p_decision::text || ' by lead', jsonb_build_object('comment', p_comment));
  return jsonb_build_object('lead_review', p_decision);
end $$;

create or replace function public.cancel_transfer(p_transfer uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_t public.transfers;
begin
  select * into v_t from public.transfers where id = p_transfer for update;
  if not found then raise exception 'Transfer not found'; end if;
  if v_t.from_user_id <> auth.uid() and v_t.created_by <> auth.uid() and not public.can_manage_project(v_t.project_id) then
    raise exception 'Not authorized';
  end if;
  if v_t.status <> 'pending_acknowledgment' then raise exception 'Only pending transfers can be cancelled'; end if;
  update public.transfers set status = 'cancelled' where id = p_transfer;
  update public.tool_units set status = 'checked_out' where id = v_t.unit_id and status = 'in_transfer';
  perform public.log_audit('transfer_cancelled', 'transfer', p_transfer, v_t.unit_id, v_t.project_id,
    v_t.transfer_number || ' cancelled', '{}'::jsonb);
  perform public.notify(v_t.to_user_id, 'transfer_rejected', 'Transfer ' || v_t.transfer_number || ' cancelled',
    'The sender cancelled the transfer.', '/transfers/' || p_transfer, 'transfer', p_transfer, false);
end $$;

create or replace function public.open_maintenance(
  p_unit uuid, p_type public.maintenance_type, p_description text, p_vendor text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_unit public.tool_units; v_id uuid;
begin
  if not (public.is_staff() or public.is_project_lead_role()) then raise exception 'Not authorized'; end if;
  select * into v_unit from public.tool_units where id = p_unit for update;
  if not found then raise exception 'Unit not found'; end if;
  if v_unit.status in ('checked_out', 'in_transfer', 'reserved', 'pending_approval') then
    raise exception 'Unit % must be returned/released before maintenance (status: %)', v_unit.unit_code, replace(v_unit.status::text, '_', ' ');
  end if;
  if v_unit.status = 'retired' then raise exception 'Unit is retired'; end if;
  insert into public.maintenance_records (unit_id, type, description, vendor, opened_by)
  values (p_unit, p_type, trim(p_description), nullif(trim(p_vendor), ''), auth.uid()) returning id into v_id;
  update public.tool_units set status = 'maintenance',
         condition = case when condition = 'good' then 'needs_maintenance' else condition end where id = p_unit;
  perform public.log_audit('maintenance_opened', 'maintenance', v_id, p_unit, v_unit.current_project_id,
    initcap(p_type::text) || ' opened for ' || v_unit.unit_code, jsonb_build_object('description', p_description));
  return v_id;
end $$;

create or replace function public.complete_maintenance(
  p_record uuid, p_resolution text, p_cost numeric default null, p_return_to_service boolean default true)
returns void language plpgsql security definer set search_path = public as $$
declare v_m public.maintenance_records; v_unit public.tool_units; v_interval int;
begin
  if not (public.is_staff() or public.is_project_lead_role()) then raise exception 'Not authorized'; end if;
  select * into v_m from public.maintenance_records where id = p_record for update;
  if not found then raise exception 'Maintenance record not found'; end if;
  if v_m.status in ('completed', 'cancelled') then raise exception 'Maintenance record already closed'; end if;
  if coalesce(trim(p_resolution), '') = '' then raise exception 'Resolution notes are required'; end if;
  select * into v_unit from public.tool_units where id = v_m.unit_id for update;
  select pt.maintenance_interval_days into v_interval from public.parent_tools pt where pt.id = v_unit.parent_tool_id;

  update public.maintenance_records set status = 'completed', resolution = trim(p_resolution), cost = p_cost,
         completed_by = auth.uid(), completed_at = now() where id = p_record;
  if p_return_to_service then
    update public.tool_units set status = 'available', condition = 'good', last_maintenance_at = now(),
           maintenance_notified_at = null,
           next_maintenance_due = case when v_interval is not null then current_date + v_interval end
     where id = v_m.unit_id;
  else
    update public.tool_units set status = 'retired' where id = v_m.unit_id;
    update public.parent_tools set quantity = greatest(quantity - 1, 0) where id = v_unit.parent_tool_id;
  end if;
  perform public.log_audit('maintenance_completed', 'maintenance', p_record, v_m.unit_id, v_unit.current_project_id,
    'Maintenance completed on ' || v_unit.unit_code || case when p_return_to_service then ' — back in service' else ' — retired' end,
    jsonb_build_object('resolution', p_resolution, 'cost', p_cost));
  if p_return_to_service then perform public.offer_unit_to_queue(v_m.unit_id); end if;
end $$;

create or replace function public.set_unit_status(p_unit uuid, p_status public.tool_status, p_reason text)
returns void language plpgsql security definer set search_path = public as $$
declare v_unit public.tool_units;
begin
  if not (public.is_staff() or public.is_project_lead_role()) then raise exception 'Not authorized'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'A reason is required'; end if;
  select * into v_unit from public.tool_units where id = p_unit for update;
  if not found then raise exception 'Unit not found'; end if;
  if p_status not in ('available', 'damaged', 'missing', 'retired') then
    raise exception 'Use the request, checkout, transfer or maintenance workflows for status %', p_status;
  end if;
  if v_unit.status in ('checked_out', 'in_transfer', 'reserved', 'pending_approval') and p_status <> 'missing' then
    raise exception 'Unit % is % — return or release it first', v_unit.unit_code, replace(v_unit.status::text, '_', ' ');
  end if;
  if p_status = 'available' and exists (select 1 from public.maintenance_records where unit_id = p_unit and status in ('open', 'in_progress')) then
    raise exception 'Close the open maintenance record before clearing this unit';
  end if;
  if p_status = 'retired' and not public.is_staff() then raise exception 'Only Inventory Managers or Admins can retire units'; end if;

  if v_unit.status in ('checked_out', 'in_transfer') and p_status = 'missing' then
    update public.checkouts set status = 'returned', returned_at = now(), notes = coalesce(notes || ' | ', '') || 'Marked missing'
     where unit_id = p_unit and status = 'active';
    update public.transfers set status = 'cancelled' where unit_id = p_unit and status = 'pending_acknowledgment';
  end if;
  if v_unit.status in ('reserved', 'pending_approval') then
    update public.tool_requests set reserved_unit_id = null,
           status = case when status = 'approved' then 'waitlisted'::public.request_status else status end
     where id = v_unit.reserved_for_request_id;
  end if;

  update public.tool_units set status = p_status,
         condition = case p_status when 'available' then 'good' when 'damaged' then 'damaged' when 'missing' then 'missing' else condition end,
         current_holder_id = case when p_status in ('available', 'retired', 'missing') then null else current_holder_id end,
         reserved_for_request_id = null, reserved_until = null
   where id = p_unit;
  update public.parent_tools
     set quantity = (select count(*) from public.tool_units where parent_tool_id = v_unit.parent_tool_id and status <> 'retired')
   where id = v_unit.parent_tool_id;

  perform public.log_audit('status_changed', 'tool_unit', p_unit, p_unit, v_unit.current_project_id,
    v_unit.unit_code || ': ' || replace(v_unit.status::text, '_', ' ') || ' → ' || replace(p_status::text, '_', ' '),
    jsonb_build_object('from', v_unit.status, 'to', p_status, 'reason', p_reason));
  if p_status in ('missing', 'damaged') then
    perform public.notify_role('inventory_manager', 'tool_' || p_status::text, v_unit.unit_code || ' marked ' || p_status::text,
      trim(p_reason), '/units/' || p_unit, 'tool_unit', p_unit, true, auth.uid());
    if v_unit.current_project_id is not null then
      perform public.notify_project_leads(v_unit.current_project_id, 'tool_' || p_status::text,
        v_unit.unit_code || ' marked ' || p_status::text, trim(p_reason), '/units/' || p_unit, 'tool_unit', p_unit, true, auth.uid());
    end if;
  elsif p_status = 'available' then
    perform public.offer_unit_to_queue(p_unit);
  end if;
end $$;

create or replace function public.record_label_print(p_unit_ids uuid[], p_parent_ids uuid[] default '{}')
returns int language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  if not (public.is_staff() or public.is_project_lead_role()) then raise exception 'Not authorized'; end if;
  update public.barcode_labels set print_count = print_count + 1, last_printed_at = now(), last_printed_by = auth.uid()
   where unit_id = any(coalesce(p_unit_ids, '{}'))
      or (label_type = 'parent' and parent_tool_id = any(coalesce(p_parent_ids, '{}')));
  get diagnostics v_n = row_count;
  perform public.log_audit('labels_printed', 'barcode_label', null, null, null, v_n || ' label(s) printed',
    jsonb_build_object('unit_ids', p_unit_ids, 'parent_ids', p_parent_ids));
  return v_n;
end $$;

create or replace function public.mark_notifications_read(p_ids uuid[] default null)
returns int language plpgsql security definer set search_path = public as $$
declare v_n int;
begin
  update public.notifications set is_read = true, read_at = now()
   where user_id = auth.uid() and not is_read and (p_ids is null or id = any(p_ids));
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.admin_update_user(
  p_user uuid, p_role text, p_active boolean, p_full_name text default null,
  p_employee_code text default null, p_job_title text default null, p_phone text default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only administrators can manage users'; end if;
  if p_user = auth.uid() and (p_role <> 'admin' or not p_active) then
    raise exception 'You cannot demote or deactivate your own account';
  end if;
  update public.profiles set role = p_role, is_active = p_active,
         full_name = coalesce(nullif(trim(p_full_name), ''), full_name),
         employee_code = nullif(trim(p_employee_code), ''),
         job_title = nullif(trim(p_job_title), ''), phone = nullif(trim(p_phone), '')
   where id = p_user;
  if not found then raise exception 'User not found'; end if;
end $$;

create or replace function public.run_housekeeping()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r record;
  v_expired int := 0;
  v_overdue int := 0;
  v_maint int := 0;
begin
  for r in
    select tr.*, tu.unit_code from public.tool_requests tr
    left join public.tool_units tu on tu.id = tr.reserved_unit_id
    where tr.status = 'approved' and tr.reservation_expires_at < now()
    for update of tr skip locked
  loop
    update public.tool_requests set status = 'expired', reserved_unit_id = null where id = r.id;
    if r.reserved_unit_id is not null then
      perform public.release_unit(r.reserved_unit_id, 'Reservation expired for ' || r.request_number);
    end if;
    perform public.notify(r.requester_id, 'reservation_expired', 'Reservation expired: ' || r.request_number,
      coalesce(r.unit_code, 'The tool') || ' was not collected in time and returned to stock.',
      '/requests/' || r.id, 'tool_request', r.id, true);
    perform public.log_audit('reservation_expired', 'tool_request', r.id, r.reserved_unit_id, r.project_id,
      r.request_number || ' reservation expired', '{}'::jsonb);
    v_expired := v_expired + 1;
  end loop;

  for r in
    select c.*, tu.unit_code, p.full_name from public.checkouts c
    join public.tool_units tu on tu.id = c.unit_id
    join public.profiles p on p.id = c.holder_id
    where c.status = 'active' and c.expected_return_date < current_date and c.overdue_notified_at is null
    for update of c skip locked
  loop
    update public.checkouts set overdue_notified_at = now() where id = r.id;
    perform public.notify(r.holder_id, 'tool_overdue', 'Overdue: ' || r.unit_code,
      'This tool was due back on ' || r.expected_return_date || '. Please return or request an extension.',
      '/units/' || r.unit_id, 'tool_unit', r.unit_id, true);
    perform public.notify_project_leads(r.project_id, 'tool_overdue', 'Overdue: ' || r.unit_code,
      r.full_name || ' was due to return it on ' || r.expected_return_date, '/units/' || r.unit_id, 'tool_unit', r.unit_id, true);
    v_overdue := v_overdue + 1;
  end loop;

  for r in
    select tu.* from public.tool_units tu
    where tu.next_maintenance_due <= current_date and tu.maintenance_notified_at is null and tu.status <> 'retired'
    for update skip locked
  loop
    update public.tool_units set maintenance_notified_at = now() where id = r.id;
    perform public.notify_role('inventory_manager', 'maintenance_due', 'Maintenance due: ' || r.unit_code,
      'Scheduled maintenance was due ' || r.next_maintenance_due, '/units/' || r.id, 'tool_unit', r.id, true);
    v_maint := v_maint + 1;
  end loop;

  return jsonb_build_object('expired', v_expired, 'overdue', v_overdue, 'maintenance_due', v_maint);
end $$;

create or replace function public.request_queue_position(p_request uuid)
returns int language sql stable security definer set search_path = public as $$
  select case when r.status in ('pending', 'waitlisted') and r.reserved_unit_id is null then (
    select count(*)::int from public.tool_requests q
     where q.parent_tool_id = r.parent_tool_id and q.status in ('pending', 'waitlisted')
       and q.reserved_unit_id is null and q.created_at <= r.created_at) end
  from public.tool_requests r where r.id = p_request
$$;

create or replace function public.dashboard_stats()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_role text := public.app_role();
  v_projects uuid[];
  v_res jsonb;
begin
  if v_role is null then raise exception 'Not authenticated'; end if;
  if v_role in ('admin', 'inventory_manager') then
    select array_agg(id) into v_projects from public.projects;
  else
    select array_agg(project_id) into v_projects from public.project_members where user_id = auth.uid();
  end if;
  v_projects := coalesce(v_projects, '{}');

  select jsonb_build_object(
    'total_tools', (select count(*) from public.tool_units where status <> 'retired'),
    'available', (select count(*) from public.tool_units where status = 'available'),
    'checked_out', (select count(*) from public.tool_units where status in ('checked_out', 'in_transfer')),
    'reserved', (select count(*) from public.tool_units where status in ('reserved', 'pending_approval')),
    'attention', (select count(*) from public.tool_units where status in ('maintenance', 'damaged', 'missing')),
    'pending_requests', (select count(*) from public.tool_requests where status = 'pending'
                           and (v_role in ('admin', 'inventory_manager') or project_id = any(v_projects) and v_role = 'project_lead'
                                or requester_id = auth.uid())),
    'overdue', (select count(*) from public.checkouts where status = 'active' and expected_return_date < current_date
                  and (v_role in ('admin', 'inventory_manager') or (v_role = 'project_lead' and project_id = any(v_projects))
                       or holder_id = auth.uid())),
    'my_active', (select count(*) from public.checkouts where status = 'active' and holder_id = auth.uid()),
    'pending_transfers', (select count(*) from public.transfers where status = 'pending_acknowledgment'
                            and (v_role in ('admin', 'inventory_manager') or (v_role = 'project_lead' and project_id = any(v_projects))
                                 or to_user_id = auth.uid() or from_user_id = auth.uid())),
    'transfers_to_review', (select count(*) from public.transfers where lead_review = 'pending' and status in ('pending_acknowledgment', 'completed')
                              and (v_role = 'admin' or (v_role = 'project_lead' and project_id = any(v_projects)))),
    'by_project', (select coalesce(jsonb_agg(x order by x ->> 'name'), '[]'::jsonb) from (
        select jsonb_build_object('id', p.id, 'name', p.name, 'code', p.code,
          'checked_out', (select count(*) from public.tool_units u where u.current_project_id = p.id and u.status in ('checked_out', 'in_transfer')),
          'home_tools', (select count(*) from public.tool_units u join public.parent_tools pt on pt.id = u.parent_tool_id
                          where pt.home_project_id = p.id and u.status <> 'retired'),
          'open_requests', (select count(*) from public.tool_requests r where r.project_id = p.id and r.status in ('pending', 'approved', 'waitlisted'))) as x
        from public.projects p where p.id = any(v_projects)) s)
  ) into v_res;
  return v_res;
end $$;

create or replace function public.email_for_employee_code(p_code text)
returns text language sql stable security definer set search_path = public as $$
  select email from public.profiles where upper(employee_code) = upper(trim(p_code)) and is_active
$$;

create or replace function public.tool_custody(p_parent uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_full boolean := public.is_staff() or public.is_project_lead_role();
  v_units jsonb;
  v_queue jsonb;
begin
  if public.app_role() is null then raise exception 'Not authenticated'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', u.id, 'unit_code', u.unit_code, 'unit_number', u.unit_number, 'serial_number', u.serial_number,
      'status', u.status, 'condition', u.condition, 'location', u.location,
      'project_name', pr.name, 'project_id', pr.id,
      'holder_id', case when v_full or u.current_holder_id = auth.uid() or public.shares_project_with(u.current_holder_id)
                        then u.current_holder_id end,
      'holder_name', case when u.current_holder_id is null then null
                          when v_full or u.current_holder_id = auth.uid() or public.shares_project_with(u.current_holder_id)
                          then hp.full_name else 'Another crew member' end,
      'is_mine', u.current_holder_id = auth.uid(),
      'checked_out_at', co.checked_out_at, 'expected_return_date', co.expected_return_date,
      'approved_by', case when v_full then ap.full_name end,
      'reserved_until', u.reserved_until,
      'next_maintenance_due', u.next_maintenance_due
    ) order by u.unit_number), '[]'::jsonb) into v_units
  from public.tool_units u
  left join public.projects pr on pr.id = u.current_project_id
  left join public.profiles hp on hp.id = u.current_holder_id
  left join public.checkouts co on co.unit_id = u.id and co.status = 'active'
  left join public.profiles ap on ap.id = co.approved_by
  where u.parent_tool_id = p_parent;

  select coalesce(jsonb_agg(jsonb_build_object(
      'position', q.pos, 'request_id', case when v_full or q.requester_id = auth.uid() then q.id end,
      'request_number', case when v_full or q.requester_id = auth.uid() then q.request_number end,
      'status', q.status, 'created_at', q.created_at, 'is_mine', q.requester_id = auth.uid(),
      'requester_name', case when v_full or q.requester_id = auth.uid() then q.full_name else 'Queued request' end,
      'project_name', q.project_name) order by q.pos), '[]'::jsonb) into v_queue
  from (
    select r.*, p.full_name, pr.name as project_name, row_number() over (order by r.created_at) as pos
    from public.tool_requests r
    join public.profiles p on p.id = r.requester_id
    join public.projects pr on pr.id = r.project_id
    where r.parent_tool_id = p_parent and r.status in ('pending', 'waitlisted') and r.reserved_unit_id is null
  ) q;

  return jsonb_build_object('units', v_units, 'queue', v_queue, 'full_access', v_full);
end $$;

-- >>> migrations/20261117052942_rls_views.sql
alter table public.roles                    enable row level security;
alter table public.profiles                 enable row level security;
alter table public.app_settings             enable row level security;
alter table public.projects                 enable row level security;
alter table public.project_members          enable row level security;
alter table public.tool_categories          enable row level security;
alter table public.parent_tools             enable row level security;
alter table public.tool_units               enable row level security;
alter table public.tool_images              enable row level security;
alter table public.barcode_labels           enable row level security;
alter table public.tool_requests            enable row level security;
alter table public.request_approvals        enable row level security;
alter table public.checkouts                enable row level security;
alter table public.transfers                enable row level security;
alter table public.transfer_acknowledgments enable row level security;
alter table public.returns                  enable row level security;
alter table public.maintenance_records      enable row level security;
alter table public.notifications            enable row level security;
alter table public.audit_logs               enable row level security;

create policy roles_read on public.roles for select to authenticated using (true);

create policy settings_read on public.app_settings for select to authenticated using (true);
create policy settings_admin_write on public.app_settings for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy settings_public_support on public.app_settings for select to anon
  using (key in ('support_email', 'organization_name'));

create policy profiles_read on public.profiles for select to authenticated using (
  id = auth.uid() or public.is_staff() or public.is_project_lead_role() or public.shares_project_with(id));
create policy profiles_self_update on public.profiles for update to authenticated
  using (id = auth.uid() or public.is_admin()) with check (id = auth.uid() or public.is_admin());

create policy projects_read on public.projects for select to authenticated using (
  public.is_staff() or public.is_project_member(id));
create policy projects_admin_insert on public.projects for insert to authenticated with check (public.is_admin());
create policy projects_update on public.projects for update to authenticated
  using (public.is_admin() or public.is_project_lead(id)) with check (public.is_admin() or public.is_project_lead(id));
create policy projects_admin_delete on public.projects for delete to authenticated using (public.is_admin());

create policy members_read on public.project_members for select to authenticated using (
  public.is_staff() or user_id = auth.uid() or public.is_project_member(project_id));
create policy members_insert on public.project_members for insert to authenticated with check (
  public.is_admin() or (public.is_project_lead(project_id) and member_role = 'member'));
create policy members_update on public.project_members for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy members_delete on public.project_members for delete to authenticated using (
  public.is_admin() or (public.is_project_lead(project_id) and member_role = 'member'));

create policy categories_read on public.tool_categories for select to authenticated using (true);
create policy categories_write on public.tool_categories for all to authenticated
  using (public.is_staff()) with check (public.is_staff());

create policy parent_tools_read on public.parent_tools for select to authenticated using (true);
create policy parent_tools_update on public.parent_tools for update to authenticated
  using (public.is_staff() or public.is_project_lead_role())
  with check (public.is_staff() or public.is_project_lead_role());
create policy parent_tools_delete on public.parent_tools for delete to authenticated using (public.is_admin());

create policy tool_units_read on public.tool_units for select to authenticated using (true);

create policy tool_images_read on public.tool_images for select to authenticated using (true);
create policy tool_images_write on public.tool_images for insert to authenticated
  with check (public.is_staff() or public.is_project_lead_role());
create policy tool_images_update on public.tool_images for update to authenticated
  using (public.is_staff() or public.is_project_lead_role());
create policy tool_images_delete on public.tool_images for delete to authenticated
  using (public.is_staff() or public.is_project_lead_role());

create policy labels_read on public.barcode_labels for select to authenticated using (true);

create policy requests_read on public.tool_requests for select to authenticated using (
  requester_id = auth.uid() or public.is_staff() or public.is_project_lead(project_id));

create policy approvals_read on public.request_approvals for select to authenticated using (
  exists (select 1 from public.tool_requests r where r.id = request_id
          and (r.requester_id = auth.uid() or public.is_staff() or public.is_project_lead(r.project_id))));

create policy checkouts_read on public.checkouts for select to authenticated using (
  holder_id = auth.uid() or public.is_staff() or public.is_project_lead(project_id));

create policy transfers_read on public.transfers for select to authenticated using (
  from_user_id = auth.uid() or to_user_id = auth.uid() or public.is_staff() or public.is_project_lead(project_id));

create policy transfer_ack_read on public.transfer_acknowledgments for select to authenticated using (
  exists (select 1 from public.transfers t where t.id = transfer_id
          and (t.from_user_id = auth.uid() or t.to_user_id = auth.uid() or public.is_staff() or public.is_project_lead(t.project_id))));

create policy returns_read on public.returns for select to authenticated using (
  returned_by = auth.uid() or holder_id = auth.uid() or public.is_staff() or public.is_project_lead(project_id));

create policy maintenance_read on public.maintenance_records for select to authenticated using (
  public.is_staff() or public.is_project_lead_role()
  or exists (select 1 from public.tool_units u where u.id = unit_id and u.current_holder_id = auth.uid()));
create policy maintenance_update on public.maintenance_records for update to authenticated
  using (public.is_staff() or public.is_project_lead_role())
  with check (public.is_staff() or public.is_project_lead_role());

create policy notifications_read on public.notifications for select to authenticated using (user_id = auth.uid());
create policy notifications_update on public.notifications for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy notifications_delete on public.notifications for delete to authenticated using (user_id = auth.uid());

create policy audit_read on public.audit_logs for select to authenticated using (
  public.is_staff()
  or actor_id = auth.uid()
  or (project_id is not null and public.is_project_lead(project_id))
  or (unit_id is not null and exists (select 1 from public.tool_units u where u.id = unit_id and u.current_holder_id = auth.uid())));

revoke execute on function public.log_audit(text, text, uuid, uuid, uuid, text, jsonb) from public, anon, authenticated;
revoke execute on function public.notify(uuid, text, text, text, text, text, uuid, boolean) from public, anon, authenticated;
revoke execute on function public.notify_project_leads(uuid, text, text, text, text, text, uuid, boolean, uuid) from public, anon, authenticated;
revoke execute on function public.notify_role(text, text, text, text, text, text, uuid, boolean, uuid) from public, anon, authenticated;
revoke execute on function public.create_tool_units(uuid, int) from public, anon, authenticated;
revoke execute on function public.generate_parent_code(text, uuid) from public, anon, authenticated;
revoke execute on function public.offer_unit_to_queue(uuid) from public, anon, authenticated;
revoke execute on function public.release_unit(uuid, text) from public, anon, authenticated;
revoke execute on function public.email_for_employee_code(text) from public, anon, authenticated;
revoke execute on function public.handle_new_user() from public, anon, authenticated;
grant execute on function public.email_for_employee_code(text) to service_role;

do $$
declare f text;
begin
  foreach f in array array[
    'create_parent_tool(jsonb)', 'add_tool_units(uuid, int)',
    'update_tool_unit(uuid, text, text, text, public.tool_condition)',
    'submit_tool_request(uuid, uuid, text, date, text, text)', 'decide_tool_request(uuid, boolean, text)',
    'cancel_tool_request(uuid)', 'checkout_scan(text, uuid)', 'direct_checkout(text, uuid, uuid, date, text)',
    'return_tool(text, public.return_condition, text, text[])',
    'initiate_transfer(text, uuid, uuid, text, public.tool_condition, text, text[])',
    'acknowledge_transfer(uuid, boolean, text, text)', 'review_transfer(uuid, public.lead_review_status, text)',
    'cancel_transfer(uuid)', 'open_maintenance(uuid, public.maintenance_type, text, text)',
    'complete_maintenance(uuid, text, numeric, boolean)', 'set_unit_status(uuid, public.tool_status, text)',
    'record_label_print(uuid[], uuid[])', 'mark_notifications_read(uuid[])',
    'admin_update_user(uuid, text, boolean, text, text, text, text)', 'run_housekeeping()',
    'request_queue_position(uuid)', 'dashboard_stats()', 'tool_custody(uuid)']
  loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;

create or replace view public.v_catalog with (security_invoker = true) as
select
  pt.id, pt.parent_code, pt.name, pt.brand, pt.model_number, pt.description, pt.image_url,
  pt.category_id, c.name as category_name, c.code as category_code, c.image_url as category_image_url,
  pt.home_project_id, hp.name as home_project_name, pt.storage_location, pt.min_stock_threshold,
  pt.maintenance_interval_days, pt.purchase_value, pt.purchase_date, pt.supplier, pt.notes,
  pt.times_requested, pt.is_archived, pt.created_at,
  count(u.id) filter (where u.status <> 'retired')::int as total_units,
  count(u.id) filter (where u.status = 'available')::int as available_units,
  count(u.id) filter (where u.status in ('checked_out', 'in_transfer'))::int as checked_out_units,
  count(u.id) filter (where u.status in ('reserved', 'pending_approval'))::int as reserved_units,
  count(u.id) filter (where u.status in ('maintenance', 'damaged', 'missing'))::int as attention_units,
  coalesce(string_agg(u.unit_code || ' ' || coalesce(u.serial_number, ''), ' '), '') as unit_search,
  case
    when count(u.id) filter (where u.status in ('damaged', 'missing')) > 0 then 'attention'
    when count(u.id) filter (where u.condition = 'fair') > 0 then 'fair'
    else 'good' end as overall_condition,
  array_remove(array_agg(distinct cp.name), null) as active_projects
from public.parent_tools pt
join public.tool_categories c on c.id = pt.category_id
left join public.projects hp on hp.id = pt.home_project_id
left join public.tool_units u on u.parent_tool_id = pt.id
left join public.projects cp on cp.id = u.current_project_id and u.status in ('checked_out', 'in_transfer')
group by pt.id, c.id, hp.id;

grant select on public.v_catalog to authenticated;

-- >>> migrations/20261117052956_storage_realtime_cron.sql
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values
  ('tool-images', 'tool-images', true, 5242880, array['image/jpeg', 'image/png', 'image/webp']),
  ('evidence', 'evidence', false, 8388608, array['image/jpeg', 'image/png', 'image/webp', 'image/heic'])
on conflict (id) do nothing;

create policy "tool images readable" on storage.objects for select
  using (bucket_id = 'tool-images');
create policy "tool images upload by staff and leads" on storage.objects for insert to authenticated
  with check (bucket_id = 'tool-images' and (public.is_staff() or public.is_project_lead_role()));
create policy "tool images delete by staff and leads" on storage.objects for delete to authenticated
  using (bucket_id = 'tool-images' and (public.is_staff() or public.is_project_lead_role()));

create policy "evidence upload to own folder" on storage.objects for insert to authenticated
  with check (bucket_id = 'evidence' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "evidence readable by signed-in users" on storage.objects for select to authenticated
  using (bucket_id = 'evidence');

alter publication supabase_realtime add table public.notifications;
alter publication supabase_realtime add table public.tool_requests;
alter publication supabase_realtime add table public.transfers;
alter publication supabase_realtime add table public.tool_units;

do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron') then
    create extension if not exists pg_cron;
    perform cron.schedule('tool-connected-housekeeping', '*/10 * * * *', 'select public.run_housekeeping()');
  else
    raise notice 'pg_cron not available';
  end if;
exception when others then
  raise notice 'Could not schedule pg_cron job: %', sqlerrm;
end $$;

-- >>> migrations/20261117053250_security_hardening.sql
alter function public.set_updated_at() set search_path = public;

-- Trigger functions never need to be called through the API
revoke execute on function public.audit_row_change() from public, anon, authenticated;
revoke execute on function public.guard_profile_update() from public, anon, authenticated;
revoke execute on function public.set_updated_at() from public, anon, authenticated;

-- RLS helper functions: signed-in users only (policies evaluate them as the caller)
do $$
declare f text;
begin
  foreach f in array array['app_role()', 'is_admin()', 'is_staff()', 'is_project_lead_role()',
    'is_project_member(uuid)', 'is_project_lead(uuid)', 'can_manage_project(uuid)',
    'shares_project_with(uuid)', 'setting(text)']
  loop
    execute format('revoke execute on function public.%s from public, anon', f);
    execute format('grant execute on function public.%s to authenticated, service_role', f);
  end loop;
end $$;

-- >>> migrations/20261119184132_invites_pick_tickets.sql
create table public.user_invitations (
  id             uuid primary key default gen_random_uuid(),
  email          text not null check (email = lower(trim(email)) and email like '%@%'),
  full_name      text not null check (length(trim(full_name)) >= 2),
  role           text not null default 'labor' references public.roles (id),
  employee_code  text,
  job_title      text,
  phone          text,
  project_ids    uuid[] not null default '{}',
  status         text not null default 'pending' check (status in ('pending', 'accepted', 'revoked')),
  auth_user_id   uuid references auth.users (id) on delete set null,
  invited_by     uuid references public.profiles (id) on delete set null,
  invited_at     timestamptz not null default now(),
  last_sent_at   timestamptz not null default now(),
  send_count     integer not null default 1,
  accepted_at    timestamptz,
  revoked_at     timestamptz,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create unique index user_invitations_one_pending on public.user_invitations (email) where status = 'pending';
create trigger user_invitations_updated_at before update on public.user_invitations
  for each row execute function public.set_updated_at();

alter table public.user_invitations enable row level security;
create policy invitations_admin_read on public.user_invitations for select to authenticated
  using (public.is_admin() or auth_user_id = auth.uid());

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_inv public.user_invitations;
  v_role text := new.raw_app_meta_data ->> 'role';
  v_active boolean := true;
  p uuid;
begin
  select * into v_inv from public.user_invitations
   where email = lower(new.email) and status = 'pending'
   order by invited_at desc limit 1;

  if v_inv.id is not null then
    v_role := v_inv.role;
    v_active := false;
  elsif v_role is null then
    v_role := 'labor';
    v_active := false;
  end if;
  if v_role not in ('admin', 'project_lead', 'labor', 'inventory_manager') then v_role := 'labor'; end if;

  insert into public.profiles (id, email, full_name, role, employee_code, job_title, phone, is_active, created_by)
  values (
    new.id, lower(new.email),
    coalesce(v_inv.full_name, new.raw_user_meta_data ->> 'full_name', split_part(new.email, '@', 1)),
    v_role,
    coalesce(nullif(v_inv.employee_code, ''), nullif(new.raw_app_meta_data ->> 'employee_code', '')),
    coalesce(nullif(v_inv.job_title, ''), nullif(new.raw_user_meta_data ->> 'job_title', '')),
    coalesce(nullif(v_inv.phone, ''), nullif(new.raw_user_meta_data ->> 'phone', '')),
    v_active, v_inv.invited_by)
  on conflict (id) do nothing;

  if v_inv.id is not null then
    update public.user_invitations set auth_user_id = new.id where id = v_inv.id;
    foreach p in array v_inv.project_ids loop
      insert into public.project_members (project_id, user_id, member_role, created_by)
      values (p, new.id, case when v_role = 'project_lead' then 'lead'::public.member_role else 'member'::public.member_role end, v_inv.invited_by)
      on conflict (project_id, user_id) do nothing;
    end loop;
  end if;
  return new;
end $$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;

create or replace function public.guard_profile_update()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or current_setting('app.bypass_profile_guard', true) = 'on' then return new; end if;
  if not public.is_admin() then
    if new.role is distinct from old.role or new.is_active is distinct from old.is_active
       or new.employee_code is distinct from old.employee_code or new.email is distinct from old.email then
      raise exception 'Only administrators can change role, status, email or employee code';
    end if;
  end if;
  if new.id = auth.uid() and old.role = 'admin' and new.role <> 'admin' then
    raise exception 'You cannot remove your own admin role';
  end if;
  return new;
end $$;
revoke execute on function public.guard_profile_update() from public, anon, authenticated;

create or replace function public.accept_invitation()
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_inv public.user_invitations;
begin
  if auth.uid() is null then raise exception 'Not authenticated'; end if;
  select * into v_inv from public.user_invitations
   where auth_user_id = auth.uid() and status = 'pending' order by invited_at desc limit 1 for update;
  if not found then
    return jsonb_build_object('status', 'none');
  end if;
  update public.user_invitations set status = 'accepted', accepted_at = now() where id = v_inv.id;
  perform set_config('app.bypass_profile_guard', 'on', true);
  update public.profiles set is_active = true where id = auth.uid();
  insert into public.audit_logs (actor_id, action, entity_type, entity_id, summary, details)
  values (auth.uid(), 'invitation_accepted', 'profile', auth.uid(),
          v_inv.full_name || ' accepted the invitation', jsonb_build_object('role', v_inv.role));
  if v_inv.invited_by is not null then
    -- MC Aquatic: app name in this message changed from "Tool Connected".
    perform public.notify(v_inv.invited_by, 'invitation_accepted', v_inv.full_name || ' joined MC Aquatic',
      'Invitation accepted (' || v_inv.email || ').', '/users', 'profile', auth.uid(), false);
  end if;
  return jsonb_build_object('status', 'accepted', 'role', v_inv.role);
end $$;
revoke execute on function public.accept_invitation() from public, anon;
grant execute on function public.accept_invitation() to authenticated;

create sequence public.pick_ticket_number_seq start 2001;
create table public.pick_tickets (
  id              uuid primary key default gen_random_uuid(),
  ticket_number   text not null unique default ('PT-' || nextval('public.pick_ticket_number_seq')),
  request_id      uuid not null references public.tool_requests (id) on delete cascade,
  parent_tool_id  uuid not null references public.parent_tools (id) on delete restrict,
  project_id      uuid not null references public.projects (id),
  requester_id    uuid not null references public.profiles (id),
  unit_id         uuid references public.tool_units (id) on delete set null,
  status          text not null default 'open' check (status in ('open', 'picked', 'completed', 'cancelled')),
  pick_from       text,
  notes           text,
  picked_by       uuid references public.profiles (id) on delete set null,
  picked_at       timestamptz,
  completed_at    timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create unique index pick_tickets_one_active_per_request on public.pick_tickets (request_id) where status in ('open', 'picked');
create index pick_tickets_status_idx on public.pick_tickets (status, created_at);
create index pick_tickets_project_idx on public.pick_tickets (project_id, status);
create trigger pick_tickets_updated_at before update on public.pick_tickets
  for each row execute function public.set_updated_at();

alter table public.pick_tickets enable row level security;
create policy pick_tickets_read on public.pick_tickets for select to authenticated using (
  requester_id = auth.uid() or public.is_staff() or public.is_project_lead(project_id));

alter publication supabase_realtime add table public.pick_tickets;

create or replace function public.open_pick_ticket(p_request uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_req public.tool_requests; v_unit public.tool_units; v_parent public.parent_tools; v_id uuid; v_num text;
begin
  select * into v_req from public.tool_requests where id = p_request;
  if exists (select 1 from public.pick_tickets where request_id = p_request and status in ('open', 'picked')) then
    select id into v_id from public.pick_tickets where request_id = p_request and status in ('open', 'picked');
    return v_id;
  end if;
  select * into v_unit from public.tool_units where id = v_req.reserved_unit_id;
  select * into v_parent from public.parent_tools where id = v_req.parent_tool_id;
  insert into public.pick_tickets (request_id, parent_tool_id, project_id, requester_id, unit_id, pick_from)
  values (p_request, v_req.parent_tool_id, v_req.project_id, v_req.requester_id, v_unit.id,
          coalesce(v_unit.location, v_parent.storage_location))
  returning id, ticket_number into v_id, v_num;
  update public.tool_requests set reservation_expires_at = null where id = p_request;
  update public.tool_units set reserved_until = null where id = v_unit.id;
  perform public.log_audit('pick_ticket_opened', 'pick_ticket', v_id, v_unit.id, v_req.project_id,
    v_num || ' opened for ' || v_req.request_number, jsonb_build_object('request_id', p_request));
  perform public.notify_role('inventory_manager', 'pick_ticket_opened', 'New pick ticket ' || v_num,
    v_parent.name || coalesce(' (' || v_unit.unit_code || ')', '') || ' for ' ||
    (select name from public.projects where id = v_req.project_id) || ' — pick from ' ||
    coalesce(v_unit.location, v_parent.storage_location, 'tool crib'),
    '/pick-tickets', 'pick_ticket', v_id, true);
  return v_id;
end $$;
revoke execute on function public.open_pick_ticket(uuid) from public, anon, authenticated;

create or replace function public.sync_pick_ticket()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if old.status = 'approved' and new.status <> 'approved' then
    update public.pick_tickets
       set status = case when new.status = 'fulfilled' then 'completed' else 'cancelled' end,
           completed_at = case when new.status = 'fulfilled' then now() else completed_at end
     where request_id = new.id and status in ('open', 'picked');
  elsif new.status = 'approved' and new.reserved_unit_id is distinct from old.reserved_unit_id then
    update public.pick_tickets set unit_id = new.reserved_unit_id
     where request_id = new.id and status = 'open';
  end if;
  return new;
end $$;
revoke execute on function public.sync_pick_ticket() from public, anon, authenticated;
create trigger tool_requests_sync_pick after update of status, reserved_unit_id on public.tool_requests
  for each row execute function public.sync_pick_ticket();

create or replace function public.pick_ticket_pick(p_ticket uuid, p_code text, p_notes text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_t public.pick_tickets;
  v_req public.tool_requests;
  v_unit public.tool_units;
  v_old uuid;
  v_hours int := coalesce((public.setting('reservation_hold_hours'))::int, 24);
  v_parent public.parent_tools;
begin
  select * into v_t from public.pick_tickets where id = p_ticket for update;
  if not found then raise exception 'Pick ticket not found'; end if;
  if not (public.is_staff() or public.is_project_lead(v_t.project_id)) then
    raise exception 'Only Inventory Managers, Admins or the project lead can pick tickets';
  end if;
  if v_t.status <> 'open' then raise exception 'Pick ticket % is already %', v_t.ticket_number, v_t.status; end if;
  select * into v_req from public.tool_requests where id = v_t.request_id for update;
  if v_req.status <> 'approved' then raise exception 'Request % is no longer approved', v_req.request_number; end if;

  select * into v_unit from public.tool_units where upper(unit_code) = upper(trim(p_code)) for update;
  if not found then raise exception 'No tool unit matches barcode %', p_code; end if;
  if v_unit.parent_tool_id <> v_t.parent_tool_id then
    raise exception 'Wrong tool: % is not a % unit', v_unit.unit_code, (select name from public.parent_tools where id = v_t.parent_tool_id);
  end if;
  if v_unit.id <> coalesce(v_req.reserved_unit_id, '00000000-0000-0000-0000-000000000000'::uuid) then
    if v_unit.status <> 'available' then
      raise exception 'Unit % is % — scan the reserved unit or another available one', v_unit.unit_code, replace(v_unit.status::text, '_', ' ');
    end if;
    v_old := v_req.reserved_unit_id;
    update public.tool_units set status = 'reserved', reserved_for_request_id = v_req.id where id = v_unit.id;
    update public.tool_requests set reserved_unit_id = v_unit.id where id = v_req.id;
    if v_old is not null then
      perform public.release_unit(v_old, 'Released: ' || v_unit.unit_code || ' picked instead for ' || v_req.request_number);
    end if;
  end if;

  update public.tool_units set reserved_until = now() + make_interval(hours => v_hours) where id = v_unit.id;
  update public.tool_requests set reservation_expires_at = now() + make_interval(hours => v_hours) where id = v_req.id;
  update public.pick_tickets set status = 'picked', unit_id = v_unit.id, picked_by = auth.uid(), picked_at = now(),
         notes = coalesce(nullif(trim(p_notes), ''), notes) where id = p_ticket;

  select * into v_parent from public.parent_tools where id = v_t.parent_tool_id;
  perform public.log_audit('pick_ticket_picked', 'pick_ticket', p_ticket, v_unit.id, v_t.project_id,
    v_t.ticket_number || ': ' || v_unit.unit_code || ' picked and staged', jsonb_build_object('notes', p_notes));
  perform public.notify(v_req.requester_id, 'request_ready', 'Ready for pickup: ' || v_parent.name,
    v_unit.unit_code || ' has been picked (' || v_t.ticket_number || ') and is waiting for you at ' ||
    coalesce(v_unit.location, v_parent.storage_location, 'the tool crib') || '. Scan it within ' || v_hours || ' hours to collect.',
    '/requests/' || v_req.id, 'tool_request', v_req.id, true);
  return jsonb_build_object('ticket_number', v_t.ticket_number, 'unit_code', v_unit.unit_code, 'request_number', v_req.request_number);
end $$;
revoke execute on function public.pick_ticket_pick(uuid, text, text) from public, anon;
grant execute on function public.pick_ticket_pick(uuid, text, text) to authenticated, service_role;

create or replace function public.decide_tool_request(p_request uuid, p_approve boolean, p_comment text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_req public.tool_requests;
  v_parent public.parent_tools;
  v_unit public.tool_units;
  v_new_status public.request_status;
  v_ticket uuid;
begin
  select * into v_req from public.tool_requests where id = p_request for update;
  if not found then raise exception 'Request not found'; end if;
  if not (public.is_admin() or public.is_project_lead(v_req.project_id)) then
    raise exception 'Only the project lead or an admin can decide this request';
  end if;
  if v_req.status <> 'pending' then raise exception 'Request is already %', v_req.status; end if;
  if v_req.requester_id = auth.uid() and not public.is_admin() then
    raise exception 'You cannot approve your own request';
  end if;
  if not p_approve and coalesce(trim(p_comment), '') = '' then
    raise exception 'Please add a comment explaining the rejection';
  end if;
  select * into v_parent from public.parent_tools where id = v_req.parent_tool_id;

  insert into public.request_approvals (request_id, approver_id, decision, comment)
  values (p_request, auth.uid(), case when p_approve then 'approved' else 'rejected' end, nullif(trim(p_comment), ''));

  if not p_approve then
    update public.tool_requests set status = 'rejected', decided_by = auth.uid(), decided_at = now(),
           decision_comment = trim(p_comment), reserved_unit_id = null where id = p_request;
    if v_req.reserved_unit_id is not null then
      perform public.release_unit(v_req.reserved_unit_id, 'Released: ' || v_req.request_number || ' rejected');
    end if;
    perform public.notify(v_req.requester_id, 'request_rejected', 'Request ' || v_req.request_number || ' rejected',
      v_parent.name || ': ' || trim(p_comment), '/requests/' || p_request, 'tool_request', p_request, true);
    perform public.log_audit('request_rejected', 'tool_request', p_request, v_req.reserved_unit_id, v_req.project_id,
      v_req.request_number || ' rejected', jsonb_build_object('comment', p_comment));
    return jsonb_build_object('status', 'rejected');
  end if;

  if v_req.reserved_unit_id is not null then
    select * into v_unit from public.tool_units where id = v_req.reserved_unit_id for update;
  end if;
  if v_unit.id is null or v_unit.status not in ('pending_approval', 'available') then
    v_unit := null;
    select * into v_unit from public.tool_units
     where parent_tool_id = v_req.parent_tool_id and status = 'available'
     order by unit_number limit 1 for update skip locked;
  end if;

  if v_unit.id is not null then
    v_new_status := 'approved';
    update public.tool_units set status = 'reserved', reserved_for_request_id = p_request, reserved_until = null where id = v_unit.id;
    update public.tool_requests set status = 'approved', reserved_unit_id = v_unit.id, decided_by = auth.uid(),
           decided_at = now(), decision_comment = nullif(trim(p_comment), ''), reservation_expires_at = null where id = p_request;
    v_ticket := public.open_pick_ticket(p_request);
    perform public.notify(v_req.requester_id, 'request_approved', 'Request ' || v_req.request_number || ' approved',
      v_parent.name || ' is approved. The warehouse is picking it — you will be notified when it is ready for pickup.',
      '/requests/' || p_request, 'tool_request', p_request, true);
    perform public.log_audit('request_approved', 'tool_request', p_request, v_unit.id, v_req.project_id,
      v_req.request_number || ' approved; ' || v_unit.unit_code || ' reserved for picking',
      jsonb_build_object('comment', p_comment, 'unit_code', v_unit.unit_code));
  else
    v_new_status := 'waitlisted';
    update public.tool_requests set status = 'waitlisted', reserved_unit_id = null, decided_by = auth.uid(),
           decided_at = now(), decision_comment = nullif(trim(p_comment), '') where id = p_request;
    perform public.notify(v_req.requester_id, 'request_approved', 'Request ' || v_req.request_number || ' approved',
      v_parent.name || ' is approved. No unit is free yet — you will be notified when one is picked for you.',
      '/requests/' || p_request, 'tool_request', p_request, true);
    perform public.log_audit('request_approved', 'tool_request', p_request, null, v_req.project_id,
      v_req.request_number || ' approved (waitlisted)', jsonb_build_object('comment', p_comment));
  end if;
  return jsonb_build_object('status', v_new_status, 'unit_code', v_unit.unit_code);
end $$;

create or replace function public.offer_unit_to_queue(p_unit uuid)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_unit public.tool_units;
  v_req public.tool_requests;
begin
  select * into v_unit from public.tool_units where id = p_unit for update;
  if not found or v_unit.status <> 'available' then return; end if;

  select * into v_req from public.tool_requests
   where parent_tool_id = v_unit.parent_tool_id and status = 'waitlisted'
   order by created_at limit 1 for update skip locked;
  if found then
    update public.tool_units set status = 'reserved', reserved_for_request_id = v_req.id, reserved_until = null where id = p_unit;
    update public.tool_requests set status = 'approved', reserved_unit_id = p_unit, reservation_expires_at = null where id = v_req.id;
    perform public.open_pick_ticket(v_req.id);
    perform public.notify(v_req.requester_id, 'request_approved', 'A unit is free for ' || v_req.request_number,
      v_unit.unit_code || ' is reserved for you and queued for picking.', '/requests/' || v_req.id, 'tool_request', v_req.id, false);
    perform public.log_audit('reserved_from_queue', 'tool_unit', p_unit, p_unit, v_req.project_id,
      'Reserved for waitlisted ' || v_req.request_number, jsonb_build_object('request_id', v_req.id));
    return;
  end if;

  select * into v_req from public.tool_requests
   where parent_tool_id = v_unit.parent_tool_id and status = 'pending' and reserved_unit_id is null
   order by created_at limit 1 for update skip locked;
  if found then
    update public.tool_units set status = 'pending_approval', reserved_for_request_id = v_req.id where id = p_unit;
    update public.tool_requests set reserved_unit_id = p_unit where id = v_req.id;
    perform public.log_audit('held_for_request', 'tool_unit', p_unit, p_unit, v_req.project_id,
      'Held for pending ' || v_req.request_number, jsonb_build_object('request_id', v_req.id));
  end if;
end $$;

create or replace function public.checkout_scan(p_code text, p_request uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_unit public.tool_units;
  v_req public.tool_requests;
  v_parent public.parent_tools;
  v_ticket public.pick_tickets;
  v_checkout uuid;
  v_holder_name text;
  v_staff boolean;
begin
  select * into v_unit from public.tool_units where upper(unit_code) = upper(trim(p_code)) for update;
  if not found then raise exception 'No tool unit matches barcode %', p_code; end if;
  select * into v_parent from public.parent_tools where id = v_unit.parent_tool_id;

  select * into v_req from public.tool_requests
   where reserved_unit_id = v_unit.id and status = 'approved' and (p_request is null or id = p_request)
   for update;

  if v_req.id is null then
    select * into v_req from public.tool_requests
     where parent_tool_id = v_unit.parent_tool_id and status = 'approved'
       and (p_request is null or id = p_request)
       and (requester_id = auth.uid() or (p_request is not null and public.can_manage_project(project_id)))
     order by created_at limit 1;
    if v_req.id is null then
      raise exception 'No approved request found for % (%). Request the tool first.', v_parent.name, v_unit.unit_code;
    end if;
    raise exception 'Wrong unit scanned. % is staged for you as %.', v_req.request_number,
      coalesce((select unit_code from public.tool_units where id = v_req.reserved_unit_id), 'another unit');
  end if;

  v_staff := public.can_manage_project(v_req.project_id);
  if v_req.requester_id <> auth.uid() and not v_staff then
    raise exception 'Unit % is reserved for another employee', v_unit.unit_code;
  end if;

  select * into v_ticket from public.pick_tickets where request_id = v_req.id and status in ('open', 'picked') for update;
  if v_ticket.id is not null and v_ticket.status = 'open' then
    if v_staff then
      update public.pick_tickets set status = 'picked', unit_id = v_unit.id, picked_by = auth.uid(), picked_at = now() where id = v_ticket.id;
    else
      raise exception '% is approved but the warehouse has not picked it yet (pick ticket %). You will be notified when it is ready.',
        v_req.request_number, v_ticket.ticket_number;
    end if;
  end if;

  if v_req.reservation_expires_at is not null and v_req.reservation_expires_at < now() then
    raise exception 'Reservation for % expired at %. Ask your lead to re-approve.', v_req.request_number,
      to_char(v_req.reservation_expires_at, 'YYYY-MM-DD HH24:MI');
  end if;

  insert into public.checkouts (unit_id, request_id, holder_id, project_id, approved_by, processed_by, expected_return_date)
  values (v_unit.id, v_req.id, v_req.requester_id, v_req.project_id, v_req.decided_by, auth.uid(), v_req.expected_return_date)
  returning id into v_checkout;

  update public.tool_units set status = 'checked_out', current_holder_id = v_req.requester_id,
         current_project_id = v_req.project_id, reserved_for_request_id = null, reserved_until = null
   where id = v_unit.id;
  update public.tool_requests set status = 'fulfilled', fulfilled_at = now() where id = v_req.id;

  select full_name into v_holder_name from public.profiles where id = v_req.requester_id;
  perform public.log_audit('checked_out', 'checkout', v_checkout, v_unit.id, v_req.project_id,
    v_unit.unit_code || ' checked out to ' || v_holder_name,
    jsonb_build_object('request', v_req.request_number, 'expected_return_date', v_req.expected_return_date));
  if v_req.requester_id <> auth.uid() then
    perform public.notify(v_req.requester_id, 'checked_out', 'Tool checked out to you',
      v_unit.unit_code || ' — due back ' || v_req.expected_return_date, '/units/' || v_unit.id, 'tool_unit', v_unit.id, false);
  end if;
  return jsonb_build_object('checkout_id', v_checkout, 'unit_code', v_unit.unit_code, 'tool', v_parent.name,
    'holder', v_holder_name, 'expected_return_date', v_req.expected_return_date);
end $$;

create or replace function public.open_pick_ticket_count()
returns int language sql stable security definer set search_path = public as $$
  select count(*)::int from public.pick_tickets t
   where t.status = 'open' and (public.is_staff() or public.is_project_lead(t.project_id))
$$;
revoke execute on function public.open_pick_ticket_count() from public, anon;
grant execute on function public.open_pick_ticket_count() to authenticated;

insert into public.pick_tickets (request_id, parent_tool_id, project_id, requester_id, unit_id, status, pick_from, picked_at, created_at)
select r.id, r.parent_tool_id, r.project_id, r.requester_id, r.reserved_unit_id, 'picked',
       coalesce(u.location, pt.storage_location), coalesce(r.decided_at, now()), coalesce(r.decided_at, now())
from public.tool_requests r
join public.parent_tools pt on pt.id = r.parent_tool_id
left join public.tool_units u on u.id = r.reserved_unit_id
where r.status = 'approved'
  and not exists (select 1 from public.pick_tickets t where t.request_id = r.id);

-- >>> migrations/20261122223329_serials_warranty_registration.sql
alter table public.tool_units
  add column if not exists purchase_date date,
  add column if not exists warranty_expires_on date;

alter table public.tool_units
  add constraint tool_units_warranty_after_purchase
  check (warranty_expires_on is null or purchase_date is null or warranty_expires_on >= purchase_date);

update public.tool_units u set purchase_date = pt.purchase_date
  from public.parent_tools pt where pt.id = u.parent_tool_id and u.purchase_date is null;

create or replace function public.apply_unit_details(p_parent uuid, p_units jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  r jsonb;
  v_serial text;
  v_purchase date;
  v_warranty date;
  v_unit public.tool_units;
begin
  if p_units is null or jsonb_typeof(p_units) <> 'array' then return; end if;
  for r in select * from jsonb_array_elements(p_units) loop
    select * into v_unit from public.tool_units
     where parent_tool_id = p_parent and unit_number = (r ->> 'unit_number')::int for update;
    if not found then continue; end if;
    v_serial := nullif(trim(r ->> 'serial_number'), '');
    v_purchase := nullif(r ->> 'purchase_date', '')::date;
    v_warranty := nullif(r ->> 'warranty_expires_on', '')::date;
    if v_warranty is not null and v_purchase is not null and v_warranty < v_purchase then
      raise exception 'Unit %: warranty expiration cannot be before the purchase date', v_unit.unit_code;
    end if;
    if v_serial is not null and exists (select 1 from public.tool_units where serial_number = v_serial and id <> v_unit.id) then
      raise exception 'Serial number % is already recorded on another unit', v_serial;
    end if;
    update public.tool_units
       set serial_number = coalesce(v_serial, serial_number),
           purchase_date = coalesce(v_purchase, purchase_date),
           warranty_expires_on = coalesce(v_warranty, warranty_expires_on)
     where id = v_unit.id;
  end loop;
end $$;
revoke execute on function public.apply_unit_details(uuid, jsonb) from public, anon, authenticated;

create or replace function public.create_parent_tool(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_id uuid;
  v_code text;
  v_qty int := coalesce((p ->> 'quantity')::int, 0);
  v_category uuid := (p ->> 'category_id')::uuid;
begin
  if not (public.is_staff() or public.is_project_lead_role()) then
    raise exception 'Only Admins, Inventory Managers and Project Leads can add tools';
  end if;
  if coalesce(trim(p ->> 'name'), '') = '' then raise exception 'Tool name is required'; end if;
  if coalesce(trim(p ->> 'brand'), '') = '' then raise exception 'Brand is required'; end if;
  if v_category is null then raise exception 'Category is required'; end if;
  if v_qty < 1 or v_qty > 500 then raise exception 'Quantity must be between 1 and 500'; end if;

  v_code := public.generate_parent_code(p ->> 'brand', v_category);

  insert into public.parent_tools (
    parent_code, name, brand, category_id, model_number, description, purchase_date, purchase_value, supplier,
    min_stock_threshold, maintenance_interval_days, home_project_id, storage_location, notes, image_url,
    created_by, updated_by)
  values (
    v_code, trim(p ->> 'name'), trim(p ->> 'brand'), v_category, nullif(p ->> 'model_number', ''),
    nullif(p ->> 'description', ''), nullif(p ->> 'purchase_date', '')::date, nullif(p ->> 'purchase_value', '')::numeric,
    nullif(p ->> 'supplier', ''), coalesce(nullif(p ->> 'min_stock_threshold', '')::int, 1),
    nullif(p ->> 'maintenance_interval_days', '')::int, nullif(p ->> 'home_project_id', '')::uuid,
    nullif(p ->> 'storage_location', ''), nullif(p ->> 'notes', ''), nullif(p ->> 'image_url', ''),
    auth.uid(), auth.uid())
  returning id into v_id;

  insert into public.barcode_labels (parent_tool_id, code, label_type, created_by)
  values (v_id, v_code, 'parent', auth.uid());

  if nullif(p ->> 'image_url', '') is not null then
    insert into public.tool_images (parent_tool_id, url, storage_path, is_primary, created_by)
    values (v_id, p ->> 'image_url', nullif(p ->> 'image_path', ''), true, auth.uid());
  end if;

  perform public.create_tool_units(v_id, v_qty);
  update public.tool_units set purchase_date = nullif(p ->> 'purchase_date', '')::date
   where parent_tool_id = v_id and purchase_date is null;
  perform public.apply_unit_details(v_id, p -> 'units');
  return jsonb_build_object('id', v_id, 'parent_code', v_code, 'units', v_qty);
end $$;

create or replace function public.add_tool_units_detailed(p_parent uuid, p_units jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare
  v_code text;
  v_start int;
  v_count int := coalesce(jsonb_array_length(p_units), 0);
  v_shifted jsonb;
  v_purchase date;
begin
  if not (public.is_staff() or public.is_project_lead_role()) then raise exception 'Not authorized'; end if;
  if v_count < 1 then raise exception 'Add at least one unit'; end if;
  select parent_code, purchase_date into v_code, v_purchase from public.parent_tools where id = p_parent;
  if v_code is null then raise exception 'Tool not found'; end if;
  select coalesce(max(unit_number), 0) into v_start from public.tool_units where parent_tool_id = p_parent;
  perform public.create_tool_units(p_parent, v_count);
  select coalesce(jsonb_agg(e || jsonb_build_object('unit_number', v_start + ord)), '[]'::jsonb) into v_shifted
    from jsonb_array_elements(p_units) with ordinality as t(e, ord);
  perform public.apply_unit_details(p_parent, v_shifted);
  update public.tool_units set purchase_date = coalesce(purchase_date, v_purchase)
   where parent_tool_id = p_parent and unit_number > v_start;
  perform public.log_audit('units_added', 'parent_tool', p_parent, null, null,
    v_count || ' unit(s) added to ' || v_code, jsonb_build_object('count', v_count));
  return v_count;
end $$;
revoke execute on function public.add_tool_units_detailed(uuid, jsonb) from public, anon;
grant execute on function public.add_tool_units_detailed(uuid, jsonb) to authenticated, service_role;

drop function if exists public.update_tool_unit(uuid, text, text, text, public.tool_condition);
create or replace function public.update_tool_unit(
  p_unit uuid, p_serial text, p_location text, p_notes text, p_condition public.tool_condition default null,
  p_purchase_date date default null, p_warranty_expires_on date default null, p_clear_warranty boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare v public.tool_units; v_serial text := nullif(trim(p_serial), '');
begin
  select * into v from public.tool_units where id = p_unit for update;
  if not found then raise exception 'Unit not found'; end if;
  if not (public.is_staff() or public.is_project_lead_role()) then raise exception 'Not authorized'; end if;
  if v_serial is not null and exists (select 1 from public.tool_units where serial_number = v_serial and id <> p_unit) then
    raise exception 'Serial number % is already recorded on another unit', v_serial;
  end if;
  if p_warranty_expires_on is not null and coalesce(p_purchase_date, v.purchase_date) is not null
     and p_warranty_expires_on < coalesce(p_purchase_date, v.purchase_date) then
    raise exception 'Warranty expiration cannot be before the purchase date';
  end if;
  update public.tool_units
     set serial_number = v_serial, location = nullif(trim(p_location), ''),
         notes = nullif(trim(p_notes), ''), condition = coalesce(p_condition, condition),
         purchase_date = coalesce(p_purchase_date, purchase_date),
         warranty_expires_on = case when p_clear_warranty then null else coalesce(p_warranty_expires_on, warranty_expires_on) end
   where id = p_unit;
  perform public.log_audit('unit_updated', 'tool_unit', p_unit, p_unit, v.current_project_id,
    'Unit details updated', jsonb_build_object('serial', v_serial, 'location', p_location, 'condition', p_condition,
      'purchase_date', p_purchase_date, 'warranty_expires_on', p_warranty_expires_on));
end $$;
revoke execute on function public.update_tool_unit(uuid, text, text, text, public.tool_condition, date, date, boolean) from public, anon;
grant execute on function public.update_tool_unit(uuid, text, text, text, public.tool_condition, date, date, boolean) to authenticated, service_role;

create or replace view public.v_catalog with (security_invoker = true) as
select
  pt.id, pt.parent_code, pt.name, pt.brand, pt.model_number, pt.description, pt.image_url,
  pt.category_id, c.name as category_name, c.code as category_code, c.image_url as category_image_url,
  pt.home_project_id, hp.name as home_project_name, pt.storage_location, pt.min_stock_threshold,
  pt.maintenance_interval_days, pt.purchase_value, pt.purchase_date, pt.supplier, pt.notes,
  pt.times_requested, pt.is_archived, pt.created_at,
  count(u.id) filter (where u.status <> 'retired')::int as total_units,
  count(u.id) filter (where u.status = 'available')::int as available_units,
  count(u.id) filter (where u.status in ('checked_out', 'in_transfer'))::int as checked_out_units,
  count(u.id) filter (where u.status in ('reserved', 'pending_approval'))::int as reserved_units,
  count(u.id) filter (where u.status in ('maintenance', 'damaged', 'missing'))::int as attention_units,
  coalesce(string_agg(u.unit_code || ' ' || coalesce(u.serial_number, ''), ' '), '') as unit_search,
  case
    when count(u.id) filter (where u.status in ('damaged', 'missing')) > 0 then 'attention'
    when count(u.id) filter (where u.condition = 'fair') > 0 then 'fair'
    else 'good' end as overall_condition,
  array_remove(array_agg(distinct cp.name), null) as active_projects,
  count(u.id) filter (where u.status <> 'retired' and u.warranty_expires_on >= current_date)::int as warranty_active_units,
  count(u.id) filter (where u.status <> 'retired' and u.warranty_expires_on < current_date)::int as warranty_expired_units,
  count(u.id) filter (where u.status <> 'retired' and u.warranty_expires_on is null)::int as warranty_unknown_units,
  min(u.warranty_expires_on) filter (where u.status <> 'retired' and u.warranty_expires_on >= current_date) as next_warranty_expiry
from public.parent_tools pt
join public.tool_categories c on c.id = pt.category_id
left join public.projects hp on hp.id = pt.home_project_id
left join public.tool_units u on u.parent_tool_id = pt.id
left join public.projects cp on cp.id = u.current_project_id and u.status in ('checked_out', 'in_transfer')
group by pt.id, c.id, hp.id;
grant select on public.v_catalog to authenticated;

alter table public.profiles
  add column if not exists approval_status text not null default 'approved'
    check (approval_status in ('pending_verification', 'pending_approval', 'approved', 'rejected')),
  add column if not exists registration_source text not null default 'admin'
    check (registration_source in ('admin', 'self', 'invite')),
  add column if not exists email_verified_at timestamptz,
  add column if not exists requested_note text,
  add column if not exists approved_by uuid references public.profiles (id) on delete set null,
  add column if not exists approved_at timestamptz,
  add column if not exists rejection_reason text;
create index if not exists profiles_approval_idx on public.profiles (approval_status) where approval_status <> 'approved';

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_inv public.user_invitations;
  v_role text := new.raw_app_meta_data ->> 'role';
  v_active boolean := true;
  v_status text := 'approved';
  v_source text := 'admin';
  p uuid;
begin
  select * into v_inv from public.user_invitations
   where email = lower(new.email) and status = 'pending'
   order by invited_at desc limit 1;

  if v_inv.id is not null then
    v_role := v_inv.role; v_active := false; v_status := 'pending_verification'; v_source := 'invite';
  elsif v_role is null then
    v_role := 'labor'; v_active := false; v_status := 'pending_verification'; v_source := 'self';
  end if;
  if v_role not in ('admin', 'project_lead', 'labor', 'inventory_manager') then v_role := 'labor'; end if;

  insert into public.profiles (id, email, full_name, role, employee_code, job_title, phone, is_active, created_by,
                               approval_status, registration_source, requested_note, email_verified_at)
  values (
    new.id, lower(new.email),
    coalesce(v_inv.full_name, new.raw_user_meta_data ->> 'full_name', split_part(new.email, '@', 1)),
    v_role,
    case when v_source = 'self' then null
         else coalesce(nullif(v_inv.employee_code, ''), nullif(new.raw_app_meta_data ->> 'employee_code', '')) end,
    coalesce(nullif(v_inv.job_title, ''), nullif(new.raw_user_meta_data ->> 'job_title', '')),
    coalesce(nullif(v_inv.phone, ''), nullif(new.raw_user_meta_data ->> 'phone', '')),
    v_active, v_inv.invited_by, v_status, v_source,
    case when v_source = 'self' then left(nullif(trim(coalesce(new.raw_user_meta_data ->> 'note', '')), ''), 500) end,
    case when v_status = 'approved' then new.email_confirmed_at end)
  on conflict (id) do nothing;

  if v_inv.id is not null then
    update public.user_invitations set auth_user_id = new.id where id = v_inv.id;
    foreach p in array v_inv.project_ids loop
      insert into public.project_members (project_id, user_id, member_role, created_by)
      values (p, new.id, case when v_role = 'project_lead' then 'lead'::public.member_role else 'member'::public.member_role end, v_inv.invited_by)
      on conflict (project_id, user_id) do nothing;
    end loop;
  end if;
  return new;
end $$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;

create or replace function public.handle_email_verified()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_p public.profiles;
begin
  if old.email_confirmed_at is null and new.email_confirmed_at is not null then
    select * into v_p from public.profiles where id = new.id;
    if v_p.id is null then return new; end if;
    perform set_config('app.bypass_profile_guard', 'on', true);
    update public.profiles set email_verified_at = new.email_confirmed_at where id = new.id;
    if v_p.approval_status = 'pending_verification' and v_p.registration_source = 'self' then
      update public.profiles set approval_status = 'pending_approval' where id = new.id;
      insert into public.audit_logs (actor_id, action, entity_type, entity_id, summary, details)
      values (new.id, 'registration_verified', 'profile', new.id, v_p.full_name || ' verified their e-mail and is awaiting approval',
              jsonb_build_object('email', v_p.email, 'source', 'self'));
      perform public.notify_role('admin', 'registration_pending', 'Registration awaiting approval',
        v_p.full_name || ' (' || v_p.email || ') verified their e-mail and is waiting for approval.',
        '/users', 'profile', new.id, true);
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.handle_email_verified() from public, anon, authenticated;
drop trigger if exists on_auth_user_email_verified on auth.users;
create trigger on_auth_user_email_verified after update of email_confirmed_at on auth.users
  for each row execute function public.handle_email_verified();

create or replace function public.accept_invitation()
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_inv public.user_invitations; v_p public.profiles;
begin
  if auth.uid() is null then raise exception 'Not authenticated'; end if;
  select * into v_inv from public.user_invitations
   where auth_user_id = auth.uid() and status = 'pending' order by invited_at desc limit 1 for update;
  if not found then
    return jsonb_build_object('status', 'none');
  end if;
  select * into v_p from public.profiles where id = auth.uid();
  update public.user_invitations set status = 'accepted', accepted_at = now() where id = v_inv.id;
  perform set_config('app.bypass_profile_guard', 'on', true);
  update public.profiles set approval_status = 'pending_approval', email_verified_at = coalesce(email_verified_at, now())
   where id = auth.uid() and approval_status <> 'approved';
  insert into public.audit_logs (actor_id, action, entity_type, entity_id, summary, details)
  values (auth.uid(), 'invitation_accepted', 'profile', auth.uid(),
          v_inv.full_name || ' verified the invitation code and is awaiting approval', jsonb_build_object('role', v_inv.role));
  perform public.notify_role('admin', 'registration_pending', 'Invited user awaiting approval',
    v_inv.full_name || ' (' || v_inv.email || ') verified their e-mail code and set a password. Approve to activate.',
    '/users', 'profile', auth.uid(), true);
  return jsonb_build_object('status', 'pending_approval', 'role', v_inv.role);
end $$;
revoke execute on function public.accept_invitation() from public, anon;
grant execute on function public.accept_invitation() to authenticated;

create or replace function public.admin_decide_registration(
  p_user uuid, p_approve boolean, p_role text default null, p_project_ids uuid[] default null,
  p_employee_code text default null, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_p public.profiles; pid uuid;
begin
  if not public.is_admin() then raise exception 'Only administrators can approve registrations'; end if;
  select * into v_p from public.profiles where id = p_user for update;
  if not found then raise exception 'User not found'; end if;
  if v_p.approval_status not in ('pending_approval', 'pending_verification', 'rejected') then
    raise exception '% is already %', v_p.full_name, replace(v_p.approval_status, '_', ' ');
  end if;
  if p_approve and v_p.email_verified_at is null then
    raise exception '% has not verified their e-mail code yet', v_p.full_name;
  end if;

  if not p_approve then
    if coalesce(trim(p_reason), '') = '' then raise exception 'Please give a reason for the rejection'; end if;
    update public.profiles set approval_status = 'rejected', is_active = false, rejection_reason = trim(p_reason),
           approved_by = auth.uid(), approved_at = now() where id = p_user;
    perform public.log_audit('registration_rejected', 'profile', p_user, null, null,
      'Registration of ' || v_p.full_name || ' rejected', jsonb_build_object('reason', p_reason));
    -- MC Aquatic: app name in this message changed from "Tool Connected".
    perform public.notify(p_user, 'registration_rejected', 'Your MC Aquatic registration was not approved',
      trim(p_reason), '/login', 'profile', p_user, true);
    return jsonb_build_object('status', 'rejected');
  end if;

  if p_role is not null and p_role not in ('admin', 'project_lead', 'labor', 'inventory_manager') then
    raise exception 'Invalid role';
  end if;
  if nullif(trim(p_employee_code), '') is not null and exists (
      select 1 from public.profiles where upper(employee_code) = upper(trim(p_employee_code)) and id <> p_user) then
    raise exception 'Employee ID % is already in use', p_employee_code;
  end if;
  update public.profiles
     set approval_status = 'approved', is_active = true, rejection_reason = null,
         role = coalesce(p_role, role),
         employee_code = coalesce(nullif(trim(p_employee_code), ''), employee_code),
         approved_by = auth.uid(), approved_at = now()
   where id = p_user;
  if p_project_ids is not null then
    foreach pid in array p_project_ids loop
      insert into public.project_members (project_id, user_id, member_role, created_by)
      values (pid, p_user, case when coalesce(p_role, v_p.role) = 'project_lead' then 'lead'::public.member_role else 'member'::public.member_role end, auth.uid())
      on conflict (project_id, user_id) do nothing;
    end loop;
  end if;
  perform public.log_audit('registration_approved', 'profile', p_user, null, null,
    v_p.full_name || ' approved as ' || replace(coalesce(p_role, v_p.role), '_', ' '),
    jsonb_build_object('role', coalesce(p_role, v_p.role), 'projects', p_project_ids));
  -- MC Aquatic: app name in this message changed from "Tool Connected".
  perform public.notify(p_user, 'registration_approved', 'Your MC Aquatic account is approved',
    'You can now sign in and request tools.', '/dashboard', 'profile', p_user, true);
  return jsonb_build_object('status', 'approved');
end $$;
revoke execute on function public.admin_decide_registration(uuid, boolean, text, uuid[], text, text) from public, anon;
grant execute on function public.admin_decide_registration(uuid, boolean, text, uuid[], text, text) to authenticated;

update public.profiles set email_verified_at = coalesce(email_verified_at, created_at) where approval_status = 'approved';

-- >>> migrations/20261126031043_import_assign_newtools_projects.sql
create or replace function public.import_tools(p_rows jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb;
  i int := 0;
  v_res jsonb;
  v_out jsonb := '[]'::jsonb;
  v_units int := 0;
begin
  if not (public.is_staff() or public.is_project_lead_role()) then
    raise exception 'Only Admins, Inventory Managers and Project Leads can import tools';
  end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then
    raise exception 'The file has no tool rows';
  end if;
  if jsonb_array_length(p_rows) > 500 then raise exception 'Import at most 500 rows at a time'; end if;

  for r in select * from jsonb_array_elements(p_rows) loop
    i := i + 1;
    begin
      v_res := public.create_parent_tool(r);
    exception when others then
      raise exception 'Row %: %', coalesce((r ->> 'source_row')::int, i), sqlerrm;
    end;
    v_units := v_units + (v_res ->> 'units')::int;
    v_out := v_out || jsonb_build_array(v_res || jsonb_build_object('name', r ->> 'name'));
  end loop;

  perform public.log_audit('tools_imported', 'parent_tool', null, null, null,
    i || ' tool type(s) / ' || v_units || ' unit(s) imported from spreadsheet',
    jsonb_build_object('count', i, 'units', v_units));
  return jsonb_build_object('tools', i, 'units', v_units, 'created', v_out);
end $$;
revoke execute on function public.import_tools(jsonb) from public, anon;
grant execute on function public.import_tools(jsonb) to authenticated, service_role;

create sequence if not exists public.new_tool_request_number_seq start 3001;
create table if not exists public.new_tool_requests (
  id                    uuid primary key default gen_random_uuid(),
  request_number        text not null unique default ('NTR-' || nextval('public.new_tool_request_number_seq')),
  requester_id          uuid not null references public.profiles (id) on delete cascade,
  project_id            uuid not null references public.projects (id) on delete restrict,
  tool_name             text not null check (length(trim(tool_name)) >= 2),
  brand                 text,
  model_number          text,
  category_id           uuid references public.tool_categories (id) on delete set null,
  quantity              integer not null default 1 check (quantity between 1 and 100),
  purpose               text not null check (length(trim(purpose)) >= 3),
  needed_by             date,
  reference_link        text,
  notes                 text,
  status                text not null default 'submitted'
                        check (status in ('submitted', 'approved', 'ordered', 'received', 'rejected', 'cancelled')),
  reviewed_by           uuid references public.profiles (id) on delete set null,
  reviewed_at           timestamptz,
  review_comment        text,
  fulfilled_parent_tool_id uuid references public.parent_tools (id) on delete set null,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now()
);
create index if not exists new_tool_requests_status_idx on public.new_tool_requests (status, created_at);
create index if not exists new_tool_requests_project_idx on public.new_tool_requests (project_id);
create index if not exists new_tool_requests_requester_idx on public.new_tool_requests (requester_id);
drop trigger if exists new_tool_requests_updated_at on public.new_tool_requests;
create trigger new_tool_requests_updated_at before update on public.new_tool_requests
  for each row execute function public.set_updated_at();

alter table public.new_tool_requests enable row level security;
drop policy if exists new_tool_requests_read on public.new_tool_requests;
create policy new_tool_requests_read on public.new_tool_requests for select to authenticated using (
  requester_id = auth.uid() or public.is_staff() or public.is_project_lead(project_id));

create or replace function public.submit_new_tool_request(
  p_project uuid, p_tool_name text, p_purpose text, p_brand text default null, p_model text default null,
  p_category uuid default null, p_quantity int default 1, p_needed_by date default null,
  p_link text default null, p_notes text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_me public.profiles; v_project public.projects; v_r public.new_tool_requests;
begin
  select * into v_me from public.profiles where id = auth.uid() and is_active;
  if not found then raise exception 'Your account is inactive or missing a profile'; end if;
  select * into v_project from public.projects where id = p_project;
  if not found then raise exception 'Project not found'; end if;
  if v_project.status not in ('active', 'planning') then raise exception 'Project % is not active', v_project.name; end if;
  if not (public.is_staff() or public.is_project_member(p_project)) then
    raise exception 'You are not assigned to project %', v_project.name;
  end if;
  if coalesce(length(trim(p_tool_name)), 0) < 2 then raise exception 'Describe the tool name'; end if;
  if coalesce(length(trim(p_purpose)), 0) < 3 then raise exception 'Describe what the tool is for'; end if;
  if p_quantity is null or p_quantity < 1 or p_quantity > 100 then raise exception 'Quantity must be 1–100'; end if;
  if p_needed_by is not null and p_needed_by < current_date then raise exception 'Needed-by date cannot be in the past'; end if;

  insert into public.new_tool_requests (requester_id, project_id, tool_name, brand, model_number, category_id, quantity,
                                        purpose, needed_by, reference_link, notes)
  values (auth.uid(), p_project, trim(p_tool_name), nullif(trim(p_brand), ''), nullif(trim(p_model), ''), p_category,
          p_quantity, trim(p_purpose), p_needed_by, nullif(trim(p_link), ''), nullif(trim(p_notes), ''))
  returning * into v_r;

  perform public.log_audit('new_tool_requested', 'new_tool_request', v_r.id, null, p_project,
    v_me.full_name || ' requested a new tool: ' || v_r.tool_name || ' (' || v_r.request_number || ')',
    jsonb_build_object('model', p_model, 'quantity', p_quantity, 'purpose', p_purpose));
  perform public.notify_project_leads(p_project, 'new_tool_requested', 'New tool requested: ' || v_r.tool_name,
    v_me.full_name || ' needs ' || p_quantity || '× ' || v_r.tool_name || coalesce(' (' || nullif(trim(p_model), '') || ')', '') ||
    ' for ' || v_project.name || '. Purpose: ' || trim(p_purpose), '/requests?tab=new', 'new_tool_request', v_r.id, true, auth.uid());
  perform public.notify_role('inventory_manager', 'new_tool_requested', 'New tool requested: ' || v_r.tool_name,
    v_r.request_number || ' — ' || v_project.name || '. Purpose: ' || trim(p_purpose), '/requests?tab=new', 'new_tool_request', v_r.id, true, auth.uid());
  return jsonb_build_object('id', v_r.id, 'request_number', v_r.request_number);
end $$;
revoke execute on function public.submit_new_tool_request(uuid, text, text, text, text, uuid, int, date, text, text) from public, anon;
grant execute on function public.submit_new_tool_request(uuid, text, text, text, text, uuid, int, date, text, text) to authenticated;

create or replace function public.update_new_tool_request(
  p_request uuid, p_status text, p_comment text default null, p_parent_tool uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_r public.new_tool_requests; v_tool text;
begin
  select * into v_r from public.new_tool_requests where id = p_request for update;
  if not found then raise exception 'Request not found'; end if;
  if p_status = 'cancelled' then
    if v_r.requester_id <> auth.uid() and not public.can_manage_project(v_r.project_id) then raise exception 'Not authorized'; end if;
    if v_r.status not in ('submitted', 'approved') then raise exception 'Only open requests can be cancelled'; end if;
  else
    if not (public.is_staff() or public.is_project_lead(v_r.project_id)) then
      raise exception 'Only the project lead, Inventory Managers or Admins can update this request';
    end if;
    if p_status not in ('approved', 'ordered', 'received', 'rejected') then raise exception 'Invalid status'; end if;
    if v_r.status in ('received', 'rejected', 'cancelled') then raise exception 'Request is already %', v_r.status; end if;
    if p_status = 'rejected' and coalesce(trim(p_comment), '') = '' then raise exception 'Please give a reason for the rejection'; end if;
  end if;

  update public.new_tool_requests
     set status = p_status, reviewed_by = auth.uid(), reviewed_at = now(),
         review_comment = coalesce(nullif(trim(p_comment), ''), review_comment),
         fulfilled_parent_tool_id = coalesce(p_parent_tool, fulfilled_parent_tool_id)
   where id = p_request;
  select name into v_tool from public.parent_tools where id = p_parent_tool;

  perform public.log_audit('new_tool_request_' || p_status, 'new_tool_request', p_request, null, v_r.project_id,
    v_r.request_number || ' (' || v_r.tool_name || ') marked ' || p_status, jsonb_build_object('comment', p_comment, 'tool', v_tool));
  if v_r.requester_id <> auth.uid() then
    perform public.notify(v_r.requester_id, 'new_tool_request_' || p_status,
      'Your new tool request ' || v_r.request_number || ' is ' || p_status,
      v_r.tool_name || case p_status
        when 'approved' then ' was approved and will be purchased.'
        when 'ordered' then ' has been ordered.'
        when 'received' then ' has arrived' || coalesce(' as ' || v_tool, '') || '. You can now request it from the catalog.'
        when 'rejected' then ': ' || coalesce(trim(p_comment), '')
        else '.' end || coalesce(case when p_status <> 'rejected' and nullif(trim(p_comment), '') is not null then ' Note: ' || trim(p_comment) end, ''),
      case when p_parent_tool is not null then '/catalog/' || p_parent_tool else '/requests?tab=new' end,
      'new_tool_request', p_request, p_status in ('approved', 'received', 'rejected'));
  end if;
  return jsonb_build_object('status', p_status);
end $$;
revoke execute on function public.update_new_tool_request(uuid, text, text, uuid) from public, anon;
grant execute on function public.update_new_tool_request(uuid, text, text, uuid) to authenticated;

create or replace function public.project_outstanding_tools(p_project uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v jsonb;
begin
  if not (public.is_staff() or public.is_project_lead(p_project) or public.is_project_member(p_project)) then
    raise exception 'Not authorized';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
      'checkout_id', c.id, 'holder_id', c.holder_id, 'holder_name', p.full_name, 'holder_phone', p.phone,
      'holder_email', p.email, 'unit_id', u.id, 'unit_code', u.unit_code, 'tool', pt.name, 'brand', pt.brand,
      'checked_out_at', c.checked_out_at, 'expected_return_date', c.expected_return_date,
      'overdue', c.expected_return_date < current_date, 'in_transfer', u.status = 'in_transfer')
      order by p.full_name, u.unit_code), '[]'::jsonb) into v
  from public.checkouts c
  join public.tool_units u on u.id = c.unit_id
  join public.parent_tools pt on pt.id = u.parent_tool_id
  join public.profiles p on p.id = c.holder_id
  where c.project_id = p_project and c.status = 'active';
  return v;
end $$;
revoke execute on function public.project_outstanding_tools(uuid) from public, anon;
grant execute on function public.project_outstanding_tools(uuid) to authenticated;

create or replace function public.complete_project(p_project uuid, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_p public.projects;
  r record;
  v_cancelled int := 0;
  v_tools int := 0;
  v_units int := 0;
  v_out jsonb;
begin
  if not (public.is_admin() or public.is_project_lead(p_project)) then
    raise exception 'Only an Admin or the project lead can complete a project';
  end if;
  select * into v_p from public.projects where id = p_project for update;
  if not found then raise exception 'Project not found'; end if;
  if v_p.status = 'completed' then raise exception '% is already completed', v_p.name; end if;

  update public.projects
     set status = 'completed',
         end_date = case when start_date is not null and start_date > least(coalesce(end_date, current_date), current_date)
                         then start_date else least(coalesce(end_date, current_date), current_date) end
   where id = p_project;

  for r in select id, reserved_unit_id, request_number, requester_id from public.tool_requests
            where project_id = p_project and status in ('pending', 'approved', 'waitlisted') for update loop
    update public.tool_requests set status = 'cancelled', reserved_unit_id = null,
           decision_comment = coalesce(decision_comment, 'Project completed') where id = r.id;
    if r.reserved_unit_id is not null then
      perform public.release_unit(r.reserved_unit_id, 'Released: ' || r.request_number || ' cancelled (project completed)');
    end if;
    perform public.notify(r.requester_id, 'request_cancelled', 'Request ' || r.request_number || ' cancelled',
      v_p.name || ' was marked complete, so open requests were closed.', '/requests/' || r.id, 'tool_request', r.id, false);
    v_cancelled := v_cancelled + 1;
  end loop;
  update public.new_tool_requests set status = 'cancelled', review_comment = coalesce(review_comment, 'Project completed')
   where project_id = p_project and status in ('submitted', 'approved');

  update public.parent_tools set home_project_id = null where home_project_id = p_project;
  get diagnostics v_tools = row_count;
  update public.tool_units set current_project_id = null
   where current_project_id = p_project and status not in ('checked_out', 'in_transfer');
  get diagnostics v_units = row_count;

  v_out := public.project_outstanding_tools(p_project);

  for r in select (e ->> 'holder_id')::uuid as holder, count(*) as n
             from jsonb_array_elements(v_out) e group by e ->> 'holder_id' loop
    perform public.notify(r.holder, 'project_return_reminder', 'Return tools from ' || v_p.name,
      v_p.name || ' is complete. You still have ' || r.n || ' tool(s) from it — please return them to the tool crib.',
      '/my-tools', 'project', p_project, true);
  end loop;
  perform public.notify_role('inventory_manager', 'project_completed', v_p.name || ' completed',
    jsonb_array_length(v_out) || ' tool(s) still need to be returned.', '/projects/' || p_project, 'project', p_project, false, auth.uid());

  perform public.log_audit('project_completed', 'projects', p_project, null, p_project,
    v_p.name || ' marked complete — ' || jsonb_array_length(v_out) || ' tool(s) not yet returned',
    jsonb_build_object('note', p_note, 'cancelled_requests', v_cancelled, 'tools_moved_to_company', v_tools,
                       'units_unassigned', v_units, 'outstanding', jsonb_array_length(v_out)));
  return jsonb_build_object('cancelled_requests', v_cancelled, 'tools_moved_to_company', v_tools,
                            'units_unassigned', v_units, 'outstanding', v_out);
end $$;
revoke execute on function public.complete_project(uuid, text) from public, anon;
grant execute on function public.complete_project(uuid, text) to authenticated;

create or replace function public.remind_project_returns(p_project uuid)
returns int language plpgsql security definer set search_path = public as $$
declare r record; v_n int := 0; v_name text;
begin
  if not public.can_manage_project(p_project) then raise exception 'Not authorized'; end if;
  select name into v_name from public.projects where id = p_project;
  for r in select c.holder_id, count(*) n, string_agg(u.unit_code, ', ' order by u.unit_code) codes
             from public.checkouts c join public.tool_units u on u.id = c.unit_id
            where c.project_id = p_project and c.status = 'active' group by c.holder_id loop
    perform public.notify(r.holder_id, 'project_return_reminder', 'Please return tools from ' || v_name,
      'You still have ' || r.n || ' tool(s) from ' || v_name || ': ' || r.codes, '/my-tools', 'project', p_project, true);
    v_n := v_n + 1;
  end loop;
  perform public.log_audit('project_return_reminder', 'projects', p_project, null, p_project,
    'Return reminder sent to ' || v_n || ' person(s) for ' || v_name, '{}'::jsonb);
  return v_n;
end $$;
revoke execute on function public.remind_project_returns(uuid) from public, anon;
grant execute on function public.remind_project_returns(uuid) to authenticated;

create or replace function public.delete_project(p_project uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_p public.projects;
begin
  if not public.is_admin() then raise exception 'Only administrators can delete projects'; end if;
  select * into v_p from public.projects where id = p_project for update;
  if not found then raise exception 'Project not found'; end if;
  if exists (select 1 from public.tool_requests where project_id = p_project)
     or exists (select 1 from public.checkouts where project_id = p_project)
     or exists (select 1 from public.transfers where project_id = p_project)
     or exists (select 1 from public.new_tool_requests where project_id = p_project) then
    raise exception '% has tool history, so it can''t be deleted. Mark it complete instead to keep the records.', v_p.name;
  end if;
  update public.parent_tools set home_project_id = null where home_project_id = p_project;
  update public.tool_units set current_project_id = null where current_project_id = p_project;
  delete from public.projects where id = p_project;
  perform public.log_audit('project_deleted', 'projects', null, null, null, 'Project ' || v_p.name || ' deleted',
    jsonb_build_object('code', v_p.code, 'name', v_p.name));
end $$;
revoke execute on function public.delete_project(uuid) from public, anon;
grant execute on function public.delete_project(uuid) to authenticated;

create or replace function public.person_custody(p_user uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_p public.profiles; v_active jsonb; v_history jsonb; v_projects jsonb;
begin
  if not (p_user = auth.uid() or public.is_staff() or public.is_project_lead_role()) then
    raise exception 'Only Admins, Inventory Managers and Project Leads can view other people''s tools';
  end if;
  select * into v_p from public.profiles where id = p_user;
  if not found then raise exception 'Person not found'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'checkout_id', c.id, 'unit_id', u.id, 'unit_code', u.unit_code, 'unit_status', u.status, 'condition', u.condition,
      'serial_number', u.serial_number, 'tool', pt.name, 'brand', pt.brand, 'image_url', pt.image_url,
      'project_id', pr.id, 'project_name', pr.name, 'project_status', pr.status,
      'checked_out_at', c.checked_out_at, 'expected_return_date', c.expected_return_date,
      'overdue', c.expected_return_date < current_date, 'approved_by', ap.full_name)
      order by c.expected_return_date), '[]'::jsonb) into v_active
  from public.checkouts c
  join public.tool_units u on u.id = c.unit_id
  join public.parent_tools pt on pt.id = u.parent_tool_id
  join public.projects pr on pr.id = c.project_id
  left join public.profiles ap on ap.id = c.approved_by
  where c.holder_id = p_user and c.status = 'active';

  select coalesce(jsonb_agg(x order by x ->> 'returned_at' desc), '[]'::jsonb) into v_history from (
    select jsonb_build_object('checkout_id', c.id, 'unit_id', u.id, 'unit_code', u.unit_code, 'tool', pt.name,
        'project_name', pr.name, 'checked_out_at', c.checked_out_at, 'returned_at', c.returned_at, 'how', c.status) x
    from public.checkouts c
    join public.tool_units u on u.id = c.unit_id
    join public.parent_tools pt on pt.id = u.parent_tool_id
    join public.projects pr on pr.id = c.project_id
    where c.holder_id = p_user and c.status <> 'active'
    order by c.returned_at desc nulls last limit 50) h;

  select coalesce(jsonb_agg(jsonb_build_object('id', pr.id, 'name', pr.name, 'status', pr.status, 'member_role', pm.member_role)
      order by pr.name), '[]'::jsonb) into v_projects
  from public.project_members pm join public.projects pr on pr.id = pm.project_id where pm.user_id = p_user;

  return jsonb_build_object(
    'profile', jsonb_build_object('id', v_p.id, 'full_name', v_p.full_name, 'email', v_p.email, 'phone', v_p.phone,
      'role', v_p.role, 'job_title', v_p.job_title, 'employee_code', v_p.employee_code, 'is_active', v_p.is_active,
      'approval_status', v_p.approval_status),
    'active', v_active, 'history', v_history, 'projects', v_projects);
end $$;
revoke execute on function public.person_custody(uuid) from public, anon;
grant execute on function public.person_custody(uuid) to authenticated;

create or replace function public.people_tool_counts()
returns table (user_id uuid, active_count int, overdue_count int)
language sql stable security definer set search_path = public as $$
  select c.holder_id, count(*)::int, count(*) filter (where c.expected_return_date < current_date)::int
    from public.checkouts c
   where c.status = 'active' and (public.is_staff() or public.is_project_lead_role())
   group by c.holder_id
$$;
revoke execute on function public.people_tool_counts() from public, anon;
grant execute on function public.people_tool_counts() to authenticated;

create or replace function public.audit_row_change()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_row jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
  v_old jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) else null end;
  v_changes jsonb := '{}'::jsonb;
  k text;
  v_project uuid;
  v_label text;
begin
  if tg_op = 'UPDATE' then
    for k in select jsonb_object_keys(v_row) loop
      if k not in ('updated_at', 'updated_by') and (v_row -> k) is distinct from (v_old -> k) then
        v_changes := v_changes || jsonb_build_object(k, jsonb_build_object('from', v_old -> k, 'to', v_row -> k));
      end if;
    end loop;
    if v_changes = '{}'::jsonb then return new; end if;
  end if;

  v_project := case
    when tg_table_name = 'projects' then (v_row ->> 'id')::uuid
    when tg_table_name = 'project_members' then (v_row ->> 'project_id')::uuid
    when tg_table_name = 'parent_tools' then (v_row ->> 'home_project_id')::uuid
    else null end;
  if v_project is not null and not exists (select 1 from public.projects where id = v_project) then
    v_project := null;
  end if;
  v_label := coalesce(v_row ->> 'name', v_row ->> 'full_name', v_row ->> 'key', v_row ->> 'parent_code', tg_table_name);

  insert into public.audit_logs (actor_id, action, entity_type, entity_id, project_id, summary, details)
  values (
    auth.uid(), lower(tg_op), tg_table_name,
    case when tg_table_name = 'app_settings' then null else (v_row ->> 'id')::uuid end,
    v_project,
    initcap(lower(tg_op)) || 'd ' || replace(tg_table_name, '_', ' ') || ': ' || v_label,
    case when tg_op = 'UPDATE' then jsonb_build_object('changes', v_changes) else jsonb_build_object('row', v_row) end);
  return coalesce(new, old);
end $$;
revoke execute on function public.audit_row_change() from public, anon, authenticated;

-- >>> migrations/20261202000000_remove_em_dashes.sql
-- MC Aquatic: remove em dashes from messages the database writes (notifications, audit log, errors).
-- Rewrites every public function whose body contains an em dash, keeping its grants, security and search_path
-- (CREATE OR REPLACE from pg_get_functiondef). Specific phrases first, then a generic fallback.
do $$
declare
  r record;
  d text;
begin
  for r in
    select p.oid from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.prokind = 'f' and p.prosrc like '%—%'
  loop
    d := pg_get_functiondef(r.oid);
    d := replace(d, 'Approved — ready for collection', 'Approved and ready for collection');
    d := replace(d, 'No unit is free yet — you will be notified', 'No unit is free yet. You will be notified');
    d := replace(d, 'The warehouse is picking it — you will be notified', 'The warehouse is picking it. You will be notified');
    d := replace(d, ' — due back ', ', due back ');
    d := replace(d, ' — back in service', ' (back in service)');
    d := replace(d, ' — retired', ' (retired)');
    d := replace(d, 'Unit % is % — return or release it first', 'Unit % is %. Return or release it first');
    d := replace(d, 'Unit % is % — scan the reserved unit', 'Unit % is %. Scan the reserved unit');
    d := replace(d, ' — pick from ', '. Pick from ');
    d := replace(d, 'tool(s) from it — please return them', 'tool(s) from it. Please return them');
    d := replace(d, ' marked complete — ', ' marked complete: ');
    d := replace(d, ' — ', ': ');   -- e.g. 'NTR-3001: <project>. Purpose: ...'
    d := replace(d, '—', '-');
    execute d;
  end loop;
end $$;

-- >>> seed.sql
-- MC Aquatic — starter tool categories (copied from ToolConnected).
-- Safe to re-run. Edit or add MC Aquatic-specific categories here before running.
-- image_url values point at icons bundled with the app front end (/tools/*.svg).
insert into public.tool_categories (name, code, description, image_url) values
  ('Compressors', 'CMP', 'Air compressors', '/tools/compressor.svg'),
  ('Extension Cords', 'CRD', 'Heavy-duty extension cords and spider boxes', '/tools/cord.svg'),
  ('Drills', 'DRL', 'Cordless drill/drivers and hammer drills', '/tools/drill.svg'),
  ('Generators', 'GEN', 'Portable and inverter generators', '/tools/generator.svg'),
  ('Grinders', 'GRD', 'Angle grinders and surface grinders', '/tools/grinder.svg'),
  ('Impact Drivers', 'IMP', 'Impact drivers and impact wrenches', '/tools/impact.svg'),
  ('Ladders', 'LAD', 'Step, extension and multi-position ladders', '/tools/ladder.svg'),
  ('Laser Levels', 'LSR', 'Line, rotary and point lasers', '/tools/laser.svg'),
  ('Concrete Mixers', 'MIX', 'Cement and mortar mixers', '/tools/mixer.svg'),
  ('Measuring Tools', 'MSR', 'Tapes, laser measures, levels and wheels', '/tools/measure.svg'),
  ('Nail Guns', 'NLG', 'Framing, finish and brad nailers', '/tools/nailer.svg'),
  ('Safety Equipment', 'SAF', 'Fall protection, respiratory and gas detection', '/tools/safety.svg'),
  ('Saws', 'SAW', 'Circular, reciprocating, miter, cut-off saws', '/tools/saw.svg'),
  ('Welders', 'WLD', 'MIG, stick and engine-drive welders', '/tools/welder.svg')
on conflict (code) do nothing;
