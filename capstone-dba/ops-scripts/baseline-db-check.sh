#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=./db-common.sh
. "${SCRIPT_DIR}/db-common.sh"

ensure_state_dir
load_db_env

echo "[$(utc_now)] Running baseline database checks"
pg_isready -h "${PGHOST}" -p "${PGPORT}" -d "${PGDATABASE}" -U "${PGUSER}"

run_psql baseline_check <<'SQL'
\timing on
SELECT now() AS utc_now;
SELECT current_database() AS database_name, current_user AS user_name;
SELECT count(*) AS active_connections FROM pg_stat_activity;
SELECT count(*) AS injected_connections
FROM pg_stat_activity
WHERE application_name LIKE 'capstone_fault%';
SQL