#!/usr/bin/env bash
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Run as root." >&2
  exit 1
fi

BACKUP_DIR=/var/backups/bezpieczna-polska
DUMP="${1:-}"
if [[ -z "${DUMP}" ]]; then
  DUMP="$(find "${BACKUP_DIR}" -maxdepth 1 -type f -name 'bezpieczna-polska-*.dump' -printf '%T@ %p\n' | sort -nr | head -n1 | cut -d' ' -f2-)"
fi
if [[ -z "${DUMP}" || ! -f "${DUMP}" ]]; then
  echo "No backup dump available." >&2
  exit 1
fi

test -f "${DUMP}.sha256" || { echo "Backup checksum required." >&2; exit 1; }
read -r EXPECTED_SHA _ < "${DUMP}.sha256"
[[ "${EXPECTED_SHA}" =~ ^[0-9a-f]{64}$ ]]
ACTUAL_SHA="$(sha256sum < "${DUMP}")"
[[ "${ACTUAL_SHA%% *}" == "${EXPECTED_SHA}" ]]
pg_restore --list "${DUMP}" >/dev/null

TEMP_DB="bp_restore_drill_$(date -u +%Y%m%d%H%M%S)_$$"
sudo -u postgres createdb "${TEMP_DB}"
trap 'sudo -u postgres dropdb --if-exists "${TEMP_DB}" >/dev/null 2>&1 || true' EXIT
# Root opens the owner-only file and postgres receives the dump on stdin.
sudo -u postgres pg_restore --no-owner --no-privileges --exit-on-error --dbname="${TEMP_DB}" < "${DUMP}"

POSTGIS="$(sudo -u postgres psql -d "${TEMP_DB}" -Atqc "SELECT extversion FROM pg_extension WHERE extname='postgis'")"
test -n "${POSTGIS}"

for table in schema_migrations event_revisions incident_revisions source_health radiation_measurements shelters push_devices push_outbox worker_leases; do
  exists="$(sudo -u postgres psql -d "${TEMP_DB}" -Atqc "SELECT to_regclass('public.${table}') IS NOT NULL")"
  if [[ "${exists}" != "t" ]]; then
    echo "Restore drill missing table: ${table}" >&2
    exit 1
  fi
done

SCHEMA_VERSION="$(sudo -u postgres psql -d "${TEMP_DB}" -Atqc 'SELECT COALESCE(MAX(version),0) FROM schema_migrations')"
SOURCE_COUNT="$(sudo -u postgres psql -d "${TEMP_DB}" -Atqc 'SELECT COUNT(*) FROM source_health')"
SHELTER_COUNT="$(sudo -u postgres psql -d "${TEMP_DB}" -Atqc 'SELECT COUNT(*) FROM shelters')"

STATUS_DIR=/var/lib/bezpieczna-polska/monitoring
install -d -m 0755 "${STATUS_DIR}"
STATUS_TMP="$(mktemp "${STATUS_DIR}/.restore-status.XXXXXXXX")"
jq -n --arg restoreVerifiedAt "$(date -u +%FT%TZ)" '{restoreVerifiedAt:$restoreVerifiedAt}' > "${STATUS_TMP}"
chmod 0644 "${STATUS_TMP}"
mv "${STATUS_TMP}" "${STATUS_DIR}/restore-status.json"
echo "RESTORE_DRILL_PASS database=${TEMP_DB} postgis=${POSTGIS} schema=${SCHEMA_VERSION} sources=${SOURCE_COUNT} shelters=${SHELTER_COUNT}"
