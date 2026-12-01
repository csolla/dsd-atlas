-- 34: A task in several projects, like Asana's
--
-- A task lives in one project (tasks.campaign_id, its home) and can also be
-- added to others (task_projects), for example a web request that is both in
-- "Web Dev — Intake & Review" and in "Web Dev — Development Pipeline"
-- (Carlota, 1 Dec). In each project it has its own section and place, and
-- shows that project's fields. Everything else (title, assignee, dates,
-- status, subtasks, comments, files, time) is the one task.
--
--   * Who sees it: anyone who can see any of its projects. Its subtasks,
--     comments and files go with it.
--   * Fields with the same name and type in two of its projects hold the
--     same value (Asana's fields are shared across projects): changing one
--     changes the other. A choice is only copied when the other field has
--     that option.
--   * Rules: each project's rules run for the task. Adding it to a project
--     counts as "task added" there, and moving it between that project's
--     sections as "section changed". New action: add to another project.
--   * Only main tasks; not templates or personal to-dos. Removing a task from
--     a project it was added to removes that project's field values.
--   * Imports add the link when an Asana task is in several moved projects.
--
-- Safe to run more than once.

create table if not exists public.task_projects (
  task_id uuid not null references public.tasks(id) on delete cascade,
  campaign_id uuid not null references public.campaigns(id) on delete cascade,
  section_id uuid references public.sections(id) on delete set null,
  position double precision not null default 0,
  added_by uuid default auth.uid() references public.people(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (task_id, campaign_id)
);
create index if not exists task_projects_campaign_idx on public.task_projects (campaign_id);

-- ---------------------------------------------------------------------------
-- Who can see a task: its home project, or any project it (or, for a
-- subtask, its main task) was added to
-- ---------------------------------------------------------------------------
create or replace function public.person_can_see_task(p_person uuid, p_task uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((
    select public.person_can_see_campaign(p_person, t.campaign_id)
        or exists (select 1 from public.task_projects tp
                   where tp.task_id in (t.id, t.parent_id) and public.person_can_see_campaign(p_person, tp.campaign_id))
    from public.tasks t where t.id = p_task), false)
$$;

-- For the tasks table's own rules: checked on the row's values, so the row
-- isn't looked up again
create or replace function public.can_see_task_row(p_id uuid, p_campaign uuid, p_parent uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.can_see_campaign(p_campaign)
      or exists (select 1 from public.task_projects tp
                 where tp.task_id in (p_id, p_parent) and public.can_see_campaign(tp.campaign_id))
$$;

create or replace function public.can_see_task(p_task uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.person_can_see_task(auth.uid(), p_task)
$$;

-- Files are stored under "<task id>/..."
create or replace function public.can_see_task_folder(p_folder text)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select public.person_can_see_task(auth.uid(), id) from public.tasks where id::text = p_folder), false)
$$;

revoke execute on function public.person_can_see_task(uuid, uuid) from public, anon, authenticated;
revoke execute on function public.can_see_task_row(uuid, uuid, uuid) from public, anon;
grant execute on function public.can_see_task_row(uuid, uuid, uuid) to authenticated;

drop policy if exists "tasks: active users read" on public.tasks;
create policy "tasks: active users read" on public.tasks
  for select to authenticated using (public.is_active_user() and public.can_see_task_row(id, campaign_id, parent_id));

drop policy if exists "tasks: admin and members edit" on public.tasks;
create policy "tasks: admin and members edit" on public.tasks
  for update to authenticated using (public.can_edit_work() and public.can_see_task_row(id, campaign_id, parent_id))
  with check (public.can_edit_work() and public.can_see_task_row(id, campaign_id, parent_id));

drop policy if exists "tasks: admin and members delete" on public.tasks;
create policy "tasks: admin and members delete" on public.tasks
  for delete to authenticated using (public.can_edit_work() and public.can_see_task_row(id, campaign_id, parent_id));

-- Subtasks are added under a main task the person can see in any project
drop policy if exists "tasks: admin and members create" on public.tasks;
create policy "tasks: admin and members create" on public.tasks
  for insert to authenticated with check (public.can_edit_work() and (
    public.can_see_campaign(campaign_id) or (parent_id is not null and public.can_see_task(parent_id))));

-- An assignee must be able to see the task in at least one of its projects
create or replace function public.check_task_assignee_access()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.assignee_id is not null
     and (tg_op = 'INSERT' or new.assignee_id is distinct from old.assignee_id)
     and not public.person_can_see_campaign(new.assignee_id, new.campaign_id)
     and not exists (select 1 from public.task_projects tp
                     where tp.task_id in (new.id, new.parent_id) and public.person_can_see_campaign(new.assignee_id, tp.campaign_id)) then
    raise exception '% can''t see this private project. Add them to it first.', public.person_name(new.assignee_id);
  end if;
  return new;
end $$;

-- Notifications about a task go to people who can see it in any project
create or replace function public.notify(
  p_recipient uuid, p_type text, p_message text, p_task uuid default null, p_actor uuid default null,
  p_dedupe text default null, p_unit text default null, p_month date default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if current_setting('atlas.importing', true) = 'on' then
    return;
  end if;
  if p_recipient is null or p_recipient = p_actor then
    return;
  end if;
  if not exists (select 1 from public.people where id = p_recipient and active) then
    return;
  end if;
  if p_task is not null and exists (
    select 1 from public.tasks t join public.campaigns c on c.id = t.campaign_id
    where t.id = p_task and c.is_template) then
    return;
  end if;
  if p_task is not null and not public.person_can_see_task(p_recipient, p_task) then
    return;
  end if;
  insert into public.notifications (recipient_id, type, task_id, actor_id, business_unit, month, message, dedupe_key)
  values (p_recipient, p_type, p_task, p_actor, p_unit, p_month, p_message, p_dedupe)
  on conflict (recipient_id, dedupe_key) where dedupe_key is not null do nothing;
end $$;
revoke execute on function public.notify(uuid, text, text, uuid, uuid, text, text, date) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Adding a task to another project
-- ---------------------------------------------------------------------------
create or replace function public.check_task_project()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  t record;
begin
  if tg_op = 'UPDATE' and (new.task_id <> old.task_id or new.campaign_id <> old.campaign_id) then
    raise exception 'Remove the task from this project and add it to the other one instead';
  end if;
  select tk.parent_id, tk.campaign_id, c.is_template, c.personal_of into t
  from public.tasks tk join public.campaigns c on c.id = tk.campaign_id where tk.id = new.task_id;
  if not found then
    raise exception 'Task not found';
  end if;
  if t.parent_id is not null then
    raise exception 'Only main tasks can be in several projects. Subtasks go with their main task.';
  end if;
  if t.campaign_id = new.campaign_id then
    raise exception 'The task is already in this project';
  end if;
  if t.is_template or t.personal_of is not null or exists (
    select 1 from public.campaigns where id = new.campaign_id and (is_template or personal_of is not null)) then
    raise exception 'Templates and personal to-dos can''t share tasks with other projects';
  end if;
  if new.section_id is not null and not exists (
    select 1 from public.sections where id = new.section_id and campaign_id = new.campaign_id) then
    raise exception 'That section belongs to a different project';
  end if;
  if tg_op = 'INSERT' and new.position = 0 then
    new.position := greatest(
      coalesce((select max(position) from public.tasks where campaign_id = new.campaign_id and parent_id is null), 0),
      coalesce((select max(position) from public.task_projects where campaign_id = new.campaign_id), 0)) + 1000;
  end if;
  return new;
end $$;

drop trigger if exists check_task_project on public.task_projects;
create trigger check_task_project
  before insert or update on public.task_projects
  for each row execute function public.check_task_project();

-- Only main tasks can be added elsewhere: a task with links can't become a subtask
create or replace function public.check_linked_task_stays_main()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.parent_id is not null and exists (select 1 from public.task_projects where task_id = new.id) then
    raise exception 'This task is also in other projects, so it can''t become a subtask';
  end if;
  return new;
end $$;
drop trigger if exists check_linked_task_stays_main on public.tasks;
create trigger check_linked_task_stays_main
  before update of parent_id on public.tasks
  for each row execute function public.check_linked_task_stays_main();

-- If a task moves to the project it was also in, that link isn't needed
create or replace function public.drop_link_to_home()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  delete from public.task_projects where task_id = new.id and campaign_id = new.campaign_id;
  return null;
end $$;
drop trigger if exists drop_link_to_home on public.tasks;
create trigger drop_link_to_home
  after update of campaign_id on public.tasks
  for each row execute function public.drop_link_to_home();

alter table public.task_projects enable row level security;
revoke all on public.task_projects from anon;
grant select, insert, update, delete on public.task_projects to authenticated;

drop policy if exists "task projects: who can see the project reads" on public.task_projects;
create policy "task projects: who can see the project reads" on public.task_projects
  for select to authenticated using (public.is_active_user() and public.can_see_campaign(campaign_id));
drop policy if exists "task projects: admin and members add" on public.task_projects;
create policy "task projects: admin and members add" on public.task_projects
  for insert to authenticated with check (public.can_edit_work() and public.can_see_campaign(campaign_id) and public.can_see_task(task_id));
drop policy if exists "task projects: admin and members move" on public.task_projects;
create policy "task projects: admin and members move" on public.task_projects
  for update to authenticated using (public.can_edit_work() and public.can_see_campaign(campaign_id))
  with check (public.can_edit_work() and public.can_see_campaign(campaign_id));
drop policy if exists "task projects: admin and members remove" on public.task_projects;
create policy "task projects: admin and members remove" on public.task_projects
  for delete to authenticated using (public.can_edit_work() and (public.can_see_campaign(campaign_id) or public.can_see_task(task_id)));

-- ---------------------------------------------------------------------------
-- Field values: a field of any project the task is in. The value carries
-- the field's project, so each project loads its own values in one go.
-- ---------------------------------------------------------------------------
create or replace function public.check_field_value()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  t record;
  field_campaign uuid;
begin
  select campaign_id, parent_id into t from public.tasks where id = new.task_id;
  if not found then
    raise exception 'Task not found';
  end if;
  if t.parent_id is not null then
    raise exception 'Subtasks don''t have their own fields';
  end if;
  select campaign_id into field_campaign from public.custom_fields where id = new.field_id;
  if field_campaign is null or (field_campaign <> t.campaign_id and not exists (
    select 1 from public.task_projects where task_id = new.task_id and campaign_id = field_campaign)) then
    raise exception 'That field belongs to a different project';
  end if;
  new.campaign_id := field_campaign;
  new.updated_at := now();
  new.updated_by := coalesce(auth.uid(), new.updated_by);
  return new;
end $$;

-- Is the task in this project (its home or added to it)?
create or replace function public.task_in_campaign(p_task uuid, p_campaign uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.tasks where id = p_task and campaign_id = p_campaign)
      or exists (select 1 from public.task_projects where task_id = p_task and campaign_id = p_campaign)
$$;

-- Copy a value to the fields with the same name and type in the task's
-- other projects (null value = clear them)
create or replace function public.share_field_value(p_task uuid, p_field uuid, p_value jsonb)
returns void language plpgsql security definer set search_path = public as $$
declare
  f public.custom_fields;
  other public.custom_fields;
begin
  select * into f from public.custom_fields where id = p_field;
  if not found then
    return;
  end if;
  perform set_config('atlas.sharing_fields', 'on', true);
  for other in
    select o.* from public.custom_fields o
    where o.id <> f.id and o.campaign_id <> f.campaign_id and o.type = f.type
      and lower(trim(o.name)) = lower(trim(f.name)) and public.task_in_campaign(p_task, o.campaign_id)
  loop
    if p_value is null then
      delete from public.task_field_values where task_id = p_task and field_id = other.id;
    elsif other.type = 'choice' and not coalesce(other.settings->'options', '[]') ? (p_value #>> '{}') then
      continue;
    elsif other.type = 'multi' and exists (
      select 1 from jsonb_array_elements_text(p_value) v
      where not coalesce(other.settings->'options', '[]') ? v) then
      continue;
    else
      insert into public.task_field_values (task_id, field_id, value) values (p_task, other.id, p_value)
      on conflict (task_id, field_id) do update set value = excluded.value
      where task_field_values.value is distinct from excluded.value;
    end if;
  end loop;
  perform set_config('atlas.sharing_fields', 'off', true);
end $$;
revoke execute on function public.share_field_value(uuid, uuid, jsonb) from public, anon, authenticated;

create or replace function public.share_field_values()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('atlas.sharing_fields', true), '') = 'on' then
    return null;
  end if;
  if tg_op = 'DELETE' then
    -- Not when the field itself, or the task's place in its project, is going
    if exists (select 1 from public.custom_fields where id = old.field_id)
       and public.task_in_campaign(old.task_id, old.campaign_id) then
      perform public.share_field_value(old.task_id, old.field_id, null);
    end if;
  elsif tg_op = 'INSERT' or new.value is distinct from old.value then
    perform public.share_field_value(new.task_id, new.field_id, new.value);
  end if;
  return null;
end $$;

drop trigger if exists share_field_values on public.task_field_values;
create trigger share_field_values
  after insert or update or delete on public.task_field_values
  for each row execute function public.share_field_values();

-- Added to a project: its same-named fields take the values the task already
-- has. Removed: that project's values go.
create or replace function public.task_project_fields()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v record;
begin
  if tg_op = 'DELETE' then
    delete from public.task_field_values where task_id = old.task_id and campaign_id = old.campaign_id;
    return null;
  end if;
  for v in select field_id, value from public.task_field_values where task_id = new.task_id and campaign_id <> new.campaign_id loop
    perform public.share_field_value(new.task_id, v.field_id, v.value);
  end loop;
  return null;
end $$;

drop trigger if exists task_project_fields on public.task_projects;
create trigger task_project_fields
  after insert or delete on public.task_projects
  for each row execute function public.task_project_fields();

-- ---------------------------------------------------------------------------
-- Rules: each project's rules run for the task, with the task's section in
-- that project. New action {"type": "add_to_project", "campaign_id", "section_id"}.
-- ---------------------------------------------------------------------------
create or replace function public.task_section_in(p_task uuid, p_campaign uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select coalesce(
    (select section_id from public.tasks where id = p_task and campaign_id = p_campaign),
    (select section_id from public.task_projects where task_id = p_task and campaign_id = p_campaign))
$$;

-- Put the task in a section of one of its projects
create or replace function public.set_task_section(p_task uuid, p_campaign uuid, p_section uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.sections where id = p_section and campaign_id = p_campaign) then
    return;
  end if;
  update public.tasks set section_id = p_section where id = p_task and campaign_id = p_campaign;
  update public.task_projects set section_id = p_section where task_id = p_task and campaign_id = p_campaign;
end $$;
revoke execute on function public.set_task_section(uuid, uuid, uuid) from public, anon, authenticated;

create or replace function public.rule_action(p_task uuid, p_act jsonb, p_rule public.rules)
returns void language plpgsql security definer set search_path = public as $$
declare
  t public.tasks;
  d date;
  monday date;
  week text;
  sid uuid;
  sub_title text;
  n int := 0;
  target public.campaigns;
begin
  select * into t from public.tasks where id = p_task;
  case p_act->>'type'
  when 'assign' then
    update public.tasks set assignee_id = nullif(p_act->>'person_id', '')::uuid where id = p_task;
  when 'section' then
    perform public.set_task_section(p_task, p_rule.campaign_id, (p_act->>'section_id')::uuid);
  when 'field' then
    if p_act->'value' is null or p_act->'value' = 'null'::jsonb then
      delete from public.task_field_values where task_id = p_task and field_id = (p_act->>'field_id')::uuid;
    elsif exists (select 1 from public.custom_fields where id = (p_act->>'field_id')::uuid and campaign_id = p_rule.campaign_id) then
      insert into public.task_field_values (task_id, field_id, value) values (p_task, (p_act->>'field_id')::uuid, p_act->'value')
      on conflict (task_id, field_id) do update set value = excluded.value;
    end if;
  when 'due' then
    update public.tasks set due_date = (now() at time zone 'Europe/Madrid')::date + coalesce((p_act->>'days')::int, 0) where id = p_task;
  when 'status' then
    update public.tasks set status = p_act->>'status' where id = p_task and p_act->>'status' in ('todo', 'in_progress', 'in_review', 'done');
  when 'comment' then
    if coalesce(trim(p_act->>'text'), '') <> '' then
      insert into public.comments (task_id, author_id, body)
      values (p_task, coalesce(p_rule.created_by, auth.uid()), left('Rule “' || p_rule.name || '”: ' || trim(p_act->>'text'), 10000));
    end if;
  when 'subtasks' then
    for sub_title in select trim(value #>> '{}') from jsonb_array_elements(coalesce(p_act->'titles', '[]')) loop
      continue when sub_title = '';
      n := n + 1;
      insert into public.tasks (campaign_id, parent_id, title, status, position, created_by)
      values (t.campaign_id, p_task, left(sub_title, 300), 'todo',
              coalesce((select max(position) from public.tasks where parent_id = p_task), 0) + 1000, p_rule.created_by);
    end loop;
  when 'week_section' then
    if p_act->>'source' = 'due' then
      d := t.due_date;
    else
      select (value #>> '{}')::date into d from public.task_field_values
      where task_id = p_task and field_id = (p_act->>'source')::uuid and jsonb_typeof(value) = 'string';
    end if;
    if d is not null then
      monday := d - (extract(isodow from d)::int - 1);
      week := 'Week of ' || to_char(monday, 'FMDD Mon YYYY');
      select id into sid from public.sections where campaign_id = p_rule.campaign_id and name = week limit 1;
      if sid is null then
        insert into public.sections (campaign_id, name, position)
        values (p_rule.campaign_id, week, coalesce((select max(position) from public.sections where campaign_id = p_rule.campaign_id), 0) + 1000)
        returning id into sid;
      end if;
      perform public.set_task_section(p_task, p_rule.campaign_id, sid);
    end if;
  when 'copy' then
    select * into target from public.campaigns where id = (p_act->>'campaign_id')::uuid
      and archived_at is null and not is_template and personal_of is null;
    if target.id is not null and target.id <> p_rule.campaign_id
       and not exists (select 1 from public.tasks where copied_from = p_task and campaign_id = target.id) then
      insert into public.tasks (campaign_id, section_id, title, description, assignee_id, due_date, status, position, created_by, copied_from)
      values (target.id,
              (select id from public.sections where id = nullif(p_act->>'section_id', '')::uuid and campaign_id = target.id),
              t.title, t.description, nullif(p_act->>'person_id', '')::uuid, t.due_date, 'todo',
              coalesce((select max(position) from public.tasks where campaign_id = target.id and parent_id is null), 0) + 1000,
              p_rule.created_by, p_task);
    end if;
  when 'add_to_project' then
    select * into target from public.campaigns where id = (p_act->>'campaign_id')::uuid
      and archived_at is null and not is_template and personal_of is null;
    if target.id is not null and target.id <> t.campaign_id then
      insert into public.task_projects (task_id, campaign_id, section_id, added_by)
      values (p_task, target.id,
              (select id from public.sections where id = nullif(p_act->>'section_id', '')::uuid and campaign_id = target.id),
              p_rule.created_by)
      on conflict (task_id, campaign_id) do nothing;
    end if;
  else
    null;
  end case;
end $$;

-- p_detail->>'campaign_id': only that project's rules (a link added or moved,
-- or one of its fields changed); otherwise the rules of every project the
-- task is in
create or replace function public.run_rules(p_task uuid, p_event text, p_detail jsonb default '{}')
returns void language plpgsql security definer set search_path = public as $$
declare
  t public.tasks;
  r public.rules;
  cond jsonb;
  act jsonb;
  ok boolean;
  sec uuid;
begin
  if coalesce(current_setting('atlas.running_rules', true), '') = 'on'
     or coalesce(current_setting('atlas.importing', true), '') = 'on'
     or coalesce(current_setting('atlas.no_rules', true), '') = 'on' then
    return;
  end if;
  select * into t from public.tasks where id = p_task;
  if not found or t.parent_id is not null then
    return;
  end if;
  perform set_config('atlas.running_rules', 'on', true);
  for r in select ru.* from public.rules ru
           where ru.active and ru.trigger->>'type' = p_event
             and case when nullif(p_detail->>'campaign_id', '') is not null
                      then ru.campaign_id = (p_detail->>'campaign_id')::uuid
                      else public.task_in_campaign(p_task, ru.campaign_id) end
           order by ru.campaign_id = t.campaign_id desc, ru.position, ru.created_at loop
    select * into t from public.tasks where id = p_task;
    sec := public.task_section_in(p_task, r.campaign_id);
    ok := coalesce(case p_event
      when 'task_added' then nullif(r.trigger->>'section_id', '') is null or sec = (r.trigger->>'section_id')::uuid
      when 'section_changed' then nullif(r.trigger->>'section_id', '') is null or sec = (r.trigger->>'section_id')::uuid
      when 'field_changed' then (r.trigger->>'field_id') = (p_detail->>'field_id')
        and (not (r.trigger ? 'value') or public.rule_value_matches(
          (select value from public.task_field_values where task_id = t.id and field_id = (r.trigger->>'field_id')::uuid), r.trigger->'value'))
      when 'assigned' then nullif(r.trigger->>'person_id', '') is null or t.assignee_id = (r.trigger->>'person_id')::uuid
      else true end, false);
    continue when not ok;
    for cond in select value from jsonb_array_elements(r.conditions) loop
      ok := ok and coalesce(case cond->>'type'
        when 'field' then public.rule_value_matches(
          (select value from public.task_field_values where task_id = t.id and field_id = (cond->>'field_id')::uuid), cond->'value')
        when 'section' then sec is not distinct from nullif(cond->>'section_id', '')::uuid
        when 'form' then t.form_id = (cond->>'form_id')::uuid
        else true end, false);
    end loop;
    continue when not ok;
    for act in select value from jsonb_array_elements(r.actions) loop
      begin
        perform public.rule_action(p_task, act, r);
      exception when others then
        raise warning 'Rule "%" could not % : %', r.name, act->>'type', sqlerrm;
      end;
    end loop;
  end loop;
  perform set_config('atlas.running_rules', 'off', true);
end $$;

revoke execute on function public.run_rules(uuid, text, jsonb) from public, anon, authenticated;
revoke execute on function public.rule_action(uuid, jsonb, public.rules) from public, anon, authenticated;

-- A task's home section changing only sets off its home project's rules
create or replace function public.rules_on_task_update()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.parent_id is not null then
    return null;
  end if;
  if new.section_id is distinct from old.section_id and new.section_id is not null then
    perform public.run_rules(new.id, 'section_changed', jsonb_build_object('campaign_id', new.campaign_id));
  end if;
  if new.status = 'done' and old.status <> 'done' then
    perform public.run_rules(new.id, 'completed');
  end if;
  if new.assignee_id is distinct from old.assignee_id and new.assignee_id is not null then
    perform public.run_rules(new.id, 'assigned');
  end if;
  if new.due_date is distinct from old.due_date then
    perform public.run_rules(new.id, 'due_changed');
  end if;
  return null;
end $$;

create or replace function public.rules_on_task_insert()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.parent_id is null then
    perform public.run_rules(new.id, 'task_added', jsonb_build_object('campaign_id', new.campaign_id));
  end if;
  return null;
end $$;

-- A field's change sets off the rules of the field's project
create or replace function public.rules_on_field_value()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' or new.value is distinct from old.value then
    perform public.run_rules(new.task_id, 'field_changed',
      jsonb_build_object('field_id', new.field_id, 'campaign_id', new.campaign_id));
  end if;
  return null;
end $$;

-- Added to a project, or moved between its sections
create or replace function public.rules_on_task_project()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    perform public.run_rules(new.task_id, 'task_added', jsonb_build_object('campaign_id', new.campaign_id));
  elsif new.section_id is distinct from old.section_id and new.section_id is not null then
    perform public.run_rules(new.task_id, 'section_changed', jsonb_build_object('campaign_id', new.campaign_id));
  end if;
  return null;
end $$;

drop trigger if exists rules_on_task_project on public.task_projects;
create trigger rules_on_task_project
  after insert or update of section_id on public.task_projects
  for each row execute function public.rules_on_task_project();

-- Live updates
do $$
begin
  if not exists (select 1 from pg_publication_tables
                 where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'task_projects') then
    alter publication supabase_realtime add table public.task_projects;
  end if;
end $$;

-- Check: should say true, true, true, true
select
  to_regclass('public.task_projects') is not null as links_table,
  (select count(*) from pg_policies where schemaname = 'public' and tablename = 'task_projects') = 4 as link_rules,
  exists (select 1 from pg_trigger where tgname = 'share_field_values') as shared_fields,
  exists (select 1 from pg_trigger where tgname = 'rules_on_task_project') as link_rules_run;
