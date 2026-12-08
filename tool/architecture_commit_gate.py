#!/usr/bin/env python3
"""Read-only parent-to-staged-tree architecture verification for ELP.

Uses the reviewed Phase 5 scanner from an explicit immutable Git commit.
No checkout, hooks, package installation, cloud calls or staged code execution.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.parse import urljoin

PIN = 'a4ad6f494e9ce9e8bf49cf2be4cae8db40b63b12'
TOOLS = {
    'tool/architecture_health.py': '4fc0e0b0e932e6a3a4d024fdb58f8c3ecd9d63d05858458bb6fc27e2a3f6f921',
    'tool/architecture_health_ast.dart': '392c67be525990cbad641f0a8a51b98845c8845b7bd98c0486d075f34fdb25f0',
    'tool/architecture_gate.py': 'b6b3da7204087909133925210d08adcde54f814168ee4c5d795bfcaa3411261a',
}
OID = re.compile(r'^[0-9a-f]{40}$')
ENV = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
ENV.update(GIT_TERMINAL_PROMPT='0', GIT_OPTIONAL_LOCKS='0',
           GIT_NO_LAZY_FETCH='1', GIT_CONFIG_NOSYSTEM='1',
           PYTHONDONTWRITEBYTECODE='1', PYTHONNOUSERSITE='1')


def git(root, *args, data=None):
    return subprocess.check_output(
        ['git', '-c', 'core.fsmonitor=false', '-c', 'core.hooksPath=/dev/null',
         '-C', str(root), *args], input=data, env=ENV, timeout=20,
        stderr=subprocess.PIPE)


def oid(value):
    if not OID.fullmatch(value):
        raise ValueError('invalid object id')
    return value


def tree(root, ref):
    return oid(git(root, 'rev-parse', '--verify', ref + '^{tree}').decode().strip())


def dart_files(root, ref):
    result = {}
    for row in git(root, 'ls-tree', '-r', '-z', ref, '--', 'lib').split(b'\0'):
        if not row:
            continue
        meta, raw = row.split(b'\t', 1)
        mode, typ, digest = meta.decode().split()
        path = raw.decode('utf-8')
        if mode not in ('100644', '100755') or typ != 'blob':
            raise ValueError('non-regular lib tree entry')
        if not path.endswith('.dart') or path.endswith(('.g.dart', '.freezed.dart')):
            continue
        if (mode not in ('100644', '100755') or typ != 'blob'
                or any(x in ('', '.', '..', '.git') for x in path.split('/'))
                or not path.startswith('lib/') or '\\' in path):
            raise ValueError('unsafe Dart tree entry')
        result[path] = oid(digest)
    if not result or len(result) > 10000:
        raise ValueError('empty or oversized Dart inventory')
    return result


def scan(repo, mapping, temp, config, config_bytes, dart, tools):
    temp.mkdir()
    git(temp, 'init', '-q')
    git(temp, '-c', 'user.name=ELP Audit', '-c', 'user.email=audit@example.invalid',
        '-c', 'commit.gpgsign=false', 'commit', '--allow-empty', '-qm',
        'test: 建立架構稽核隔離快照')
    # Only regular files from the immutable tree are materialized; no checkout
    # filters, symlinks, repository config, hooks or staged executable scripts.
    for path, digest in mapping.items():
        dest = temp / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(git(repo, 'cat-file', 'blob', digest))
    for path, content in tools.items():
        dest = temp / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(content)
    (temp / '.dart_tool').mkdir()
    package_config = json.loads(config_bytes)
    for package in package_config['packages']:
        package['rootUri'] = urljoin(config.as_uri(), package['rootUri'])
        if package['name'] == 'english_learning_player':
            package['rootUri'] = temp.as_uri() + '/'
    (temp / '.dart_tool/package_config.json').write_text(json.dumps(package_config))
    env = dict(ENV, PATH=str(dart.parent) + os.pathsep + ENV.get('PATH', ''))
    raw = subprocess.check_output(
        [sys.executable, '-I', '-X', 'utf8', 'tool/architecture_health.py'],
        cwd=temp, env=env, timeout=55, stderr=subprocess.PIPE)
    output = temp.parent / (temp.name + '.json')
    output.write_bytes(raw)
    return output, json.loads(raw)['source_sha256']


def run(args):
    repo = Path(args.repo).resolve(strict=True)
    head = oid(args.head)
    target = oid(args.tree)
    if Path(git(repo, 'rev-parse', '--show-toplevel').decode('utf-8').strip()).resolve(strict=True) != repo:
        raise ValueError('repository mismatch')
    if git(repo, 'rev-parse', 'HEAD').decode().strip() != head:
        raise ValueError('HEAD changed')
    before_tree = tree(repo, head)
    if tree(repo, target) != target:
        raise ValueError('not a tree')
    old, new = dart_files(repo, before_tree), dart_files(repo, target)
    result = dict(policy_version=1, head=head, tree=target,
                  parent_tree=before_tree, scanner_commit=PIN,
                  source_scope='tracked non-generated lib Dart blobs',
                  changed_files=sorted(k for k in old.keys() | new.keys()
                                       if old.get(k) != new.get(k)))
    if old == new:
        return dict(result, status='SKIPPED_NO_DART_CHANGE', blockers=[], warnings=[])
    config = Path(args.package_config).resolve(strict=True)
    config_bytes = config.read_bytes()
    if hashlib.sha256(config_bytes).hexdigest() != args.package_sha256:
        raise ValueError('package config changed; owner review required')
    dart = Path(args.dart).resolve(strict=True)
    if not dart.is_file() or not os.access(dart, os.X_OK):
        raise ValueError('Dart unavailable')
    tools = {}
    # The scanner must be present locally; shallow clones may need an explicit fetch of PIN.
    for path, digest in TOOLS.items():
        content = git(repo, 'show', PIN + ':' + path)
        if hashlib.sha256(content).hexdigest() != digest:
            raise ValueError('reviewed scanner integrity mismatch')
        tools[path] = content
    with tempfile.TemporaryDirectory(prefix='elp-commit-audit-') as scratch:
        temp = Path(scratch)
        before, old_digest = scan(repo, old, temp / 'before', config, config_bytes, dart, tools)
        after, new_digest = scan(repo, new, temp / 'after', config, config_bytes, dart, tools)
        # The reviewed comparator imports its sibling scanner. Isolated mode
        # deliberately adds only that trusted temporary tool directory.
        code = ('import sys,runpy;sys.path.insert(0,sys.argv.pop(1));'
                'sys.argv.pop(0);runpy.run_path(sys.argv[0],run_name="__main__")')
        runner = temp / 'after/tool/architecture_gate.py'
        cmd = [sys.executable, '-I', '-X', 'utf8', '-c', code, str(runner.parent), str(runner),
               '--before', str(before), '--after', str(after), '--history',
               str(before), '--offline', '--json']
        p = subprocess.run(cmd, cwd=temp / 'after', env=ENV,
                           capture_output=True, timeout=20)
        report = json.loads(p.stdout)
        status = report['status']
        if (status, p.returncode) not in [('PASS', 0), ('PASS_WITH_WARNINGS', 0), ('FAIL', 1)]:
            raise ValueError('architecture comparison incomplete')
        delta = report['task_delta']
        if git(repo, 'rev-parse', 'HEAD').decode().strip() != head:
            raise ValueError('HEAD changed during verification')
        return dict(result, status=status, before_source_sha256=old_digest,
                    after_source_sha256=new_digest, blockers=delta['blockers'],
                    warnings=delta['warnings'], removed=delta['removed'])


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ('repo', 'head', 'tree', 'dart', 'package-config', 'package-sha256'):
        p.add_argument('--' + name, required=True)
    args = p.parse_args()
    try:
        report = run(args)
        code = 1 if report['status'] == 'FAIL' else 0
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as e:
        report = dict(status='BLOCKED', reason=str(e)[:500])
        code = 2
    print(json.dumps(report, ensure_ascii=True))
    return code


if __name__ == '__main__':
    sys.exit(main())
