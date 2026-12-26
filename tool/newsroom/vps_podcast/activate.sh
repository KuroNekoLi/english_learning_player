#!/bin/bash
# Run as root from a verified, immutable /opt/elp-podcast/releases/<sha256> tree.
set -euo pipefail
release=$(realpath "$(dirname "$0")/../../..")
[[ "$release" =~ ^/opt/elp-podcast/releases/[0-9a-f]{64}$ ]]
cd "$release/tool/newsroom/vps_podcast"
test -s /etc/elp-podcast/worker.json
test -d /var/lib/elp-podcast/cache
test -x /opt/codepilot-native-releases/3e789ed-158a7467/dart-sdk/bin/dart
systemctl is-enabled --quiet elp-newsroom-podcast-prompt.timer
if systemctl is-active --quiet elp-newsroom-podcast.service; then exit 1; fi
systemd-analyze verify "$PWD"/elp-newsroom-podcast.{timer,service}
install -d -m 0700 /opt/elp-podcast/backup
if ! test -f /opt/elp-podcast/backup/run_daily_podcast_prompt.py; then
  cp -p /opt/elp-newsroom/run_daily_podcast_prompt.py /opt/elp-podcast/backup/
fi
if test -L /opt/elp-podcast/current; then
  readlink -f /opt/elp-podcast/current > /opt/elp-podcast/backup/previous-release
fi
install -m 0644 run_daily_podcast_prompt.py /opt/elp-newsroom/run_daily_podcast_prompt.py.new
mv -f /opt/elp-newsroom/run_daily_podcast_prompt.py.new /opt/elp-newsroom/run_daily_podcast_prompt.py
ln -sfn "$release" /opt/elp-podcast/next
mv -Tf /opt/elp-podcast/next /opt/elp-podcast/current
install -m 0644 elp-newsroom-podcast.{service,timer} /etc/systemd/system/
systemctl daemon-reload
# Activation of the timer is separate so the old publisher can be stopped first.
