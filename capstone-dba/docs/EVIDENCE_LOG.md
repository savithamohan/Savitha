# Evidence Log

All times UTC.

## Baseline

- Timestamp: 2026-06-19T07:18:44Z
- Command run: `sudo /home/azureuser/ops-scripts/baseline-db-check.sh`
- Expected result: `pg_isready` accepting connections, baseline query success, no injected sessions.
- Actual result: `127.0.0.1:5432 - accepting connections`, active connections `6`, injected connections `0`.
- Notes: Baseline evidence file created at `/var/tmp/finbridge-capstone/20260619T071844Z-baseline.log`.

## Fault Trigger

- Timestamp: 2026-06-19T07:18:54Z
- Command run: `sudo /home/azureuser/ops-scripts/inject-connection-storm.sh --connections 30 --duration 240`
- Expected symptom: connection saturation and failures for new non-superuser sessions.
- Actual symptom: `FATAL: remaining connection slots are reserved for non-replication superuser connections`.
- Notes: Fault-active evidence file created at `/var/tmp/finbridge-capstone/20260619T071857Z-fault-active.log`.

## Detection Sequence

- Timestamp: 2026-06-19T07:18:57Z
- Observation source: `collect-evidence.sh fault-active` (`pg_isready`, `pg_stat_activity` queries, script stderr)
- Observation: `pg_isready` still reported accepting connections, but SQL queries from `pgadmin` failed with slot-reservation FATAL errors.
- Why it mattered: confirmed availability degradation was connection-capacity exhaustion, not host/network failure.
- Timestamp: 2026-06-19T07:19:02Z
- Observation source: initial restore attempt and recovered evidence capture
- Observation: restore using standard `pgadmin` client path also failed with the same FATAL slot-reservation error.
- Why it mattered: identified a restore-path gap under full exhaustion.

## Hypothesis

- Timestamp: 2026-06-19T07:19:05Z
- Working hypothesis: all normal client slots were consumed by injected sleepers; only superuser-reserved slots remained, preventing non-superuser restore actions.
- Evidence supporting it: repeated `remaining connection slots are reserved` errors during fault and first restore attempt; baseline had no such errors.
- Evidence still missing: successful termination path proving cleanup under exhaustion.

## Remediation

- Timestamp: 2026-06-19T07:19:51Z
- Action: updated restore flow to kill injector client PIDs first, then terminate `capstone_fault%` backends via local postgres superuser session (`sudo -u postgres psql`).
- Why it was safe: targeted only injected sessions by application-name prefix and local fault PID list; no schema/data mutation.
- Result: `pg_terminate_backend` returned `t` for 22 sessions; remaining fault sessions `0`; restore completed.

## Verification

- Timestamp: 2026-06-19T07:19:52Z
- Baseline comparison: post-fix baseline returned to active connections `6`, injected connections `0`, and successful `SELECT now()`.
- Remaining risk: future drills could still fail if restore script changes remove superuser fallback.
- Follow-up action: keep superuser fallback in restore logic and re-test `--self-test` before each fault injection.
