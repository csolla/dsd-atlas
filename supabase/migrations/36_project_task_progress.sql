-- 36: Projects page "Tasks done" counted in the database (Carlota, 1 Dec 2026)
--
-- The Projects page loaded every main task to work out % done, and a plain
-- request stops at 1,000 rows, so most imported projects showed "No tasks".
-- This returns one row per project instead: its main tasks and how many are
-- done. Security invoker: it only counts tasks the person can see.

create or replace function public.project_task_progress()
returns table (campaign_id uuid, total integer, done integer)
language sql stable security invoker set search_path = public as $$
  select t.campaign_id, count(*)::int, count(*) filter (where t.status = 'done')::int
  from public.tasks t
  where t.parent_id is null
  group by t.campaign_id
$$;

revoke execute on function public.project_task_progress() from public, anon;
grant execute on function public.project_task_progress() to authenticated;

-- Check: projects with the most tasks
select c.name, p.total, p.done from public.project_task_progress() p
join public.campaigns c on c.id = p.campaign_id order by p.total desc limit 5;
