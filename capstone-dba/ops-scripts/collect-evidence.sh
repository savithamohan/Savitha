#!/usr/bin/env bash
set -euo pipefail

LABEL="${1:-snapshot}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./db-common.sh
. "${SCRIPT_DIR}/db-common.sh"

ensure_state_dir
load_db_env

STAMP="$(date -u +"%Y%m%dT%H%M%SZ")"
OUT_FILE="${STATE_DIR}/${STAMP}-${LABEL}.log"

{
  echo "timestamp=$(utc_now)"
  echo "label=${LABEL}"
  echo
  echo "== host =="
  hostname
  uname -a
  uptime
  free -m
  echo
  echo "== postgres connectivity =="
  pg_isready -h "${PGHOST}" -p "${PGPORT}" -d "${PGDATABASE}" -U "${PGUSER}" || true
  echo
  echo "== connection counts =="
  run_psql evidence -c "SELECT state, count(*) FROM pg_stat_activity GROUP BY state ORDER BY state;" || true
  echo
  echo "== capstone fault sessions =="
  run_psql evidence -c "SELECT pid, application_name, state, backend_start, wait_event_type, wait_event FROM pg_stat_activity WHERE application_name LIKE 'capstone_fault%' ORDER BY backend_start;" || true
  echo
  echo "== longest queries =="
  run_psql evidence -c "SELECT pid, application_name, state, now() - query_start AS runtime, left(query, 120) AS query FROM pg_stat_activity WHERE query_start IS NOT NULL ORDER BY runtime DESC LIMIT 10;" || true
} | tee "${OUT_FILE}"

echo "Evidence written to ${OUT_FILE}"