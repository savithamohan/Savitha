# FinBridge Bridge Commander One-Page

## Purpose
Fast command guide for SEV-1 payment outages caused by app-to-DB connectivity break and cascade failure.

## Incident Trigger Pattern
- NSG rule change on nsg-app
- First DB timeout from vm-app to 10.0.2.10:5432
- PostgreSQL connection exhaustion
- Payment service crash or sustained HTTP 503

## First 60 Seconds
1. Declare SEV-1 and open bridge.
2. Freeze non-emergency changes.
3. Assign leads:
   - Network lead: restore app-to-DB path
   - Compute lead: stop retry amplification
   - DB lead: prepare connection cleanup after network fix
   - Storage lead: validate account health, classify as secondary unless proven otherwise
4. Set incident objective: restore successful payment completion, not just process uptime.

## Command Priorities
1. Restore network path first.
2. Reduce retry storm second.
3. Drain DB/session backlog third.
4. Suppress duplicate noise alerts while preserving primary signals.

## Tower Decisions

### Network Lead
Decision:
- If NSG change detected near incident start, roll back AllowPostgres immediately.

Success checks:
1. No new denied flows for 10.0.1.10 -> 10.0.2.10:5432.
2. Active connectivity test succeeds.

Escalate if:
1. Rule rollback applied but denies continue for more than 2 minutes.
2. Effective NSG differs from expected state.

### Compute Lead
Decision:
- If DB timeouts repeat and CPU plus GC rise together, treat as retry storm.

Actions:
1. Open circuit breaker or fail fast on DB dependency.
2. Apply temporary rate limit to reduce heap and GC pressure.
3. Avoid blind JVM restart before dependency recovery.

Escalate if:
1. Heap above 90 percent with GC overhead rising.
2. Restart loop begins or health checks remain 503 for more than 2 minutes.

### DB Lead
Decision:
- If max_connections reached, prioritize connection hygiene after network path is healthy.

Actions:
1. Inspect idle-in-transaction and lock waits.
2. Terminate only stale idle-in-transaction sessions.
3. Confirm exhaustion errors stop and active connections normalize.

Escalate if:
1. Too many clients already continues after network fix plus cleanup.
2. Deadlocks and lock waits continue to rise.

### Storage Lead
Decision:
- Treat WAL lag and low throughput as secondary during active connection storm unless storage health metrics degrade.

Actions:
1. Confirm account health and availability.
2. Defer storage scaling during active network or DB cascade.
3. Run post-incident WAL archive integrity check.

Escalate if:
1. Storage account error or availability metrics degrade independently.

## Alerts That Must Always Fire
1. NSG rule modification
2. First app DB connection failure
3. First PostgreSQL connection exhaustion
4. Payment service crash

## Alerts Eligible for Dedup Suppression
1. Repeated PostgreSQL connection exhausted alerts after first critical
2. Repeated app payment failed and health check failed bursts
3. Disk IOPS spikes explicitly tied to error storm
4. Storage latency and throughput warnings during confirmed retry storm

## Five-Minute Stabilization Target
1. DB connectivity restored from app host.
2. No fresh denies on app-to-DB path.
3. Payment success count increasing.
4. Queue depth no longer increasing.

## Fifteen-Minute Recovery Target
1. Health endpoint stable at HTTP 200 for at least 5 minutes.
2. No repeated DB connection exhaustion.
3. No restart loop or OOM risk trend.
4. Bridge transitions from mitigation to recovery monitoring.

## Commander Status Template
Use this every 2 minutes on bridge:

- Time:
- Current customer impact:
- Primary blocker:
- Network status:
- Compute status:
- DB status:
- Storage status:
- Next action in 2 minutes:
- Escalation needed:

## Close Criteria
1. Payment transactions completing at acceptable rate.
2. Primary alerts cleared or stable.
3. Suppression rules auto-expired or removed.
4. Timeline and owner actions captured for postmortem.
