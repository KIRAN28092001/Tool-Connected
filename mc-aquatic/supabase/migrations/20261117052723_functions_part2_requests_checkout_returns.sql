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
