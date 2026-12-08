#!/usr/bin/env bash
# Run on the existing Oracle VM, using its installed deployment helper.
set -euo pipefail

release_sha="${1:?Usage: bash deploy-from-github.sh EXACT_MAIN_SHA}"
[[ "$release_sha" =~ ^[a-f0-9]{40}$ ]] || { echo 'Expected an exact lowercase commit SHA.' >&2; exit 1; }
deploy_helper='/usr/local/sbin/bp-deploy-release'
test -x "$deploy_helper" || { echo 'Run this script on the existing Oracle VM.' >&2; exit 1; }
sudo -n true
sudo -n "$deploy_helper" "$release_sha"
work_dir="$(mktemp -d /tmp/bp-release.XXXXXX)"
trap 'rm -rf -- "$work_dir"' EXIT
api_base='https://bezpieczna-polska-api.duckdns.org'
curl --fail --silent --show-error --max-time 15 "$api_base/health" -o "$work_dir/health.json"
curl --fail --silent --show-error --max-time 15 "$api_base/ready" -o "$work_dir/ready.json"
python3 - "$work_dir/health.json" "$work_dir/ready.json" "$release_sha" <<'PY'
import json, sys
with open(sys.argv[1]) as f: health = json.load(f)
with open(sys.argv[2]) as f: ready = json.load(f)
assert health.get('ok') is True and health.get('environment') == 'production'
assert health.get('buildSha') == sys.argv[3], 'Backend commit mismatch'
assert isinstance(health.get('version'), str) and health['version'], 'Backend version missing'
assert ready.get('ready') is True and ready.get('database') == 'postgres' and ready.get('postgis') is True
print('ORACLE_DEPLOY_PASS:', health['version'], health['buildSha'])
PY
