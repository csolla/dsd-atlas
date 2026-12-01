#!/usr/bin/env python3
"""Turn one Asana portfolio into Atlas import SQL (31_portfolios.sql).

Reads the portfolio straight from Asana (token in ~/.asana_token, as
asana_fetch.py): its name, owner, members, privacy, its columns (custom
fields) and its items with their values. Run it after the portfolio's
projects are imported: an item whose project (or child portfolio) isn't in
Atlas yet is skipped, and running the file again later adds it. IDs come
from the Asana gids, as in asana_import.py, so nothing is added twice.

Usage:
  python3 tools/asana_portfolio.py PORTFOLIO_GID --out FILE.sql [--name "New name"]
"""
import argparse
import json
import os
import sys

sys.path.insert(0, os.path.dirname(__file__))
from asana_fetch import get, get_all  # noqa: E402
from asana_import import uid, q, person, field_type, field_settings, field_value  # noqa: E402

FIELD_OPTS = ','.join([
    'custom_fields.gid', 'custom_fields.name', 'custom_fields.resource_subtype', 'custom_fields.display_value',
    'custom_fields.number_value', 'custom_fields.text_value', 'custom_fields.enum_value.name',
    'custom_fields.multi_enum_values.name', 'custom_fields.date_value.date', 'custom_fields.people_value.email',
    'custom_fields.currency_code'])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('gid')
    ap.add_argument('--out', required=True)
    ap.add_argument('--name', help='a new name for it in Atlas')
    a = ap.parse_args()

    p = get(f'/portfolios/{a.gid}', {'opt_fields': ','.join([
        'name', 'owner.email', 'members.email', 'public', 'permalink_url',
        'custom_field_settings.custom_field.gid', 'custom_field_settings.custom_field.name',
        'custom_field_settings.custom_field.resource_subtype', 'custom_field_settings.custom_field.currency_code',
        'custom_field_settings.custom_field.enum_options.name', 'custom_field_settings.custom_field.enum_options.color',
        'custom_field_settings.custom_field.enum_options.enabled'])})['data']
    items = get_all(f'/portfolios/{a.gid}/items', {'opt_fields': 'name,resource_type,' + FIELD_OPTS})

    pid = uid('portfolio', a.gid)
    owner = (p.get('owner') or {}).get('email')
    out = [f"-- Asana portfolio {p['name']} ({len(items)} items)", 'begin;',
           "insert into public.portfolios (id, name, owner_id, private, asana_url, created_by)\n"
           f"values ({q(pid)}, {q(a.name or p['name'])}, {person(owner)}, {str(not p.get('public', True)).lower()}, "
           f"{q(p.get('permalink_url') or f'https://app.asana.com/0/portfolio/{a.gid}')}, {person(owner)})\n"
           "on conflict (id) do nothing;"]
    for m in p.get('members', []):
        if m.get('email'):
            out.append("insert into public.portfolio_members (portfolio_id, person_id)\n"
                       f"select {q(pid)}, {person(m['email'])} where {person(m['email'])} is not null on conflict do nothing;")

    fields = {}
    for i, s in enumerate(p.get('custom_field_settings', []), 1):
        cf = s['custom_field']
        ftype = field_type(cf)
        if not ftype:
            continue
        cf['enum_options'] = [o for o in cf.get('enum_options', []) if o.get('enabled', True)]
        fid = uid('pfield', f"{a.gid}:{cf['gid']}")
        fields[cf['gid']] = (fid, ftype, cf)
        out.append("insert into public.portfolio_fields (id, portfolio_id, name, type, settings, position)\n"
                   f"values ({q(fid)}, {q(pid)}, {q(cf['name'].strip())}, {q(ftype)}, "
                   f"{q(json.dumps(field_settings(cf, ftype), ensure_ascii=False))}::jsonb, {i * 1000}) on conflict (id) do nothing;")

    for i, it in enumerate(items, 1):
        iid = uid('pitem', f"{a.gid}:{it['gid']}")
        if it['resource_type'] == 'project':
            target, col, table = uid('project', it['gid']), 'campaign_id', 'campaigns'
        elif it['resource_type'] == 'portfolio':
            target, col, table = uid('portfolio', it['gid']), 'child_portfolio_id', 'portfolios'
        else:
            continue
        out.append(f"-- {it['name']}\n"
                   f"insert into public.portfolio_items (id, portfolio_id, {col}, position)\n"
                   f"select {q(iid)}, {q(pid)}, {q(target)}, {i * 1000} "
                   f"where exists (select 1 from public.{table} where id = {q(target)}) on conflict (id) do nothing;")
        for c in it.get('custom_fields', []):
            if c['gid'] not in fields:
                continue
            fid, ftype, cf = fields[c['gid']]
            value = field_value(c, ftype, cf)
            if value:
                out.append("insert into public.portfolio_field_values (item_id, field_id, value)\n"
                           f"select {q(iid)}, {q(fid)}, {value} where {value} is not null "
                           f"and exists (select 1 from public.portfolio_items where id = {q(iid)}) on conflict do nothing;")

    out += ['commit;', '', '-- Check: what arrived in Atlas',
            f"select p.name, (select count(*) from public.portfolio_items where portfolio_id = p.id) as items, {len(items)} as items_in_asana,\n"
            f"  (select count(*) from public.portfolio_fields where portfolio_id = p.id) as columns\n"
            f"from public.portfolios p where p.id = {q(pid)};", '']
    with open(a.out, 'w') as f:
        f.write('\n'.join(out))
    print(f"Wrote {a.out}: {p['name']}, {len(items)} items, {len(fields)} columns")


if __name__ == '__main__':
    main()
