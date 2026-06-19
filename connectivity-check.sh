#!/usr/bin/env bash
set -uo pipefail

SCRIPT_NAME="connectivity-check"
LOG_FILE="/var/log/connectivity-check.log"
PING_COUNT="3"
PING_TIMEOUT="5"
NC_TIMEOUT="5"
DNS_TIMEOUT="5"
DEFAULT_TIMEOUT="5"
TC_TIMEOUT="5"
DRY_RUN="false"
CRITICAL_ONLY="false"

PASS_COUNT="0"
FAIL_COUNT="0"
SKIP_COUNT="0"
CRITICAL_FAILURES="0"

print_usage() {
  cat <<'EOF'
Usage: connectivity-check.sh [OPTIONS]

Options:
  --dry-run        Print the checks that would run without executing them
  --critical-only  Skip non-critical checks
  -h, --help       Show this help
EOF
}

timestamp() {
  date '+%Y-%m-%d %H:%M:%S'
}

log_message() {
  local level="$1"
  local check_name="$2"
  local message="$3"
  local line

  line="$(timestamp) ${SCRIPT_NAME}: [${level}] ${check_name} - ${message}"
  echo "${line}"

  if [[ -w "${LOG_FILE}" ]]; then
    printf '%s\n' "${line}" >> "${LOG_FILE}"
  fi
}

create_log_file() {
  local log_dir
  local owner_user
  local owner_group

  log_dir="$(dirname "${LOG_FILE}")"
  owner_user="$(id -un)"
  owner_group="$(id -gn)"

  if [[ "${DRY_RUN}" == "true" ]]; then
    echo "$(timestamp) ${SCRIPT_NAME}: [DRY-RUN] LOG_INIT - Would create ${LOG_FILE} with sudo"
    return 0
  fi

  if ! sudo mkdir -p "${log_dir}"; then
    echo "$(timestamp) ${SCRIPT_NAME}: [FAIL] LOG_INIT - Failed to create ${log_dir} with sudo" >&2
    return 1
  fi

  if ! sudo touch "${LOG_FILE}"; then
    echo "$(timestamp) ${SCRIPT_NAME}: [FAIL] LOG_INIT - Failed to create ${LOG_FILE} with sudo" >&2
    return 1
  fi

  if ! sudo chown "${owner_user}:${owner_group}" "${LOG_FILE}"; then
    echo "$(timestamp) ${SCRIPT_NAME}: [FAIL] LOG_INIT - Failed to chown ${LOG_FILE}" >&2
    return 1
  fi

  if ! sudo chmod 0644 "${LOG_FILE}"; then
    echo "$(timestamp) ${SCRIPT_NAME}: [FAIL] LOG_INIT - Failed to chmod ${LOG_FILE}" >&2
    return 1
  fi

  if [[ ! -w "${LOG_FILE}" ]]; then
    echo "$(timestamp) ${SCRIPT_NAME}: [FAIL] LOG_INIT - Log file is not writable after sudo setup" >&2
    return 1
  fi

  log_message "PASS" "LOG_INIT" "Log file ready at ${LOG_FILE}"
  return 0
}

increment_pass() {
  PASS_COUNT="$((PASS_COUNT + 1))"
}

increment_fail() {
  FAIL_COUNT="$((FAIL_COUNT + 1))"
}

increment_skip() {
  SKIP_COUNT="$((SKIP_COUNT + 1))"
}

mark_critical_failure() {
  CRITICAL_FAILURES="$((CRITICAL_FAILURES + 1))"
}

record_pass() {
  local check_name="$1"
  local message="$2"

  increment_pass
  log_message "PASS" "${check_name}" "${message}"
}

record_fail() {
  local check_name="$1"
  local message="$2"
  local is_critical="$3"

  increment_fail
  if [[ "${is_critical}" == "true" ]]; then
    mark_critical_failure
  fi
  log_message "FAIL" "${check_name}" "${message}"
}

record_skip() {
  local check_name="$1"
  local message="$2"

  increment_skip
  log_message "SKIP" "${check_name}" "${message}"
}

should_skip_non_critical() {
  local is_critical="$1"

  if [[ "${CRITICAL_ONLY}" == "true" && "${is_critical}" != "true" ]]; then
    return 0
  fi

  return 1
}

run_ping_check() {
  local check_name="$1"
  local host="$2"
  local label="$3"
  local is_critical="$4"
  local failure_hint="${5:-}"
  local output=""

  if should_skip_non_critical "${is_critical}"; then
    record_skip "${check_name}" "Skipped ${label} ping because --critical-only is set"
    return 0
  fi

  if [[ "${DRY_RUN}" == "true" ]]; then
    record_skip "${check_name}" "Would run: timeout ${PING_TIMEOUT} ping -c${PING_COUNT} -W ${PING_TIMEOUT} ${host} (${label})"
    return 0
  fi

  if output="$(timeout "${PING_TIMEOUT}" ping -c"${PING_COUNT}" -W "${PING_TIMEOUT}" "${host}" 2>&1)"; then
    record_pass "${check_name}" "${label} reachable at ${host}"
    return 0
  fi

  if [[ -n "${failure_hint}" ]]; then
    record_fail "${check_name}" "${label} unreachable at ${host}. ${failure_hint}. Details: ${output}" "${is_critical}"
    return 1
  fi

  record_fail "${check_name}" "${label} unreachable at ${host}. Details: ${output}" "${is_critical}"
  return 1
}

run_port_check() {
  local check_name="$1"
  local host="$2"
  local port="$3"
  local label="$4"
  local is_critical="$5"
  local failure_hint="${6:-}"
  local output=""

  if should_skip_non_critical "${is_critical}"; then
    record_skip "${check_name}" "Skipped ${label} port check because --critical-only is set"
    return 0
  fi

  if [[ "${DRY_RUN}" == "true" ]]; then
    record_skip "${check_name}" "Would run: nc -zv -w ${NC_TIMEOUT} ${host} ${port} (${label})"
    return 0
  fi

  if output="$(nc -zv -w "${NC_TIMEOUT}" "${host}" "${port}" 2>&1)"; then
    record_pass "${check_name}" "${label} port ${port} reachable on ${host}"
    return 0
  fi

  if [[ -n "${failure_hint}" ]]; then
    record_fail "${check_name}" "${label} port ${port} unreachable on ${host}. ${failure_hint}. Details: ${output}" "${is_critical}"
    return 1
  fi

  record_fail "${check_name}" "${label} port ${port} unreachable on ${host}. Details: ${output}" "${is_critical}"
  return 1
}

run_dns_check() {
  local check_name="$1"
  local query="$2"
  local is_critical="$3"
  local output=""

  if [[ "${DRY_RUN}" == "true" ]]; then
    record_skip "${check_name}" "Would run: timeout ${DNS_TIMEOUT} nslookup ${query}"
    return 0
  fi

  if output="$(timeout "${DNS_TIMEOUT}" nslookup "${query}" 2>&1)"; then
    record_pass "${check_name}" "Resolved ${query}"
    return 0
  fi

  record_fail "${check_name}" "Failed to resolve ${query}. Details: ${output}" "${is_critical}"
  return 1
}

run_default_route_check() {
  local check_name="$1"
  local is_critical="$2"
  local route_output=""

  if [[ "${DRY_RUN}" == "true" ]]; then
    record_skip "${check_name}" "Would run: timeout ${DEFAULT_TIMEOUT} bash -c 'ip route show | grep default'"
    return 0
  fi

  if route_output="$(timeout "${DEFAULT_TIMEOUT}" bash -c 'ip route show | grep default' 2>&1)"; then
    record_pass "${check_name}" "Default route present: ${route_output}"
    return 0
  fi

  record_fail "${check_name}" "No default route found with 'ip route show | grep default'. Details: ${route_output}" "${is_critical}"
  return 1
}

run_tc_check() {
  local check_name="$1"
  local interface_name="$2"
  local is_critical="$3"
  local output=""

  if should_skip_non_critical "${is_critical}"; then
    record_skip "${check_name}" "Skipped tc qdisc check because --critical-only is set"
    return 0
  fi

  if [[ "${DRY_RUN}" == "true" ]]; then
    record_skip "${check_name}" "Would run: timeout ${TC_TIMEOUT} tc qdisc show dev ${interface_name}"
    return 0
  fi

  if ! output="$(timeout "${TC_TIMEOUT}" tc qdisc show dev "${interface_name}" 2>&1)"; then
    record_fail "${check_name}" "Failed to inspect qdisc on ${interface_name}. Details: ${output}" "${is_critical}"
    return 1
  fi

  if printf '%s\n' "${output}" | grep -Eq '(^| )netem( |$)'; then
    record_fail "${check_name}" "Artificial latency detected on ${interface_name}. Output: ${output}" "${is_critical}"
    return 1
  fi

  record_pass "${check_name}" "No artificial latency detected on ${interface_name}"
  return 0
}

parse_args() {
  while [[ "$#" -gt 0 ]]; do
    case "$1" in
      --dry-run)
        DRY_RUN="true"
        ;;
      --critical-only)
        CRITICAL_ONLY="true"
        ;;
      -h|--help)
        print_usage
        exit 0
        ;;
      *)
        echo "Unknown argument: $1" >&2
        print_usage >&2
        exit 1
        ;;
    esac
    shift
  done
}

print_summary() {
  local summary_message
  local summary_status

  summary_message="Passed=${PASS_COUNT} Failed=${FAIL_COUNT} Skipped=${SKIP_COUNT}"
  summary_status="PASS"

  if [[ "${FAIL_COUNT}" -gt 0 ]]; then
    summary_status="FAIL"
  fi

  log_message "${summary_status}" "SUMMARY" "${summary_message}"
}

main() {
  parse_args "$@"

  if ! create_log_file; then
    exit 1
  fi

  run_ping_check "PING_GATEWAY" "10.0.0.1" "gateway" "true"
  run_ping_check "PING_SELF" "10.0.0.4" "self" "true"
  run_ping_check "PING_INTERNET" "8.8.8.8" "internet" "true"

  run_ping_check "PING_APP_SERVER" "10.0.1.10" "app server" "false" "Expected if the server is not provisioned yet"
  run_ping_check "PING_DB_SERVER" "10.0.2.10" "DB server" "false" "Expected if the server is not provisioned yet"

  run_port_check "PORT_POSTGRESQL" "10.0.2.10" "5432" "PostgreSQL" "false" "Expected if the server is not provisioned yet"
  run_port_check "PORT_APP_HEALTH" "10.0.1.10" "8080" "app health" "false" "Expected if the server is not provisioned yet"

  run_dns_check "DNS_GOOGLE" "google.com" "true"
  run_default_route_check "DEFAULT_ROUTE" "true"
  run_tc_check "TC_ETH0" "eth0" "false"

  print_summary

  if [[ "${CRITICAL_FAILURES}" -gt 0 ]]; then
    exit 1
  fi

  exit 0
}

main "$@"
