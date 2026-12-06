#!/bin/sh
set -eu

export ELP_FIREBASE_AUTH_EMULATOR_PORT=9098
export ELP_FIREBASE_FIRESTORE_EMULATOR_PORT=8081
export ELP_FIREBASE_STORAGE_EMULATOR_PORT=9198
export ELP_FIREBASE_FUNCTIONS_EMULATOR_PORT=5002

./node_modules/.bin/firebase emulators:exec \
  --config firebase.emulator.json \
  --project demo-english-learning-player \
  --only auth,firestore,storage,functions \
  "ELP_RUN_FIREBASE_TEST=1 node --test test/firebase/*.test.cjs && ELP_RUN_FIREBASE_TEST=1 flutter test --no-pub --dart-define=ELP_FIREBASE_AUTH_EMULATOR_PORT=9098 --dart-define=ELP_FIREBASE_FIRESTORE_EMULATOR_PORT=8081 --dart-define=ELP_FIREBASE_STORAGE_EMULATOR_PORT=9198 --dart-define=ELP_FIREBASE_FUNCTIONS_EMULATOR_PORT=5002 test/features/sync/firebase_emulator_transport_test.dart --reporter expanded"

functions_env_file=firebase-functions/.env.local
functions_env_backup=$(mktemp)
if [ -f "$functions_env_file" ]; then
  cp "$functions_env_file" "$functions_env_backup"
  had_functions_env_file=1
else
  had_functions_env_file=0
fi
restore_functions_env() {
  if [ "$had_functions_env_file" -eq 1 ]; then
    cp "$functions_env_backup" "$functions_env_file"
  else
    rm -f "$functions_env_file"
  fi
  rm -f "$functions_env_backup"
}
trap restore_functions_env EXIT
trap 'exit 130' HUP INT TERM
python3 - "$functions_env_file" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
if path.exists():
    content = path.read_text()
    lines = content.splitlines()
    found = False
    for index, line in enumerate(lines):
        if line.startswith('ELP_ACCOUNT_SNAPSHOT_ENABLED='):
            lines[index] = 'ELP_ACCOUNT_SNAPSHOT_ENABLED=true'
            found = True
    if not found:
        lines.append('ELP_ACCOUNT_SNAPSHOT_ENABLED=true')
    path.write_text('\n'.join(lines) + '\n')
else:
    path.write_text('ELP_ACCOUNT_SNAPSHOT_ENABLED=true\n')
PY

./node_modules/.bin/firebase emulators:exec \
  --config firebase.emulator.json \
  --project demo-english-learning-player \
  --only auth,firestore,functions \
  "ELP_RUN_FIREBASE_TEST=1 ELP_RUN_CATALOG_PROJECTOR_TEST=1 node --test --test-name-pattern='Catalog projector trigger' test/firebase/sync_delta_trigger_emulator.test.cjs"
