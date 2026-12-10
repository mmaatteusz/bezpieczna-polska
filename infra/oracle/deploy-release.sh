#!/usr/bin/env bash
set -euo pipefail

if [[ ${EUID} -ne 0 ]]; then
  echo "Run through sudo/root." >&2
  exit 1
fi

SHA="${1:-}"
ROOT=/opt/bezpieczna-polska
ENV_FILE=/etc/bezpieczna-polska/backend.env
SERVICE=bezpieczna-polska-api.service

if [[ $# -ne 1 || ! "${SHA}" =~ ^[a-f0-9]{40}$ ]]; then
  echo "Pass one 40-character lowercase git SHA from main." >&2
  exit 1
fi
if [[ ! -f "${ENV_FILE}" ]]; then
  echo "Missing ${ENV_FILE}" >&2
  exit 1
fi
chmod 600 "${ENV_FILE}"

for key in APP_ENV NODE_ENV PUBLIC_BASE_URL DATABASE_URL ADMIN_TOKEN TRUST_PROXY; do
  if ! grep -q "^${key}=." "${ENV_FILE}"; then
    echo "Missing required ${key} in backend.env" >&2
    exit 1
  fi
done

umask 077
exec 9>"${ROOT}/deployment.lock"
flock -w 60 9
TMP="$(mktemp -d "${ROOT}/releases/.incoming.XXXXXXXX")"
trap 'rm -rf -- "${TMP}"' EXIT
RELEASE="${ROOT}/releases/${SHA}"
REPO=mmaatteusz/bezpieczna-polska
mkdir "${TMP}/source"

# Derive the source from GitHub on the VM. The caller cannot supply a path,
# archive, URL or the expected checksum for privileged extraction.
gate="$(curl --fail --silent --show-error --max-time 25 --proto '=https' \
  "https://api.github.com/repos/${REPO}/actions/workflows/production-release.yml/runs?head_sha=${SHA}&event=push&branch=main&status=success")"
jq -e --arg sha "${SHA}" --arg repo "${REPO}" '.workflow_runs | any(.head_sha==$sha and
  .head_branch=="main" and .event=="push" and .conclusion=="success" and
  .head_repository.full_name==$repo and .path==".github/workflows/production-release.yml")' <<<"${gate}" >/dev/null
git init --quiet "${TMP}/git"
git -C "${TMP}/git" -c fetch.fsckObjects=true fetch --no-tags "https://github.com/${REPO}.git" refs/heads/main
git -C "${TMP}/git" merge-base --is-ancestor "${SHA}" FETCH_HEAD
PREVIOUS=""
if [[ -f "${ROOT}/release.env" ]]; then
  PREVIOUS="$(sed -n 's/^BUILD_SHA=//p' "${ROOT}/release.env" | head -n1)"
  [[ "${PREVIOUS}" =~ ^[a-f0-9]{40}$ ]]
  git -C "${TMP}/git" merge-base --is-ancestor "${PREVIOUS}" "${SHA}" || {
    echo "Target does not advance the installed commit. Use operator rollback." >&2
    exit 1
  }
fi
git -C "${TMP}/git" archive "${SHA}" backend infra/oracle | tar --no-same-owner --no-same-permissions -xf - -C "${TMP}/source"
test -f "${TMP}/source/backend/Dockerfile"
test -f "${TMP}/source/backend/package-lock.json"

docker build --pull -t "bp-api:${SHA}" "${TMP}/source/backend"

docker run --rm --network host --cap-drop=ALL --security-opt=no-new-privileges --read-only \
  --env-file "${ENV_FILE}" -e "BUILD_SHA=${SHA}" "bp-api:${SHA}" node dist/migrate.js

rm -rf "${RELEASE}"
mv "${TMP}/source" "${RELEASE}"

printf 'BUILD_SHA=%s\n' "${SHA}" > "${ROOT}/release.env.tmp"
chmod 0644 "${ROOT}/release.env.tmp"
mv "${ROOT}/release.env.tmp" "${ROOT}/release.env"

systemctl daemon-reload
systemctl enable "${SERVICE}" >/dev/null
systemctl restart "${SERVICE}"

healthy=false
for _ in $(seq 1 30); do
  if health="$(curl -fsS --max-time 3 http://127.0.0.1:8080/health 2>/dev/null)" &&
     ready="$(curl -fsS --max-time 3 http://127.0.0.1:8080/ready 2>/dev/null)" &&
     jq -e --arg sha "${SHA}" '.buildSha == $sha and .environment == "production"' <<<"${health}" >/dev/null &&
     jq -e '.ready == true and .database == "postgres" and .postgis == true' <<<"${ready}" >/dev/null; then
    healthy=true
    break
  fi
  sleep 2
done

if [[ "${healthy}" != true ]]; then
  echo "New release failed local health checks." >&2
  journalctl -u "${SERVICE}" -n 80 --no-pager >&2 || true
  if [[ "${PREVIOUS}" =~ ^[a-f0-9]{40}$ ]] && docker image inspect "bp-api:${PREVIOUS}" >/dev/null 2>&1; then
    printf 'BUILD_SHA=%s\n' "${PREVIOUS}" > "${ROOT}/release.env"
    systemctl restart "${SERVICE}"
    echo "Rolled back service to ${PREVIOUS}. Database migrations are not reverted automatically." >&2
  fi
  exit 1
fi

echo "Oracle candidate release healthy: ${SHA}"
