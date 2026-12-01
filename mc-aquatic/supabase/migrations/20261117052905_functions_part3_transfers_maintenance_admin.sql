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
