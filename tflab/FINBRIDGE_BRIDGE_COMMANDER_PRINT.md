# FinBridge SEV-1 Bridge Commander (Print)

## Incident Type
NSG-related app to DB connectivity failure causing retry storm, DB connection exhaustion, and payment outage.

## Immediate Objective
Restore successful payment completions by fixing dependency path first, then stabilizing app and DB.

## First 60 Seconds
1. Declare SEV-1 and start bridge.
2. Freeze non-emergency changes.
3. Assign owners:
   - Network: restore app to DB path
   - Compute: stop retry amplification
   - DB: recover connections after path restored
   - Storage: confirm secondary versus primary
4. Keep these alerts unsuppressed:
   - NSG rule change
   - First app DB timeout
   - First DB connection exhausted
   - Payment service crash

## 5-Minute Plan
1. Network rollback complete and connectivity validated.
2. Compute retries reduced and queue growth flattened.
3. DB stale idle-in-transaction sessions cleaned if needed.
4. Storage account health confirmed normal.

## 15-Minute Plan
1. Payment health stable and success rate rising.
2. No repeated DB connection exhaustion.
3. No restart loop or OOM trajectory.
4. Move from mitigation to monitored recovery.

## Decision Matrix

### Network Tower
Act now if:
- NSG rule changed near incident start and app timeouts follow.

Do:
1. Roll back AllowPostgres to known-good.
2. Validate vm-app to vm-db:5432 path.
3. Confirm deny flows stop.

Escalate if:
1. Denies continue beyond 2 minutes after rollback.
2. Effective NSG does not match expected.

### Compute Tower
Act now if:
- DB timeouts repeat and CPU plus GC rise together.

Do:
1. Open circuit breaker or fail fast.
2. Apply temporary rate limiting.
3. Avoid blind JVM restart before dependency recovery.

Escalate if:
1. Heap above 90 percent with rising GC overhead.
2. Health remains 503 beyond 2 minutes.

### DB Tower
Act now if:
- Connection count approaches max or exhaustion starts.

Do:
1. Check idle-in-transaction and lock waits.
2. Terminate stale idle-in-transaction sessions only.
3. Confirm exhaustion errors stop.

Escalate if:
1. Exhaustion persists after network fix and cleanup.
2. Deadlocks or lock waits continue rising.

### Storage Tower
Act now if:
- Storage availability or error metrics degrade independently.

Do:
1. Confirm account health.
2. Treat WAL lag and low throughput as secondary during storm.
3. Verify WAL archive integrity post-incident.

Escalate if:
1. Independent storage fault appears.

## Fast Commands

### Effective NSG
```bash
az network nic show-effective-nsg \
  --resource-group finbridge-rg \
  --name nic-vm-app -o table
```

### Roll Back NSG Rule
```bash
az network nsg rule update \
  --resource-group finbridge-rg \
  --nsg-name nsg-app \
  --name AllowPostgres \
  --priority 100 \
  --direction Inbound \
  --access Allow \
  --protocol Tcp \
  --source-address-prefixes 10.0.1.0/24 \
  --destination-address-prefixes 10.0.2.10 \
  --destination-port-ranges 5432
```

### Connectivity Test
```bash
az network watcher test-connectivity \
  --resource-group finbridge-rg \
  --source-resource vm-app \
  --dest-address 10.0.2.10 \
  --dest-port 5432 \
  --protocol Tcp -o json
```

### PostgreSQL Cleanup (Safe)
```sql
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE state = 'idle in transaction'
  AND now() - state_change > interval '5 minutes'
  AND pid <> pg_backend_pid();
```

### Archiver Integrity Check
```sql
SELECT archived_count, failed_count, last_archived_wal, last_failed_wal, last_archived_time, last_failed_time
FROM pg_stat_archiver;
```

## Suppression Guardrails (Time-Boxed)
1. Suppress only repeated duplicates after first critical in same resource type.
2. Auto-expire every suppression in 10 to 20 minutes.
3. Auto-close when primary condition clears.
4. Never suppress root-cause or first-failure alerts.

## 2-Minute Status Script
- Time:
- Customer impact now:
- Primary blocker:
- Network state:
- Compute state:
- DB state:
- Storage state:
- Next action in 2 minutes:
- Escalation needed:

## Close Criteria
1. Payment success rate returned to acceptable level.
2. Health endpoint stable at HTTP 200 for 5 minutes.
3. No fresh NSG denies on app to DB path.
4. No repeated DB exhaustion or app restart loops.
5. Timeline and ownership captured for postmortem.
