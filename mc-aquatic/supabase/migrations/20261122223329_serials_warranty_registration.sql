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
