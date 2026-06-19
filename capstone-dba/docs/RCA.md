# RCA

## Incident Summary

- Service: FinBridge DBA tower lab
- Incident type: PostgreSQL connection exhaustion
- Start time: 2026-06-19T07:18:54Z
- End time: 2026-06-19T07:19:52Z
- Customer impact: simulated payment-path database calls from standard client role (`pgadmin`) failed while connection slots were exhausted.
- Severity: SEV-2 (lab outage, no production customers)

## Timeline

| UTC Time | Event | Evidence |
|---|---|---|
| 2026-06-19T07:18:44Z | Baseline checks passed (`pg_isready`, SQL checks, no injected sessions). | `/var/tmp/finbridge-capstone/20260619T071844Z-baseline.log` |
| 2026-06-19T07:18:54Z | Fault injected with 30 sleeping sessions for 240 seconds. | injector command output |
| 2026-06-19T07:18:57Z | Detection captured FATAL slot-reservation errors for normal client connections. | `/var/tmp/finbridge-capstone/20260619T071857Z-fault-active.log` |
| 2026-06-19T07:19:02Z | Initial restore attempt failed (restore used normal client path under full slot exhaustion). | `/var/tmp/finbridge-capstone/20260619T071902Z-recovered.log` |
| 2026-06-19T07:19:51Z | Restore logic patched to use local postgres superuser fallback and injector PID cleanup. | updated `restore-connection-storm.sh` execution output |
| 2026-06-19T07:19:52Z | Recovery verified; fault sessions cleared; baseline restored. | `/var/tmp/finbridge-capstone/20260619T071951Z-recovered-after-fix.log` |

## What Happened

An intentional connection storm (`30` sleeping client sessions) consumed normal PostgreSQL connection capacity. The first visible symptom was `FATAL: remaining connection slots are reserved for non-replication superuser connections` for `pgadmin` sessions. Initial recovery failed because the restore script also relied on the same non-superuser client path. After adding superuser fallback and PID cleanup, injected sessions were terminated and normal connectivity returned.

## Root Cause

The restore workflow depended solely on non-superuser connections, so under complete non-superuser slot exhaustion it could not connect to terminate injected backends.

## Contributing Factors

- Single operator VM used as the fault source and observation point
- No connection pool layer between the test client and PostgreSQL
- `max_connections` intentionally set low (`25`) for drill realism, reducing recovery margin when fault volume is high
- Initial restore implementation did not include privileged fallback path

## Resolution

1. Patched restore script to kill injector PIDs before DB cleanup.
2. Added local postgres superuser session (`sudo -u postgres psql`) to terminate `capstone_fault%` sessions even when normal client slots are exhausted.
3. Added post-cleanup verification query through standard client path (`pgadmin`) to confirm user-level recovery.
4. Confirmed `remaining_fault_sessions = 0`, active connections returned to baseline, and baseline check succeeded.

## Recovery Verification

- `pg_isready` result: `127.0.0.1:5432 - accepting connections`
- `SELECT now()` result: success at `2026-06-19 07:19:52.201712+00`
- Active connection count after recovery: `6`
- Remaining `capstone_fault` sessions: `0`

## Preventative Actions

1. Add connection-count alerting on PostgreSQL.
2. Add a PgBouncer or equivalent connection pool if the target architecture needs one.
3. Capture a tested rollback proof before every resilience drill.
4. Keep restore superuser fallback as a non-regression requirement in script reviews.
5. For drills, calibrate injected connection count relative to `max_connections` so evidence capture can still run during fault.
