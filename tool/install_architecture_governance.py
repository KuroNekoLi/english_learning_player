#!/usr/bin/env python3
"""Owner-invoked, create-only installation of ELP governance.

Does not change CodePilot trust, deploy the gateway, or replace existing hooks.
Review the source/runner before running. Reapproval of changed pins is manual.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys


def sha(data):
    return hashlib.sha256(data).hexdigest()


def git(root, *args):
    return subprocess.check_output(['git', '-C', str(root), *args], text=True).strip()


def create_once(path, data, mode):
    if path.exists() or path.is_symlink():
        if path.is_symlink() or not path.is_file() or path.read_bytes() != data:
            raise ValueError(f'refusing to overwrite {path}')
        if path.stat().st_mode & 0o077:
            raise ValueError(f'non-private existing file {path}')
        return
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, mode)
    with os.fdopen(fd, 'wb') as out:
        out.write(data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--project-id', required=True)
    parser.add_argument('--owner-dir', default=str(Path.home() / '.codepilot-mcp'))
    parser.add_argument('--python', required=True)
    parser.add_argument('--dart', required=True)
    parser.add_argument('--graph-node')
    parser.add_argument('--graph-cli')
    parser.add_argument('--install-native-hook', action='store_true')
    args = parser.parse_args()
    root = Path.cwd().resolve()
    owner = Path(args.owner_dir).resolve(strict=True)
    if not re.fullmatch(r'p_[a-f0-9]{32}', args.project_id):
        raise ValueError('invalid project ID')
    if git(root, 'rev-parse', '--show-toplevel') != str(root):
        raise ValueError('run from ELP repository root')
    if not owner.is_dir() or owner.stat().st_uid != os.getuid() or owner.stat().st_mode & 0o077:
        raise ValueError('owner directory must be private')
    python = Path(args.python).resolve(strict=True)
    dart = Path(args.dart).resolve(strict=True)
    if not all(p.is_file() and os.access(p, os.X_OK) for p in (python, dart)):
        raise ValueError('invalid runtime executable')
    source = root / 'tool/architecture_commit_gate.py'
    runner_bytes = source.read_bytes()
    runner = owner / 'architecture-commit-gate.py'
    config = root / '.dart_tool/package_config.json'
    policy = dict(version=1, project_id=args.project_id, root=str(root),
                  python=str(python), dart=str(dart), runner=str(runner),
                  runner_sha256=sha(runner_bytes), package_config=str(config),
                  package_sha256=sha(config.read_bytes()))
    if bool(args.graph_node) != bool(args.graph_cli):
        raise ValueError('both graph-node and graph-cli are required together')
    if args.graph_node:
        node = Path(args.graph_node).resolve(strict=True)
        cli = Path(args.graph_cli).resolve(strict=True)
        policy['graph'] = dict(node=str(node), cli=str(cli), cli_sha256=sha(cli.read_bytes()))
    policy_path = owner / ('architecture-governance-' + args.project_id + '.json')
    q = shlex.quote
    hook = None
    hook_bytes = None
    if args.install_native_hook:
        p = subprocess.run(['git', '-C', str(root), 'config', '--get', 'core.hooksPath'],
                           capture_output=True, text=True)
        if p.returncode != 1:
            raise ValueError('custom hooksPath present; manual integration required')
        hooks = Path(git(root, 'rev-parse', '--absolute-git-dir')) / 'hooks'
        hooks.mkdir(exist_ok=True)
        hook = hooks / 'pre-commit'
        hook_bytes = (f"""#!/bin/sh
# ELP architecture governance (owner-installed; no staged script execution).
set -eu
cd {q(str(root))}
runner={q(str(runner))}
expected={q(policy['runner_sha256'])}
actual=$(/usr/bin/shasum -a 256 "$runner")
test "${{actual%% *}}" = "$expected" || {{ echo 'ELP governance runner changed' >&2; exit 2; }}
head=$(git rev-parse HEAD)
tree=$(git write-tree)
exec {q(str(python))} -I -B "$runner" --repo {q(str(root))} --head "$head" --tree "$tree" --dart {q(str(dart))} --package-config {q(str(config))} --package-sha256 {q(policy['package_sha256'])}
""").encode()
        if hook.exists() or hook.is_symlink():
            if hook.is_symlink() or not hook.is_file() or hook.read_bytes() != hook_bytes:
                raise ValueError('existing pre-commit hook; manual integration required')
    # Do not overwrite a different owner policy or runner.
    policy_bytes = (json.dumps(policy, ensure_ascii=False, indent=2) + '\n').encode()
    for path, data in ((runner, runner_bytes), (policy_path, policy_bytes)):
        if path.exists() or path.is_symlink():
            if path.is_symlink() or not path.is_file() or path.read_bytes() != data or path.stat().st_mode & 0o077:
                raise ValueError(f'refusing to replace {path}')
    create_once(runner, runner_bytes, 0o600)
    create_once(policy_path, policy_bytes, 0o600)
    if hook is not None and hook_bytes is not None:
        create_once(hook, hook_bytes, 0o700)
    print(json.dumps(dict(status='INSTALLED', policy=str(policy_path),
                          runner_sha256=policy['runner_sha256'],
                          native_hook=str(hook) if hook else None,
                          gateway='requires Phase 7 runtime deployment'), ensure_ascii=False))


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as exc:
        print(f'BLOCKED: {exc}', file=sys.stderr)
        sys.exit(2)
