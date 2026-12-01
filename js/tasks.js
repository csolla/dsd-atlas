import { supabase } from './supabase.js';
import { announce } from './realtime.js';
import { fmtShortDate } from './ui.js';

// Dates are 'YYYY-MM-DD' strings in local time, so they compare as text
export function isoDate(date) {
  const pad = n => String(n).padStart(2, '0');
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`;
}

export function todayIso(offsetDays = 0) {
  const date = new Date();
  date.setDate(date.getDate() + offsetDays);
  return isoDate(date);
}

// A subtask without its own date uses its parent task's date
export function effectiveDue(task, parent) {
  return task.due_date || parent?.due_date || null;
}

// "Today", "Tomorrow", "Fri", "2 days late", or a date further out
export function friendlyDue(due, status) {
  if (!due) return '';
  const today = todayIso();
  if (due === today) return 'Today';
  if (due === todayIso(1)) return 'Tomorrow';
  if (due < today) {
    if (status === 'done') return fmtShortDate(due);
    const days = Math.round((new Date(today) - new Date(due)) / 86400000);
    return `${days} day${days === 1 ? '' : 's'} late`;
  }
  if (due <= todayIso(6)) {
    const [y, m, d] = due.split('-').map(Number);
    return new Date(y, m - 1, d).toLocaleDateString('en-GB', { weekday: 'long' });
  }
  return fmtShortDate(due);
}
export function isOverdue(due, status) {
  return Boolean(due) && status !== 'done' && due < todayIso();
}

// My tasks groups. "This week" is the next 7 days, starting tomorrow.
export const DUE_GROUPS = {
  overdue: 'Overdue',
  today: 'Today',
  week: 'This week',
  later: 'Later',
  none: 'No date',
};

export function dueGroup(due) {
  if (!due) return 'none';
  const today = todayIso();
  if (due < today) return 'overdue';
  if (due === today) return 'today';
  if (due <= todayIso(7)) return 'week';
  return 'later';
}

// Board order: a new position between two neighbours (either may be missing)
export function positionBetween(before, after) {
  if (before == null && after == null) return 1000;
  if (before == null) return after - 1000;
  if (after == null) return before + 1000;
  return (before + after) / 2;
}

export function byPosition(a, b) {
  return a.position - b.position || a.created_at.localeCompare(b.created_at);
}

// % of main tasks done (subtasks don't count), or null when there are none
export function tasksDonePct(tasks) {
  const main = tasks.filter(t => !t.parent_id);
  if (!main.length) return null;
  return Math.round(main.filter(t => t.status === 'done').length / main.length * 100);
}

export function announceTaskChange() {
  announce('tasks-changed');
}

// A project's tasks: its own, plus tasks that live in another project and
// were also added here (34_task_in_several_projects.sql), with their
// subtasks. An added task shows this project's section and place; `linked`
// is set on it, and `home_section_id` keeps its section at home.
export async function loadCampaignTasks(campaignId) {
  const [own, links] = await Promise.all([
    supabase.from('tasks').select('*').eq('campaign_id', campaignId),
    supabase.from('task_projects').select('task_id, section_id, position').eq('campaign_id', campaignId),
  ]);
  if (own.error) throw own.error;
  // Before migration 34 has run there are no links: show the project's own tasks
  if (links.error || !links.data.length) return own.data;
  const place = new Map(links.data.map(l => [l.task_id, l]));
  const ids = [...place.keys()];
  const added = [];
  for (let i = 0; i < ids.length; i += 100) {
    const chunk = ids.slice(i, i + 100).join(',');
    const { data, error } = await supabase.from('tasks').select('*').or(`id.in.(${chunk}),parent_id.in.(${chunk})`);
    if (error) throw error;
    added.push(...data);
  }
  const seen = new Set(own.data.map(t => t.id));
  added.forEach(t => {
    if (seen.has(t.id)) return;
    seen.add(t.id);
    const link = place.get(t.id);
    if (link) Object.assign(t, { linked: true, home_section_id: t.section_id, section_id: link.section_id, position: link.position });
    own.data.push(t);
  });
  return own.data;
}

// Save a task from a project page: for a task added from another project,
// its section and place are this project's (task_projects), the rest is the task
export async function saveTaskIn(campaignId, task, values) {
  const place = {};
  const rest = { ...values };
  if (task.linked) {
    ['section_id', 'position'].forEach(key => {
      if (key in rest) { place[key] = rest[key]; delete rest[key]; }
    });
  }
  if (Object.keys(place).length) {
    const { error } = await supabase.from('task_projects').update(place).eq('task_id', task.id).eq('campaign_id', campaignId);
    if (error) throw error;
    if (!Object.keys(rest).length) announceTaskChange();
  }
  if (Object.keys(rest).length) return updateTask(task.id, rest);
  return task;
}

// The other projects a task is in: [{ campaign_id, section_id, campaign: { id, name, ... } }]
// (only those the person can see)
export async function loadTaskLinks(taskId) {
  const { data, error } = await supabase.from('task_projects')
    .select('campaign_id, section_id, position, campaign:campaign_id(id, name, private, owner_id, created_by, personal_of, archived_at)')
    .eq('task_id', taskId);
  if (error) return [];
  return data.filter(l => l.campaign).sort((a, b) => a.campaign.name.localeCompare(b.campaign.name));
}

export async function addTaskToProject(taskId, campaignId, sectionId = null) {
  const { error } = await supabase.from('task_projects').insert({ task_id: taskId, campaign_id: campaignId, section_id: sectionId || null });
  if (error) throw error;
  announceTaskChange();
}

export async function removeTaskFromProject(taskId, campaignId) {
  const { error } = await supabase.from('task_projects').delete().eq('task_id', taskId).eq('campaign_id', campaignId);
  if (error) throw error;
  announceTaskChange();
}

export async function setLinkedSection(taskId, campaignId, sectionId) {
  const { error } = await supabase.from('task_projects').update({ section_id: sectionId || null }).eq('task_id', taskId).eq('campaign_id', campaignId);
  if (error) throw error;
  announceTaskChange();
}

export async function createTask(values) {
  const { data, error } = await supabase.from('tasks').insert(values).select().single();
  if (error) throw error;
  announceTaskChange();
  return data;
}

export async function updateTask(id, values) {
  const { data, error } = await supabase.from('tasks').update(values).eq('id', id).select().single();
  if (error) throw error;
  announceTaskChange();
  return data;
}

export async function deleteTask(id) {
  const { error } = await supabase.from('tasks').delete().eq('id', id);
  if (error) throw error;
  announceTaskChange();
}

// Sections: named groups of tasks inside a project, in their own order ---------

export async function loadSections(campaignId) {
  const { data, error } = await supabase.from('sections').select('*').eq('campaign_id', campaignId);
  if (error) throw error;
  return data.sort(byPosition);
}

export async function createSection(values) {
  const { data, error } = await supabase.from('sections').insert(values).select().single();
  if (error) throw error;
  announce('sections-changed');
  return data;
}

export async function updateSection(id, values) {
  const { error } = await supabase.from('sections').update(values).eq('id', id);
  if (error) throw error;
  announce('sections-changed');
}

// Its tasks stay in the project, with no section
export async function deleteSection(id) {
  const { error } = await supabase.from('sections').delete().eq('id', id);
  if (error) throw error;
  announce('sections-changed');
  announceTaskChange();
}
