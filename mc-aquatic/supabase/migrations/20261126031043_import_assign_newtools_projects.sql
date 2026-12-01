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
