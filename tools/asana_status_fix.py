#!/usr/bin/env python3
"""Set imported projects' status from Asana (complete -> Done, on hold -> On
hold). Imports before 1 Dec 2026 made every project In progress. Only
projects still In progress are changed, so a status set in Atlas stays.

Usage: python3 tools/asana_status_fix.py --out FILE.sql GID [GID ...]
"""
import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
from asana_fetch import get  # noqa: E402
from asana_import import uid, q, project_status  # noqa: E402

ap = argparse.ArgumentParser()
ap.add_argument('--out', required=True)
ap.add_argument('gids', nargs='+')
a = ap.parse_args()
out, counts = ['begin;'], {}
for gid in a.gids:
    p = get(f'/projects/{gid}', {'opt_fields': 'name,completed,current_status_update.status_type'})['data']
    status = project_status(p)
    counts[status] = counts.get(status, 0) + 1
    if status != 'in_progress':
        out.append(f"update public.campaigns set status = {q(status)} where id = {q(uid('project', gid))} "
                   f"and status = 'in_progress';  -- {p['name']}")
out += ['commit;', '', "select status, count(*) from public.campaigns where id in ("
        + ', '.join(q(uid('project', g)) for g in a.gids) + ') group by status order by status;', '']
open(a.out, 'w').write('\n'.join(out))
print(f'{len(a.gids)} projects: {counts}')
