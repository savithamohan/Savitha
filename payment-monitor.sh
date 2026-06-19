#!/usr/bin/env bash
set -euo pipefail

SCRIPT_NAME="payment-monitor"
HEALTH_URL="http://localhost:80"
CHECK_INTERVAL_SECONDS="30"
APACHE_SERVICE="apache2"

LOG_FILE="/var/log/payment-monitor.log"
DUMP_DIR="/var/log/payment-monitor"
PID_FILE="/tmp/payment-monitor.pid"
STATE_FILE="/tmp/payment-monitor.state"

DRY_RUN="false"
MODE="once"
INTERNAL_LOOP="false"

print_usage() {
  cat <<'EOF'
Usage: payment-monitor.sh [OPTIONS]

Options:
  --daemon       Start monitor in daemon mode (background loop)
  --once         Run one health check and exit (default)
  --rollback     Stop daemon loop (if running) and restore original apache state
  --dry-run      Print actions without restarting/stopping/starting apache
  -h, --help     Show this help
EOF
}

timestamp() {
  date '+%Y-%m-%d %H:%M:%S'
}

log() {
  local message="$1"
  local formatted_message

  formatted_message="$(timestamp) ${SCRIPT_NAME}: ${message}"

  if [[ "${DRY_RUN}" == "true" && ! -e "${LOG_FILE}" ]]; then
    echo "${formatted_message}"
    return 0
  fi

  echo "${formatted_message}" | tee -a "${LOG_FILE}" >/dev/null
}

run_cmd() {
  local description="$1"
  shift

  if [[ "${DRY_RUN}" == "true" ]]; then
    log "[DRY-RUN] ${description}: $*"
    return 0
  fi

  log "${description}: $*"
  "$@"
}

init_logs() {
  if [[ "${DRY_RUN}" == "true" ]]; then
    echo "$(timestamp) ${SCRIPT_NAME}: [DRY-RUN] Would create ${LOG_FILE} and ${DUMP_DIR} with sudo"
    return 0
  fi

  sudo mkdir -p "${DUMP_DIR}"
  sudo touch "${LOG_FILE}"
  sudo chown "${USER}:${USER}" "${LOG_FILE}"
  sudo chown "${USER}:${USER}" "${DUMP_DIR}"
}

is_apache_active() {
  if sudo systemctl is-active --quiet "${APACHE_SERVICE}"; then
    echo "active"
  else
    echo "inactive"
  fi
}

save_original_state() {
  if [[ -f "${STATE_FILE}" ]]; then
    return 0
  fi

  local initial_state
  initial_state="$(is_apache_active)"
  printf 'ORIGINAL_STATE=%s\n' "${initial_state}" > "${STATE_FILE}"
  log "Saved original apache state: ${initial_state}"
}

capture_thread_dump() {
  local ts
  local dump_file
  local apache_pid

  ts="$(date '+%Y%m%d-%H%M%S')"
  dump_file="${DUMP_DIR}/thread-dump-${ts}.log"

  apache_pid="$(pgrep -o apache2 || true)"

  if [[ -z "${apache_pid}" ]]; then
    log "No apache2 PID found; skipping thread dump"
    return 0
  fi

  if [[ "${DRY_RUN}" == "true" ]]; then
    log "[DRY-RUN] Would capture apache thread dump for PID ${apache_pid} to ${dump_file}"
    return 0
  fi

  if command -v gstack >/dev/null 2>&1; then
    log "Capturing apache thread dump with gstack (PID ${apache_pid})"
    sudo gstack "${apache_pid}" 2>&1 | sudo tee "${dump_file}" >/dev/null || true
    return 0
  fi

  if command -v gdb >/dev/null 2>&1; then
    log "Capturing apache thread dump with gdb (PID ${apache_pid})"
    sudo gdb -batch -ex "set pagination off" -ex "thread apply all bt" -p "${apache_pid}" 2>&1 | sudo tee "${dump_file}" >/dev/null || true
    return 0
  fi

  log "gstack/gdb not available; saving /proc/${apache_pid}/stack"
  {
    echo "Thread dump fallback from /proc/${apache_pid}/stack"
    sudo cat "/proc/${apache_pid}/stack"
  } | sudo tee "${dump_file}" >/dev/null 2>&1 || true
}

restart_apache() {
  if [[ "${DRY_RUN}" == "true" ]]; then
    log "[DRY-RUN] Would restart ${APACHE_SERVICE}"
    return 0
  fi

  run_cmd "Restarting apache service" sudo systemctl restart "${APACHE_SERVICE}"
}

health_check_once() {
  local status_code

  status_code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "${HEALTH_URL}" || true)"

  if [[ "${status_code}" == "200" ]]; then
    log "Health check OK (${HEALTH_URL}) status=${status_code}"
    return 0
  fi

  log "Health check FAILED (${HEALTH_URL}) status=${status_code}; collecting thread dump and restarting apache"
  capture_thread_dump
  restart_apache
}

cleanup_loop_state() {
  if [[ -f "${PID_FILE}" ]]; then
    rm -f "${PID_FILE}"
  fi
}

start_loop_foreground() {
  trap 'log "Loop received termination signal"; cleanup_loop_state; exit 0' INT TERM

  log "Starting monitor loop in foreground; interval=${CHECK_INTERVAL_SECONDS}s"
  while true; do
    health_check_once
    sleep "${CHECK_INTERVAL_SECONDS}"
  done
}

stop_daemon_if_running() {
  if [[ ! -f "${PID_FILE}" ]]; then
    log "No daemon PID file found"
    return 0
  fi

  local daemon_pid
  daemon_pid="$(cat "${PID_FILE}")"

  if [[ -z "${daemon_pid}" ]]; then
    rm -f "${PID_FILE}"
    log "Removed empty PID file"
    return 0
  fi

  if kill -0 "${daemon_pid}" >/dev/null 2>&1; then
    if [[ "${DRY_RUN}" == "true" ]]; then
      log "[DRY-RUN] Would stop daemon process PID ${daemon_pid}"
    else
      log "Stopping daemon process PID ${daemon_pid}"
      kill "${daemon_pid}"
      sleep 1
      if kill -0 "${daemon_pid}" >/dev/null 2>&1; then
        log "Daemon PID ${daemon_pid} still running; sending SIGKILL"
        kill -9 "${daemon_pid}"
      fi
    fi
  else
    log "PID ${daemon_pid} not running; cleaning stale PID file"
  fi

  if [[ "${DRY_RUN}" != "true" ]]; then
    rm -f "${PID_FILE}"
  fi
}

restore_original_state() {
  local original_state

  if [[ ! -f "${STATE_FILE}" ]]; then
    log "No state file found at ${STATE_FILE}; nothing to restore"
    return 0
  fi

  # shellcheck disable=SC1090
  source "${STATE_FILE}"
  original_state="${ORIGINAL_STATE:-active}"

  if [[ "${original_state}" == "active" ]]; then
    run_cmd "Restoring apache to active state" sudo systemctl start "${APACHE_SERVICE}"
  else
    run_cmd "Restoring apache to inactive state" sudo systemctl stop "${APACHE_SERVICE}"
  fi

  if [[ "${DRY_RUN}" != "true" ]]; then
    rm -f "${STATE_FILE}"
  fi
}

rollback() {
  log "Rollback started"
  stop_daemon_if_running
  restore_original_state
  log "Rollback completed"
}

start_daemon() {
  if [[ -f "${PID_FILE}" ]]; then
    local existing_pid
    existing_pid="$(cat "${PID_FILE}")"
    if [[ -n "${existing_pid}" ]] && kill -0 "${existing_pid}" >/dev/null 2>&1; then
      log "Monitor already running with PID ${existing_pid}; idempotent exit"
      return 0
    fi

    log "Removing stale PID file"
    rm -f "${PID_FILE}"
  fi

  save_original_state

  local -a args
  args=("--internal-loop")
  if [[ "${DRY_RUN}" == "true" ]]; then
    args+=("--dry-run")
  fi

  nohup bash "$0" "${args[@]}" >> "${LOG_FILE}" 2>&1 &
  local new_pid
  new_pid="$!"

  printf '%s\n' "${new_pid}" > "${PID_FILE}"
  log "Daemon started with PID ${new_pid}"
}

parse_args() {
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      --daemon)
        MODE="daemon"
        ;;
      --once)
        MODE="once"
        ;;
      --rollback)
        MODE="rollback"
        ;;
      --dry-run)
        DRY_RUN="true"
        ;;
      --internal-loop)
        INTERNAL_LOOP="true"
        ;;
      -h|--help)
        print_usage
        exit 0
        ;;
      *)
        echo "Unknown argument: $1" >&2
        print_usage
        exit 1
        ;;
    esac
    shift
  done
}

main() {
  parse_args "$@"
  init_logs

  if [[ "${INTERNAL_LOOP}" == "true" ]]; then
    save_original_state
    start_loop_foreground
    return 0
  fi

  case "${MODE}" in
    daemon)
      start_daemon
      ;;
    once)
      save_original_state
      health_check_once
      ;;
    rollback)
      rollback
      ;;
    *)
      echo "Invalid mode: ${MODE}" >&2
      exit 1
      ;;
  esac
}

main "$@"
