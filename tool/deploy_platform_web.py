"""Build and deploy the signed-in ELP web app. Never copy a private edition into Hosting."""
import argparse
from hashlib import sha256
import json
from pathlib import Path

from deploy_debug_web import (
    REPO_ROOT, DEFAULT_PROJECT, FORBIDDEN_PUBLIC_NAMES, FORBIDDEN_PUBLIC_SUFFIXES,
    build_web, firebase_cmd, flutter_cmd, get_live_channel_version, get_web_sdk_config,
    replace_once, run_checked,
)


def pin_web(web):
    for file, literal, owner in [
        ('firebase_auth_bridge.js', "'./firebase_auth_bridge.js'", 'firebase_auth_bridge_bootstrap.js'),
        ('firebase_auth_bridge_bootstrap.js', 'src="firebase_auth_bridge_bootstrap.js"', 'index.html'),
        ('main.dart.js', '"mainJsPath":"main.dart.js"', 'flutter_bootstrap.js'),
        ('flutter_bootstrap.js', 'src="flutter_bootstrap.js"', 'index.html'),
    ]:
        digest = sha256((web / file).read_bytes()).hexdigest()[:20]
        replace_once(web / owner, literal, literal.replace(file, f'{file}?v={digest}'))


def validate(web):
    for p in web.rglob('*'):
        if not p.is_file():
            continue
        if ('edition' in p.relative_to(web).parts or p.suffix in FORBIDDEN_PUBLIC_SUFFIXES or
            p.name in FORBIDDEN_PUBLIC_NAMES and p != web / 'manifest.json'):
            raise ValueError('Forbidden private artifact in Hosting: ' + p.relative_to(web).as_posix())
    index = web / 'assets/assets/newsroom/current.json'
    if not index.is_file() or json.loads(index.read_bytes()) != []:
        raise ValueError('Public app must ship with an empty local edition asset')
    page = (web / 'index.html').read_text(encoding='utf-8')
    if '/__debug/login' in page or '/__debug/session' in page:
        raise ValueError('The official app must not include the Debug access gate.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--deploy', action='store_true',
                        help='Publish the already verified app to the existing official Hosting site')
    args = parser.parse_args()
    build = REPO_ROOT / 'build'
    web = build / 'platform-web'
    if not build.resolve().is_relative_to(REPO_ROOT.resolve()) or web.resolve() != web:
        raise ValueError('Unexpected platform build path')
    fb = firebase_cmd()
    if not args.deploy:
        sdk = get_web_sdk_config(fb, DEFAULT_PROJECT)
        build_web(flutter_cmd(), sdk, web)
        pin_web(web)
        validate(web)
        print('Verified public build', web)
        return

    validate(web)
    hosting = json.loads((REPO_ROOT / 'firebase.json').read_bytes())['hosting']
    hosting.pop('predeploy', None)
    hosting.update(site=DEFAULT_PROJECT, public=web.name)
    config = build / 'firebase.platform-web.json'
    config.write_text(json.dumps({'hosting': hosting}, indent=2), encoding='utf-8')
    before = get_live_channel_version(fb, DEFAULT_PROJECT)
    print('Previous live Hosting version:', before, flush=True)
    run_checked([fb, 'deploy', '--only', 'hosting', '--project', DEFAULT_PROJECT,
                 '--config', str(config), '--non-interactive'])
    after = get_live_channel_version(fb, DEFAULT_PROJECT)
    if not after:
        raise RuntimeError('Cannot verify live Hosting version after deployment')
    print('Current live Hosting version:', after)


if __name__ == '__main__':
    main()
