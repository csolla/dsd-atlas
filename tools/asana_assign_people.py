#!/usr/bin/env python3
"""Give people who joined Atlas after their projects were moved what was
theirs in Asana: their assigned tasks, and the projects they own.

The import leaves a task unassigned (with an "Asana assignee: Name" note at
the top of its description) and a project without an owner when that person
wasn't in Atlas yet. Once they have signed in, run this with their work
emails: it asks Asana for every task assigned to them and every project they
own, and writes SQL that, for whatever of that is already in Atlas:

- assigns them each task that is still unassigned in Atlas (a task someone
  has since given to another person keeps that person), and drops the note;
- adds them to Who can see it on any private project those tasks are in;
- makes them the owner of each project that still has no owner.

It runs quietly (atlas.importing): no notifications, no rules. Safe to run
more than once. IDs come from the Asana gids, as in asana_import.py.
Token in ~/.asana_token, as asana_fetch.py (never printed).

Usage:
  python3 tools/asana_assign_people.py EMAIL [EMAIL ...] --out FILE.sql
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
from asana_fetch import get, get_all  # noqa: E402
from asana_import import uid, q, person  # noqa: E402

WORKSPACE_NAME = 'Digital Smile Design'


def workspace():
    me = get('/users/me', {'opt_fields': 'workspaces.gid,workspaces.name'})['data']
    for w in me['workspaces']:
        if w['name'] == WORKSPACE_NAME:
            return w['gid']
    raise SystemExit(f'No Asana workspace called {WORKSPACE_NAME}')


def owned_projects(ws, emails):
    """{email: [project gid, ...]} for every project (archived too) they own."""
    found = {e: [] for e in emails}
    for archived in ('false', 'true'):
        for p in get_all('/projects', {'workspace': ws, 'archived': archived, 'opt_fields': 'owner.email'}):
            email = ((p.get('owner') or {}).get('email') or '').lower()
            if email in found:
                found[email].append(p['gid'])
    return found


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('emails', nargs='+')
    ap.add_argument('--out', required=True)
    a = ap.parse_args()
    emails = [e.strip().lower() for e in a.emails]

    ws = workspace()
    owned = owned_projects(ws, emails)
    out = ['-- Give people what was theirs in Asana: assigned tasks and owned projects',
           '-- (only what is in Atlas and still unassigned / without an owner there)',
           'begin;', "set local atlas.importing = 'on';", '']
    checks = []
    for n, email in enumerate(emails, 1):
        user = get(f'/users/{email}', {'opt_fields': 'name,email'})['data']
        name = user.get('name') or email
        tasks = get_all('/tasks', {'assignee': user['gid'], 'workspace': ws, 'opt_fields': 'gid'})
        who = person(email)
        table = f'tasks_{n}'
        print(f'{name}: {len(tasks)} tasks assigned and {len(owned[email])} projects owned in Asana')

        out.append(f'-- {name} <{email}>: {len(tasks)} tasks, {len(owned[email])} projects in Asana')
        out.append(f'create temp table {table} (id uuid primary key) on commit drop;')
        if tasks:
            out.append(f'insert into {table} (id) values\n'
                       + ',\n'.join(f"({q(uid('task', t['gid']))}::uuid)" for t in tasks)
                       + '\non conflict do nothing;')
        out.append(
            "insert into public.campaign_access (campaign_id, person_id)\n"
            f"select distinct t.campaign_id, {who}\n"
            f"from public.tasks t join {table} r on r.id = t.id join public.campaigns c on c.id = t.campaign_id\n"
            f"where c.private and t.assignee_id is null and {who} is not null\n"
            f"  and not exists (select 1 from public.campaign_access x where x.campaign_id = t.campaign_id and x.person_id = {who});")
        note = q('^Asana assignee: ' + name.replace('\\', '\\\\').replace('.', '\\.') + r'(\n\n)?')
        out.append(
            "update public.tasks t\n"
            f"set assignee_id = {who},\n"
            f"    description = nullif(regexp_replace(t.description, {note}, ''), '')\n"
            f"from {table} r where r.id = t.id and t.assignee_id is null and {who} is not null;")
        if owned[email]:
            out.append(
                f"update public.campaigns set owner_id = {who}\n"
                f"where owner_id is null and {who} is not null and personal_of is null and id in ("
                + ', '.join(q(uid('project', g)) for g in owned[email]) + ');')
        out.append('')
        checks.append(
            f"select {q(name)} as person,\n"
            f"  (select count(*) from public.people where lower(email) = {q(email)} and active and role <> 'director') as found_in_atlas,\n"
            f"  (select count(*) from public.tasks t join {table} r on r.id = t.id) as their_tasks_in_atlas,\n"
            f"  (select count(*) from public.tasks t join {table} r on r.id = t.id where t.assignee_id = {who}) as assigned_to_them,\n"
            f"  (select count(*) from public.campaigns where owner_id = {who} and id in ("
            + (', '.join(q(uid('project', g)) for g in owned[email]) or 'null') + ")) as projects_they_own")

    out += ['-- Check: found_in_atlas should be 1 for each person',
            '\nunion all\n'.join(checks) + ';', '', 'commit;', '']
    with open(a.out, 'w') as f:
        f.write('\n'.join(out))
    size = os.path.getsize(a.out)
    print(f'Wrote {a.out} ({size // 1024} KB)' + ('  -- over 300 KB: run fewer people at a time' if size > 300_000 else ''))


if __name__ == '__main__':
    main()
