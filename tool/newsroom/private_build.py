"""Build a private Android snapshot without touching the source assets or cloud."""
import argparse
from pathlib import Path
import shutil
import subprocess
import os
from tempfile import mkdtemp
from contextlib import contextmanager


@contextmanager
def build_folder():
    # Gradle creates deep transform paths on Windows; the cleanup needs long paths.
    folder = Path(mkdtemp(prefix='elp-', dir=Path.home())).resolve()
    try:
        yield folder
    finally:
        if folder.parent != Path.home().resolve() or not folder.name.startswith('elp-'):
            raise RuntimeError('Unexpected staging folder')
        shutil.rmtree('\\\\?\\' + str(folder) if os.name == 'nt' else folder)


from daily import bundle

ROOT = Path(__file__).resolve().parents[2]


def stage(output, target):
    # Include checked-in build inputs and new Dart files only. No config secrets,
    # ignored downloads, working .env files, worker evidence or signing material.
    names = subprocess.check_output(
        ['git', 'ls-files', '-z', '--', 'android', 'lib', 'assets/fonts', 'assets/auth',
         'design/news/*.png', 'pubspec.yaml', 'pubspec.lock', '.metadata'], cwd=ROOT)
    paths = {ROOT / name for name in names.decode('utf-8').split('\0') if name}
    paths.update((ROOT/'lib').rglob('*.dart'))
    for path in paths:
        if not path.is_file() or path.is_symlink() or not path.resolve().is_relative_to(ROOT):
            continue
        if path.name in ('google-services.json', 'key.properties') or path.suffix in ('.jks', '.keystore'):
            continue
        dest = target / path.relative_to(ROOT)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, dest)
    media = target/'assets/newsroom'
    bundle(output, media)
    pubspec = target/'pubspec.yaml'
    source = pubspec.read_text(encoding='utf8')
    entry = '    - assets/newsroom/current.json'
    if source.count(entry) != 1:
        raise ValueError('Unexpected Flutter asset layout')
    variants = sorted((media/'edition').glob('*'))
    extra = ''.join('\n    - assets/newsroom/edition/'+folder.name+'/' for folder in variants)
    pubspec.write_text(source.replace(entry, entry+extra), encoding='utf8')


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--output', type=Path, required=True, help='Verified local releases directory')
    p.add_argument('--apk', type=Path, required=True)
    args = p.parse_args()
    if args.apk.exists() or args.apk.suffix != '.apk' or args.apk.resolve().is_relative_to(ROOT):
        p.error('Choose a new private APK path outside the checkout')
    flutter = shutil.which('flutter') or 'flutter'
    with build_folder() as target:
        stage(args.output, target)
        subprocess.run([flutter, 'pub', 'get', '--offline'], cwd=target, check=True)
        subprocess.run([flutter, 'build', 'apk', '--debug', '--no-pub'], cwd=target, check=True)
        shutil.copyfile(target/'build/app/outputs/flutter-apk/app-debug.apk', args.apk)
    print('Local only. Do not publish this snapshot.', args.apk)
