#!/usr/bin/env bash
set -euo pipefail

CONNECTIONS=45
DURATION=600

while [ "$#" -gt 0 ]; do
  case "$1" in
    --connections)
      CONNECTIONS="$2"
      shift 2
      ;;
    --duration)
      DURATION="$2"
      shift 2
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

if [ ! -f "${ROLLBACK_PROOF_FILE}" ]; then
  echo "Restore self-test proof missing: ${ROLLBACK_PROOF_FILE}" >&2
  echo "Run ./restore-connection-storm.sh --self-test before injecting the fault." >&2
  exit 1
fi

: > "${PID_FILE}"

echo "[$(utc_now)] Starting connection storm with ${CONNECTIONS} sessions for ${DURATION} seconds"

for index in $(seq 1 "${CONNECTIONS}"); do
  (
    run_psql "capstone_fault_${index}" <<SQL
SELECT pg_backend_pid(), now(), pg_sleep(${DURATION});
SQL
  ) >/dev/null 2>&1 &
  echo "$!" >> "${PID_FILE}"
done

sleep 3

run_psql fault_status -c "SELECT application_name, state, count(*) FROM pg_stat_activity WHERE application_name LIKE 'capstone_fault%' GROUP BY application_name, state ORDER BY application_name;"

echo "Client PID list written to ${PID_FILE}"
echo "Use ./restore-connection-storm.sh to terminate injected sessions before ${DURATION} seconds elapse."