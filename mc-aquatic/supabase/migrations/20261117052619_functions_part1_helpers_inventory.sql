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
