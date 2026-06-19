# Receiving Ops Handover

## Environment Summary

- Platform: Azure
- Tower: DBA
- Compute: one Ubuntu operator VM with public IP and SSH key access
- Data tier: PostgreSQL 16 running locally on the Ubuntu operator VM (installed by cloud-init)
- Access path: operator SSH to VM, then PostgreSQL client traffic to `127.0.0.1:5432`

## Known Good Baseline

- `pg_isready` succeeds from the operator VM
- `SELECT now()` succeeds against the `finbridge` database
- active connection count is low and stable
- no sessions with application name prefix `capstone_fault`

## Fault Used In The Drill

- Fault type: connection storm against PostgreSQL
- Injection method: multiple `psql` clients from the operator VM holding open sessions with `pg_sleep`
- Safety control: restore script self-test required before fault script can run
- Restore method: terminate injected backends by application name and stop any local injector clients

## Recovery Commands

```bash
cd /home/azureuser/ops-scripts
./restore-connection-storm.sh
./baseline-db-check.sh
./collect-evidence.sh recovered
```

## Evidence Locations

- VM evidence logs: `/var/tmp/finbridge-capstone/`
- AI prompt history: `capstone-dba/docs/AI_PROMPTS.md`
- RCA: `capstone-dba/docs/RCA.md`

## Immediate Follow-Up Recommendations

1. Add database connection-count and failed-login alerts.
2. Add an application-side connection pool or PgBouncer if this architecture will take real workload.
3. Keep the restore self-test as a gate for future resilience exercises.