#!/usr/bin/env bash
set -euo pipefail

STATE_DIR="${STATE_DIR:-/var/tmp/finbridge-capstone}"
ENV_FILE="${ENV_FILE:-/etc/finbridge/db.env}"
APP_NAME_PREFIX="${APP_NAME_PREFIX:-capstone}"

ensure_state_dir() {
  mkdir -p "${STATE_DIR}"
}

load_db_env() {
  if [ -f "${ENV_FILE}" ]; then
    # shellcheck disable=SC1090
    . "${ENV_FILE}"
  fi

  : "${PGHOST:?PGHOST must be set in ${ENV_FILE} or the current shell}"
  : "${PGDATABASE:?PGDATABASE must be set in ${ENV_FILE} or the current shell}"
  : "${PGUSER:?PGUSER must be set in ${ENV_FILE} or the current shell}"
  : "${PGPASSWORD:?PGPASSWORD must be set in ${ENV_FILE} or the current shell}"

  export PGHOST
  export PGDATABASE
  export PGUSER
  export PGPASSWORD
  export PGPORT="${PGPORT:-5432}"
  export PGSSLMODE="${PGSSLMODE:-require}"
}

run_psql() {
  local application_name="${1:-${APP_NAME_PREFIX}_ops}"
  shift || true
  psql "host=${PGHOST} port=${PGPORT} dbname=${PGDATABASE} user=${PGUSER} password=${PGPASSWORD} sslmode=${PGSSLMODE} application_name=${application_name}" "$@"
}

utc_now() {
  date -u +"%Y-%m-%dT%H:%M:%SZ"
}