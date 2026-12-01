-- 35: Atlas beta feedback (Carlota, 1 Dec 2026)
--
-- A project "Atlas feedback" with an "Atlas feedback" form that everyone
-- signed in can send (the Feedback link in the top bar opens it). Each
-- message becomes a task assigned to Carlota, with its type, where in Atlas,
-- how much it gets in the way, the sender, and any screenshot attached.
-- Visible to everyone (not private), so testers see what's already reported
-- and are notified when Carlota comments or marks theirs fixed.
--
-- Rules: "Blocks my work" goes to the Blocks work section, due tomorrow;
-- moving one to Fixed or Won't do marks it done (Fixed also comments).
--
-- Fixed ids (the app links to the form by its id, FEEDBACK_FORM in js/app.js).
-- Safe to run more than once.

begin;

insert into public.campaigns (id, name, description, department_id, for_department_id, status, start_date,
  owner_id, created_by, planned_hours, private)
select '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Atlas feedback',
  'What people testing DSD Atlas tell us: bugs, ideas, questions and anything confusing. Send yours with Feedback in the top bar.',
  p.department_id, public.department_id_for('corporate'), 'in_progress', current_date, p.id, p.id, 0, false
from public.people p where lower(p.email) = 'csolla@digitalsmiledesign.com'
on conflict (id) do nothing;

insert into public.sections (id, campaign_id, name, position) values
  ('f28b4a06-66ce-5cbb-815e-d1b7737f4ce2', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Blocks work', 1000),
  ('078a57bd-540c-52b5-abe0-4eeace85d04e', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'New', 2000),
  ('ad9f367e-7810-526e-86be-a8857d0948f1', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Looking into it', 3000),
  ('0c87e897-733f-55d2-b74b-2ee313956993', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Fixed', 4000),
  ('816e88f6-85aa-5179-aa22-a87f786c8cbf', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Won''t do', 5000),
  ('f257fc88-bbf3-56e7-8925-9da4bd2bd8a6', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Later (2027)', 6000)
on conflict (id) do nothing;

insert into public.custom_fields (id, campaign_id, name, type, settings, position) values
  ('725480f2-b843-5832-8480-f645cf5a7146', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Type', 'choice',
   '{"options": ["Bug", "Idea", "Question", "Confusing"], "colors": {"Bug": "red", "Idea": "green", "Question": "blue", "Confusing": "yellow"}}', 1000),
  ('726a7177-b323-5fdd-8801-bccf32c0b301', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Impact', 'choice',
   '{"options": ["Blocks my work", "Annoying", "Small"], "colors": {"Blocks my work": "red", "Annoying": "orange", "Small": "cool-gray"}}', 2000),
  ('6f1fc6a2-716d-5328-a030-0243d50ee684', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Where', 'choice',
   '{"options": ["My tasks", "Projects list", "A project (List, Kanban, Board, Calendar)", "Task panel", "My time", "Portfolios", "Forms", "Dashboards", "Search", "Signing in", "Phone", "Somewhere else"]}', 3000),
  ('d97d047e-fc4e-5f8e-9f77-fc08ebf99e46', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Sent by', 'person', '{}', 4000)
on conflict (id) do nothing;

insert into public.forms (id, campaign_id, name, intro, title_label, section_id, assignee_id, requestor_field_id, questions, active, created_by)
select '294f0984-7581-53ec-b9a0-8c40d52e55c9', '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', 'Atlas feedback',
  'Thanks for testing DSD Atlas! Tell us about anything that broke, confused you, or that you miss from Asana. One thing per message is easiest. Carlota reads every one and replies in the task.',
  'What happened, or what do you need?', '078a57bd-540c-52b5-abe0-4eeace85d04e', p.id, 'd97d047e-fc4e-5f8e-9f77-fc08ebf99e46',
  '[
    {"key": "type", "label": "What kind of feedback is it?", "required": true, "type": "choice", "target": "field", "field_id": "725480f2-b843-5832-8480-f645cf5a7146"},
    {"key": "impact", "label": "How much does it get in your way?", "required": true, "type": "choice", "target": "field", "field_id": "726a7177-b323-5fdd-8801-bccf32c0b301"},
    {"key": "where", "label": "Where in Atlas?", "required": false, "type": "choice", "target": "field", "field_id": "6f1fc6a2-716d-5328-a030-0243d50ee684"},
    {"key": "details", "label": "Tell us more", "help": "What you did, what you expected, and what happened instead. For an idea: what it would help you do.", "required": false, "type": "text", "target": "text"},
    {"key": "screenshot", "label": "Screenshot", "help": "Optional, but it helps a lot (Cmd+Shift+4 on a Mac)", "required": false, "type": "file", "target": "files"}
  ]'::jsonb, true, p.id
from public.people p where lower(p.email) = 'csolla@digitalsmiledesign.com'
on conflict (id) do nothing;

insert into public.rules (id, campaign_id, name, active, trigger, conditions, actions, position, created_by)
select r.id::uuid, '893d9fbd-63d9-5a94-a9ab-8878a981a6f5', r.name, true, r.trigger::jsonb, r.conditions::jsonb, r.actions::jsonb, r.position, p.id
from public.people p, (values
  ('2229b338-ee38-541c-95bd-768ef1822971', 'Blocking feedback goes first, due tomorrow',
   '{"type": "task_added"}',
   '[{"type": "field", "field_id": "726a7177-b323-5fdd-8801-bccf32c0b301", "value": "Blocks my work"}]',
   '[{"type": "section", "section_id": "f28b4a06-66ce-5cbb-815e-d1b7737f4ce2"}, {"type": "due", "days": 1}]', 1000),
  ('5d8f1c96-fca0-5d93-a46b-f1eba0299721', 'Fixed: mark done and tell the sender',
   '{"type": "section_changed", "section_id": "0c87e897-733f-55d2-b74b-2ee313956993"}', '[]',
   '[{"type": "status", "status": "done"}, {"type": "comment", "text": "Fixed, thank you for flagging it! If you still see the old behaviour, refresh Atlas (Cmd+Shift+R)."}]', 2000),
  ('0f872c9a-670c-56aa-a548-62ed45941046', 'Won''t do: mark done',
   '{"type": "section_changed", "section_id": "816e88f6-85aa-5179-aa22-a87f786c8cbf"}', '[]',
   '[{"type": "status", "status": "done"}]', 3000)
) as r(id, name, trigger, conditions, actions, position)
where lower(p.email) = 'csolla@digitalsmiledesign.com'
on conflict (id) do nothing;

commit;

-- Check: should say 1, 6, 4, 1, 3
select
  (select count(*) from public.campaigns where id = '893d9fbd-63d9-5a94-a9ab-8878a981a6f5') as project,
  (select count(*) from public.sections where campaign_id = '893d9fbd-63d9-5a94-a9ab-8878a981a6f5') as sections,
  (select count(*) from public.custom_fields where campaign_id = '893d9fbd-63d9-5a94-a9ab-8878a981a6f5') as fields,
  (select count(*) from public.forms where id = '294f0984-7581-53ec-b9a0-8c40d52e55c9') as form,
  (select count(*) from public.rules where campaign_id = '893d9fbd-63d9-5a94-a9ab-8878a981a6f5') as rules;
