# FinBridge Payment Incident Runbook

## Scope
This runbook covers the incident pattern where an NSG rule change blocks application traffic to PostgreSQL on port 5432, causing retry storms, DB connection exhaustion, and payment service outage.

Confirmed trigger pattern from incident data:
- NSG rule change on `nsg-app`
- First app DB timeout from `vm-app` to `10.0.2.10:5432`
- PostgreSQL connection exhaustion on `vm-db`
- Payment service crash on `vm-app`

## Severity and Ownership
- Incident severity: SEV-1 (payment impact)
- Incident commander: On-call infra lead
- Tower owners:
  - Network Tower: NSG rollback and connectivity validation
  - DB Tower: connection recovery and backlog safety
  - Compute Tower: retry storm control and service stability
  - Storage Tower: symptom triage and post-recovery archive integrity

## 60-Second Actions (Do First)
1. Network Tower: roll back `AllowPostgres` to last known good values.
2. Network Tower: validate `vm-app -> vm-db:5432` connectivity immediately.
3. Compute Tower: open circuit breaker or disable aggressive retries to stop amplification.
4. Incident commander: freeze non-emergency changes and open incident bridge.

## 5-Minute Actions
1. DB Tower: clear stale idle-in-transaction sessions only after network path is restored.
2. Compute Tower: verify service health endpoint and queue drain trend.
3. Network Tower: confirm deny flow events stop for app-to-DB path.
4. Storage Tower: verify storage account health to classify storage alerts as secondary or primary.

## 15-Minute Actions
1. DB Tower: verify connection pool stability and no renewed exhaustion.
2. Compute Tower: confirm no restart loop, no rising GC overhead, and successful transactions.
3. Network Tower: lock change window and capture forensic change evidence.
4. Monitoring Tower: apply temporary dedup suppression for repeating symptom alerts.

## Tower Playbooks

### Network Tower (Primary Remediation)

#### A. Show effective NSG rules on app NIC
```bash
az network nic show-effective-nsg \
  --resource-group finbridge-rg \
  --name nic-vm-app \
  -o table
```

#### B. Roll back NSG allow rule to known-good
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

#### C. Verify connectivity within 30 seconds
```bash
az network watcher test-connectivity \
  --resource-group finbridge-rg \
  --source-resource vm-app \
  --dest-address 10.0.2.10 \
  --dest-port 5432 \
  --protocol Tcp \
  -o json
```

#### D. Expected recovery signal
- No new deny flow events for `10.0.1.10 -> 10.0.2.10:5432`
- App DB timeouts stop increasing

### Compute Tower (Stability Control)

#### Immediate objective
Reduce retry amplification while dependency recovers.

#### Actions
1. Enable fail-fast or open circuit breaker for DB calls.
2. Rate-limit inbound payment requests if queue is growing.
3. Avoid immediate JVM restart unless DB path is already healthy.

#### JVM safety flag for future incidents
Add this startup flag:
```bash
-XX:+HeapDumpOnOutOfMemoryError
```

#### Live validation checklist
- CPU trend falling from critical
- Heap usage and GC overhead flattening
- Health checks returning 200
- Payment completion count rising

### DB Tower (Connection Recovery)

#### A. Check hot sessions and lock state
```sql
SELECT a.pid, a.usename, a.client_addr, a.state, a.wait_event_type, a.wait_event, a.xact_start, a.state_change
FROM pg_stat_activity a
ORDER BY a.state, a.xact_start NULLS LAST;

SELECT l.pid, l.locktype, l.mode, l.granted, l.relation::regclass
FROM pg_locks l
ORDER BY l.pid, l.granted DESC;
```

#### B. Fast safe cleanup after network fix
Terminate only idle-in-transaction sessions older than 5 minutes:
```sql
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE state = 'idle in transaction'
  AND now() - state_change > interval '5 minutes'
  AND pid <> pg_backend_pid();
```

#### C. Confirm recovery
- Active connections below 70 percent of max
- No repeated `too many clients already`
- Lock waits and deadlocks no longer increasing

#### D. Minimum PgBouncer baseline
```ini
[databases]
finbridge = host=127.0.0.1 port=5432 dbname=finbridge pool_size=12 reserve_pool=2

[pgbouncer]
listen_addr = 0.0.0.0
listen_port = 6432
auth_type = md5
auth_file = /etc/pgbouncer/userlist.txt
pool_mode = transaction
max_client_conn = 500
default_pool_size = 12
reserve_pool_size = 2
reserve_pool_timeout = 2
server_idle_timeout = 30
server_reset_query = DISCARD ALL
```

### Storage Tower (Secondary Symptom Handling)

#### During incident
1. Confirm storage account health and availability metrics.
2. Treat WAL lag and throughput drop as secondary unless account health is degraded.
3. Avoid emergency storage scaling during active network/DB cascade.

#### After incident
Verify WAL archiving integrity:
```sql
SELECT archived_count, failed_count, last_archived_wal, last_failed_wal, last_archived_time, last_failed_time
FROM pg_stat_archiver;
```

## Monitoring and Alert Hygiene

### Never suppress these primary alerts
1. NSG rule modification
2. First app DB connection failure
3. First PostgreSQL connection exhaustion
4. Payment service crash

### Dedup or suppress repeating noise (time-boxed)
1. Repeating PostgreSQL `ConnExhausted` alerts after first critical
2. Repeating payment failed and health check failed bursts
3. Storage I/O latency and throughput alerts during confirmed retry storm
4. App DiskIOPS spikes explicitly attributed to error log storms

### Auto-expiry requirement
All suppressions must auto-expire within 10 to 20 minutes and auto-close when primary condition clears.

## Missing Pre-Impact Guardrail
Create an Activity Log alert for NSG rule writes.

### Azure Monitor Activity Log alert (CLI)
```bash
az monitor activity-log alert create \
  --name finbridge-nsg-rule-change-warning \
  --resource-group finbridge-rg \
  --scopes /subscriptions/<subscription-id>/resourceGroups/finbridge-rg \
  --condition "category=Administrative and operationName=Microsoft.Network/networkSecurityGroups/securityRules/write and resourceId contains '/networkSecurityGroups/nsg-app/securityRules/AllowPostgres' and status=Succeeded" \
  --description "Warn on AllowPostgres NSG rule modifications; include caller, correlationId, and before/after priority/source/port in action payload" \
  --action-group /subscriptions/<subscription-id>/resourceGroups/finbridge-rg/providers/microsoft.insights/actionGroups/finbridge-oncall \
  --level Warning
```

## Command Quick Pack

### Verify payment health endpoint
```bash
curl -s -o /dev/null -w "%{http_code} %{time_total}\n" http://vm-app:8080/health
```

### Verify DB TCP path from app host
```bash
nc -zv 10.0.2.10 5432
```

### Tail PostgreSQL FATAL connection errors
```bash
sudo journalctl -u postgresql -n 200 --no-pager | grep -i "too many clients\|FATAL"
```

## Exit Criteria
1. NSG denies on app-to-DB path stop.
2. PostgreSQL accepts new connections without exhaustion errors.
3. Payment health check stable at HTTP 200 for at least 5 minutes.
4. Transaction success rate returns above agreed SLO threshold.
5. Incident timeline and change evidence captured for postmortem.
