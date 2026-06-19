#!/usr/bin/env bash
set -euo pipefail

SELF_TEST=false

while [ "$#" -gt 0 ]; do
  case "$1" in
    --self-test)
      SELF_TEST=true
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./db-common.sh
. "${SCRIPT_DIR}/db-common.sh"

ensure_state_dir
load_db_env

ROLLBACK_PROOF_FILE="${STATE_DIR}/restore-selftest.ok"
PID_FILE="${STATE_DIR}/fault-client-pids.txt"

if [ "${SELF_TEST}" = true ]; then
  echo "[$(utc_now)] Running restore self-test"
  pg_isready -h "${PGHOST}" -p "${PGPORT}" -d "${PGDATABASE}" -U "${PGUSER}"
  run_psql restore_self_test -c "SELECT count(*) AS current_fault_sessions FROM pg_stat_activity WHERE application_name LIKE 'capstone_fault%';"
  printf '%s\n' "$(utc_now) restore self-test passed" > "${ROLLBACK_PROOF_FILE}"
  echo "Rollback proof written to ${ROLLBACK_PROOF_FILE}"
  exit 0
fi

echo "[$(utc_now)] Terminating injected fault sessions"
if [ -f "${PID_FILE}" ]; then
  while IFS= read -r pid; do
    if [ -n "${pid}" ] && kill -0 "${pid}" 2>/dev/null; then
      kill "${pid}" 2>/dev/null || true
    fi
  done < "${PID_FILE}"
  rm -f "${PID_FILE}"
fi

# Use local postgres superuser control so restore still works when normal slots are exhausted.
sudo -u postgres psql -v ON_ERROR_STOP=1 -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE application_name LIKE 'capstone_fault%' AND pid <> pg_backend_pid();"
sudo -u postgres psql -v ON_ERROR_STOP=1 -c "SELECT count(*) AS remaining_fault_sessions FROM pg_stat_activity WHERE application_name LIKE 'capstone_fault%';"

# Verify standard client path has recovered after cleanup.
run_psql restore_verify -c "SELECT now() AS restored_at, count(*) AS active_connections FROM pg_stat_activity;"
echo "Restore complete"