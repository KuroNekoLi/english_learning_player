#!/usr/bin/env python3
"""ELP architecture ratchet: compare existing AST inventories, no new dependencies."""
import argparse
from collections import Counter, defaultdict
from itertools import combinations
import json
from pathlib import Path
import re
import subprocess
import sys

from architecture_health import git, layer, module, scc, source_digest

HISTORY = Path('docs/agent/architecture-health/baseline.json')
SCOPE = 'lib/**/*.dart excluding *.g.dart and *.freezed.dart; syntax-only; all conditional alternatives'
THRESHOLDS = {'class_span': 300, 'class_methods': 25, 'method_span': 80,
              'decision_score': 15, 'exact_clone_tokens': 60, 'shape_clone_tokens': 80,
              'normalized_fragment_tokens': 100, 'normalized_fragment_min_coverage': .5,
              'normalized_fragment_stride': 4}
ROOTS = {'lib/main.dart', 'lib/main_native.dart', 'lib/main_web.dart'}
SDK = ('package:cloud_firestore/', 'package:firebase_storage/', 'package:drift/',
       'package:sqlite3/', 'package:just_audio/')
CONCRETE_INFRASTRUCTURE = {
    'lib/core/db/local_database.dart',
    'lib/core/db/account_database_service.dart',
    'lib/core/db/web_account_database_service.dart',
    'lib/core/firebase/firebase_http.dart',
    'lib/core/firebase/firebase_http_native.dart',
    'lib/core/firebase/firebase_http_web.dart',
}
POLICY_VERSION = 1


class Incomparable(ValueError):
    pass


def edge_key(e):
    return (e['source'], e['target'], e['kind'], e['conditional'])


def layer_key(e):
    return (e['rule'], e['file'], e['target'], e['conditional'])


def symbol_key(m):
    return (m['file'], m.get('class') or '', m['name'])


def cycle_edges(snapshot):
    """Compute SCCs again from all edges; a new cycle can use old imports."""
    graph = defaultdict(set)
    for e in snapshot['internal_edges']:
        graph[e['source']].add(e['target'])
        graph[e['target']]
    groups = scc(graph)
    membership = {f: i for i, group in enumerate(groups) for f in group}
    edges = {edge_key(e): e for e in snapshot['internal_edges']
             if e['source'] in membership and
             membership[e['source']] == membership.get(e['target'])}
    return groups, edges


def validate(snapshot, label):
    def bad(reason):
        raise Incomparable(f'{label}: {reason}')
    if not isinstance(snapshot, dict) or type(snapshot.get('schema')) is not int or snapshot['schema'] != 1:
        bad('unsupported snapshot schema')
    if snapshot.get('scope') != SCOPE or snapshot.get('thresholds') != THRESHOLDS:
        bad('scope or thresholds differ from Phase 3 contract')
    for field, pattern in [('head', r'[0-9a-f]{40}'), ('source_sha256', r'[0-9a-f]{64}')]:
        if not isinstance(snapshot.get(field), str) or not re.fullmatch(pattern, snapshot[field]):
            bad(f'invalid {field}')
    for field in ('parse_errors', 'unresolved_local_imports', 'internal_edges', 'cycles',
                  'layer_candidates', 'classes', 'methods', 'modules', 'module_edges',
                  'exact_clones', 'structural_clone_groups', 'normalized_fragments',
                  'working_tree_source_changes'):
        if not isinstance(snapshot.get(field), list):
            bad(f'missing or invalid {field}')
    if not isinstance(snapshot.get('branch'), str):
        bad('invalid branch')
    if snapshot['parse_errors'] or snapshot['unresolved_local_imports']:
        bad('parse diagnostics or unresolved local imports; scan incomplete')
    counts = snapshot.get('counts')
    if not isinstance(counts, dict) or type(counts.get('files')) is not int or counts['files'] < 1:
        bad('invalid/empty source inventory')
    for key, field in {'internal_directives': 'internal_edges', 'scc': 'cycles',
                       'layer_candidates': 'layer_candidates', 'classes': 'classes',
                       'methods': 'methods', 'clone_pairs': 'exact_clones',
                       'shape_groups': 'structural_clone_groups',
                       'normalized_fragment_pairs': 'normalized_fragments'}.items():
        if counts.get(key) != len(snapshot[field]):
            bad(f'inconsistent count {key}')
    groups, edges = cycle_edges(snapshot)
    recorded_groups = sorted(sorted(g['files']) for g in snapshot['cycles'])
    recorded_edges = {edge_key(e) for g in snapshot['cycles'] for e in g['edges']}
    if groups != recorded_groups or set(edges) != recorded_edges:
        bad('cycle inventory inconsistent with internal edges')
    if counts.get('unique_edges') != len({(e['source'], e['target']) for e in snapshot['internal_edges']}):
        bad('inconsistent unique edge count')
    expected_cross = Counter((module(e['source']), module(e['target']))
                             for e in snapshot['internal_edges']
                             if module(e['source']) != module(e['target']))
    actual_cross = {(m['source'], m['target']): m['count'] for m in snapshot['module_edges']}
    if actual_cross != expected_cross or len(actual_cross) != len(snapshot['module_edges']):
        bad('inconsistent module edge counts')
    return snapshot


def hard_layer(e):
    """Only enforce high-confidence import boundaries; ambiguous candidates warn."""
    r, f, target, _ = layer_key(e)
    if r == 'core_to_feature' or r == 'domain_platform_ui_sdk':
        return True
    if r == 'view_infrastructure_sdk':
        return f not in ROOTS and target.startswith(SDK)
    if r == 'domain_outward_layer' and layer(target) in ('view', 'view_model', 'composition'):
        return True
    if r == 'view_infrastructure_import' and target in CONCRETE_INFRASTRUCTURE:
        return f not in ROOTS
    # Concrete implementation dependency, not merely the abstract repository
    # interface or a DTO. Naming/path heuristic intentionally conservative.
    concrete = '/data/' in target and re.search(r'/sqlite_[^/]+_repository\.dart$', target)
    if concrete and r in ('domain_outward_layer', 'view_infrastructure_import',
                           'repository_dependency_same_feature', 'repository_dependency_cross_feature'):
        return f not in ROOTS
    return False


def compare(before, after):
    blockers, warnings, removed = [], [], []
    def add(dest, code, **details):
        dest.append(dict(code=code, **details))

    old_groups, old_edges = cycle_edges(before)
    new_groups, new_edges = cycle_edges(after)
    for key in sorted(new_edges.keys() - old_edges.keys()):
        add(blockers, 'NEW_CYCLIC_EDGE', edge=new_edges[key])
    for key in sorted(old_edges.keys() - new_edges.keys()):
        add(removed, 'REMOVED_CYCLIC_EDGE', edge=old_edges[key])

    old_layers = Counter(map(layer_key, before['layer_candidates']))
    new_layers = Counter(map(layer_key, after['layer_candidates']))
    for key, count in sorted((new_layers - old_layers).items()):
        e = next(e for e in after['layer_candidates'] if layer_key(e) == key)
        # Duplicate copies of an identical pre-existing import are a warning,
        # not a newly introduced architecture boundary.
        blocking = key not in old_layers and hard_layer(e)
        add(blockers if blocking else warnings,
            'NEW_LAYER_BOUNDARY' if blocking else 'LAYER_REVIEW',
            candidate=e, added_count=count)
    for key, count in sorted((old_layers - new_layers).items()):
        add(removed, 'REMOVED_LAYER_CANDIDATE', identity=key, count=count)

    def module_counts(s):
        return {(m['source'], m['target']): m['count'] for m in s['module_edges']}
    old_modules, new_modules = module_counts(before), module_counts(after)
    for key, n in sorted(new_modules.items()):
        prior = old_modules.get(key, 0)
        if n > prior:
            add(warnings, 'COUPLING_GROWTH', source=key[0], target=key[1],
                before=prior, after=n, new_direction=prior == 0)
    for key, n in sorted(old_modules.items()):
        if new_modules.get(key, 0) < n:
            add(removed, 'COUPLING_REDUCTION', source=key[0], target=key[1],
                before=n, after=new_modules.get(key, 0))

    def metrics(field, key, rules):
        old, new = defaultdict(list), defaultdict(list)
        for m in before[field]:
            old[key(m)].append(m)
        for m in after[field]:
            new[key(m)].append(m)
        for ident, current in sorted(new.items()):
            prior = old.get(ident, [])
            if len(current) > 1 or len(prior) > 1:
                # Never overwrite same-name nested/getter/setter declarations.
                # No line-based identity: if metrics differ, require human review.
                signature = lambda rows: sorted(tuple(m[k] for k, _, _ in rules) for m in rows)
                if signature(current) != signature(prior):
                    add(warnings, 'AMBIGUOUS_SYMBOL_REVIEW', identity=ident,
                        before=prior, after=current)
                continue
            m = current[0]
            p = prior[0] if prior else None
            changes = {}
            for metric, threshold, any_growth in rules:
                v = m[metric]
                if p is None:
                    if v >= threshold:
                        changes[metric] = {'before': None, 'after': v, 'threshold': threshold}
                elif v > p[metric] and (any_growth or v >= threshold):
                    changes[metric] = {'before': p[metric], 'after': v, 'threshold': threshold}
            if changes:
                add(warnings, 'CLASS_GROWTH' if field == 'classes' else 'METHOD_GROWTH',
                    identity=ident, line=m['line'], changes=changes)
    metrics('classes', lambda m: (m['file'], m['name']),
            [('span', THRESHOLDS['class_span'], False),
             ('methods', THRESHOLDS['class_methods'], False),
             ('max_complexity', THRESHOLDS['decision_score'], True)])
    metrics('methods', symbol_key, [('span', THRESHOLDS['method_span'], False),
                                   ('complexity', THRESHOLDS['decision_score'], True)])

    def clone_pairs(s):
        result = defaultdict(list)
        for field, score in [('exact_clones', 'exact_shared_tokens'),
                             ('normalized_fragments', 'normalized_shared_tokens')]:
            for row in s[field]:
                key = (field, *sorted([symbol_key(row['a']), symbol_key(row['b'])]))
                result[key].append(row[score])
        for group in s['structural_clone_groups']:
            for a, b in combinations(group, 2):
                key = ('structural_clone_groups', *sorted([symbol_key(a), symbol_key(b)]))
                result[key].append(min(a['token_count'], b['token_count']))
        return {k: sorted(v, reverse=True) for k, v in result.items()}

    old_clones, new_clones = clone_pairs(before), clone_pairs(after)
    for key, scores in sorted(new_clones.items()):
        prior = old_clones.get(key, [])
        if len(scores) > len(prior) or any(a > b for a, b in zip(scores, prior)):
            add(warnings, 'CLONE_REVIEW', kind=key[0], endpoints=key[1:],
                before=prior, after=scores)
    for key, scores in sorted(old_clones.items()):
        if len(new_clones.get(key, [])) < len(scores):
            add(removed, 'CLONE_CANDIDATE_REMOVED', kind=key[0], endpoints=key[1:])

    return dict(blockers=blockers, warnings=warnings, removed=removed,
                before_scc=old_groups, after_scc=new_groups,
                count_delta={k: after['counts'][k] - v for k, v in before['counts'].items()
                             if k in after['counts'] and type(v) is int})


def load(path, label):
    return validate(json.loads(Path(path).read_text(encoding='utf-8')), label)


def fresh_scan():
    data = subprocess.check_output([sys.executable, 'tool/architecture_health.py'], text=True, encoding='utf-8')
    return validate(json.loads(data), 'after')


def identity(snapshot):
    return {k: snapshot.get(k) for k in ('head', 'branch', 'source_sha256',
                                         'working_tree_source_changes')}


def run(args):
    before = load(args.before, 'before')
    historical = load(args.history, 'historical')
    after = load(args.after, 'after') if args.after else fresh_scan()
    if not args.offline:
        if (after['source_sha256'] != source_digest() or after['head'] != git('rev-parse', 'HEAD')
                or after['branch'] != git('branch', '--show-current')):
            raise Incomparable('after does not match current source/HEAD; refresh snapshot')
    local = compare(before, after)
    trend = compare(historical, after)
    status = 'FAIL' if local['blockers'] else 'PASS_WITH_WARNINGS' if local['warnings'] else 'PASS'
    return dict(policy_version=POLICY_VERSION, status=status,
                mode='offline_snapshot_comparison' if args.offline else 'current_worktree',
                before=identity(before), after=identity(after), historical=identity(historical),
                task_delta=local, historical_delta=trend,
                notes=['Historical delta is trend only; task-local regressions determine exit status.',
                       'Static import policy and heuristic metrics only; runtime and direct calls need review.',
                       'Before provenance and concurrent task attribution must be verified by the Agent.'])


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--before', required=True, help='Task-local pre-edit snapshot')
    ap.add_argument('--after', help='Existing after snapshot; default: scan current source')
    ap.add_argument('--history', default=str(HISTORY), help='Immutable historical baseline (trend)')
    ap.add_argument('--offline', action='store_true', help='Compare saved snapshots; no live freshness claim')
    ap.add_argument('--json-output', help='Create a new JSON report (never overwrite existing files)')
    ap.add_argument('--json', action='store_true', help='Print full JSON instead of a short summary')
    args = ap.parse_args(argv)
    if args.offline and not args.after:
        ap.error('--offline requires --after')
    try:
        report = run(args)
        code = 1 if report['status'] == 'FAIL' else 0
    except (OSError, ValueError, TypeError, KeyError, AttributeError, IndexError,
            subprocess.SubprocessError, RecursionError) as exc:
        report = dict(policy_version=POLICY_VERSION, status='BLOCKED', error=str(exc))
        code = 2
    try:
        if args.json_output:
            with Path(args.json_output).open('x') as out:
                json.dump(report, out, ensure_ascii=False, indent=2)
                out.write('\n')
    except OSError as exc:
        report = dict(policy_version=POLICY_VERSION, status='BLOCKED', error=str(exc))
        code = 2
    if args.json:
        print(json.dumps(report, ensure_ascii=False, indent=2))
    else:
        print('Architecture Gate:', report['status'])
        if 'error' in report:
            print(report['error'])
        else:
            d = report['task_delta']
            print(f"Mode: {report['mode']}; blockers={len(d['blockers'])}, warnings={len(d['warnings'])}, removed={len(d['removed'])}")
            findings = d['blockers'] + d['warnings']
            for finding in findings[:20]:
                print(json.dumps(finding, ensure_ascii=False, separators=(',', ':')))
            if len(findings) > 20:
                print(f'... {len(findings)-20} more findings; use --json-output or --json')
            h = report['historical_delta']
            print(f"Historical trend: blockers={len(h['blockers'])}, warnings={len(h['warnings'])}; not task gate")
    return code


if __name__ == '__main__':
    sys.exit(main())
