# Application Insights Monitoring Queries for Resilience Tests
**KQL Queries for Azure Application Insights**  
**Copy-paste into Application Insights Analytics portal**

---

## Query Setup

1. Go to: **Azure Portal** → Your **Application Insights resource** → **Analytics** (Logs tab)
2. Copy each query below → Paste into editor → Click **Run**
3. Recommended: Pin frequently used queries as tabs

---

## SCENARIO A: CPU EXHAUSTION

### Query A1: API Latency During Test (Real-Time Spike Detection)
```kusto
requests
| where timestamp > ago(15m)
| summarize 
    AvgLatency_ms = avg(duration),
    P95Latency_ms = percentile(duration, 95),
    P99Latency_ms = percentile(duration, 99),
    RequestCount = count(),
    ErrorCount = sum(iff(success == false, 1, 0))
    by bin(timestamp, 1m), name
| where name contains "health" or name contains "payment"
| render timechart 
```
**Expected:** Latency spikes to 1000–2000ms during stress, drops <500ms post-recovery  
**Pass Criteria:** P95 latency returns to baseline within 30 seconds of kill

---

### Query A2: CPU Utilization Timeline
```kusto
performanceCounters
| where counterName == "% Processor Time"
| where timestamp > ago(15m)
| summarize 
    AvgCPU = avg(value),
    MaxCPU = max(value),
    MinCPU = min(value)
    by bin(timestamp, 30s), cloud_RoleInstance
| where cloud_RoleInstance contains "vm-app"
| order by timestamp desc
| render timechart
```
**Expected:** CPU ~5% baseline → 99% during stress → <10% post-recovery  
**Pass Criteria:** Max CPU drops to <20% within 30 seconds

---

### Query A3: Exception Rate During CPU Load
```kusto
exceptions
| where timestamp > ago(15m)
| where cloud_RoleName == "payment-service" or cloud_RoleName == "app"
| summarize ExceptionCount = count() by type, bin(timestamp, 1m)
| render barchart
```
**Expected:** No spike in exceptions (CPU exhaustion is not exception-causing)  
**Pass Criteria:** Exception count unchanged pre/post-test

---

---

## SCENARIO B: DATABASE CONNECTION POOL EXHAUSTION

### Query B1: Database Connection Count Timeline
```kusto
customMetrics
| where name == "db_connections_active"
| where timestamp > ago(15m)
| summarize 
    ActiveConnections = avg(value),
    MaxConnections = max(value),
    MinConnections = min(value)
    by bin(timestamp, 30s)
| render timechart
```
**Expected:** 5–10 baseline → 20+ during test → <15 post-recovery  
**Pass Criteria:** Peak ≤ 20 (PostgreSQL limit), recovers to <10 within 10 seconds

---

### Query B2: Query Execution Time (Connection Wait Overhead)
```kusto
requests
| where timestamp > ago(15m)
| where name contains "query" or name contains "db"
| summarize 
    AvgDuration = avg(duration),
    TimeoutCount = sum(iff(duration > 30000, 1, 0)),
    SuccessRate = sum(iff(success == true, 1, 0)) * 100.0 / count()
    by bin(timestamp, 1m)
| render timechart
```
**Expected:** Avg duration <100ms baseline → timeouts during pool exhaustion → <100ms recovery  
**Pass Criteria:** No timeouts post-recovery (success rate = 100%)

---

### Query B3: Database Exception Pattern
```kusto
exceptions
| where timestamp > ago(15m)
| where message contains "too many connections" 
    or message contains "connection refused"
    or message contains "FATAL"
| summarize ErrorCount = count() by bin(timestamp, 1m)
| render barchart
```
**Expected:** Zero during baseline → spike during test → zero post-recovery  
**Pass Criteria:** No "too many connections" errors within 10 seconds of recovery command

---

---

## SCENARIO C: DISK FILL

### Query C1: Disk Space Available (from VM Extension Metrics)
```kusto
performanceCounters
| where counterName == "% Free Space" and instanceName == "C:" or instanceName == "/"
| where timestamp > ago(15m)
| summarize 
    AvgFreeSpace = avg(value),
    MinFreeSpace = min(value)
    by bin(timestamp, 30s), cloud_RoleInstance
| where cloud_RoleInstance contains "vm-app"
| render timechart
```
**Expected:** ~85% free baseline → ~20% during test → ~85% post-recovery  
**Pass Criteria:** Free space recovers to >70% within 5 seconds of `rm` command

---

### Query C2: Disk I/O Errors (Write Failures)
```kusto
customMetrics
| where name == "disk_write_failures" or name == "ENOSPC_errors"
| where timestamp > ago(15m)
| summarize ErrorCount = sum(value) by bin(timestamp, 1m)
| render barchart
```
**Expected:** Zero baseline → spike during disk fill → zero post-recovery  
**Pass Criteria:** No write errors after recovery

---

### Query C3: Application Error Rate (Correlate with Disk)
```kusto
requests
| where timestamp > ago(15m)
| where cloud_RoleName == "app" or cloud_RoleName == "payment-service"
| summarize 
    ErrorRate = sum(iff(success == false, 1, 0)) * 100.0 / count(),
    ErrorCount = sum(iff(success == false, 1, 0))
    by bin(timestamp, 1m)
| render timechart
```
**Expected:** 0% baseline → spike during disk fill → 0% post-recovery  
**Pass Criteria:** Error rate returns to 0% within 30 seconds of recovery

---

---

## SCENARIO D: NETWORK ROUTING MISCONFIGURATION

### Query D1: Database Connection Latency (App to DB Network Latency)
```kusto
requests
| where timestamp > ago(15m)
| where name contains "db" or name contains "database" or name contains "query"
| summarize 
    AvgLatency = avg(duration),
    P95Latency = percentile(duration, 95),
    FailureCount = sum(iff(success == false, 1, 0))
    by bin(timestamp, 30s)
| render timechart
```
**Expected:** Baseline <100ms → timeout/30000ms during block → <100ms recovery  
**Pass Criteria:** All queries succeed on first attempt post-recovery (<2s latency)

---

### Query D2: Network Connection Timeouts
```kusto
exceptions
| where timestamp > ago(15m)
| where message contains "timeout" 
    or message contains "connection refused"
    or message contains "unreachable"
| summarize TimeoutCount = count() by bin(timestamp, 1m)
| render barchart
```
**Expected:** Zero baseline → spike during NSG block → zero post-recovery  
**Pass Criteria:** No connection timeouts within 10 seconds of NSG rule deletion

---

### Query D3: Dependency Health (App to DB)
```kusto
dependencies
| where target contains "10.0.2.10" or target contains "postgres" or target contains "labdb"
| where timestamp > ago(15m)
| summarize 
    AvgDuration = avg(duration),
    SuccessRate = sum(iff(success == true, 1, 0)) * 100.0 / count()
    by bin(timestamp, 30s), type
| render timechart
```
**Expected:** Baseline 100% success → 0% success during block → 100% recovery  
**Pass Criteria:** Success rate = 100% within 30 seconds of NSG propagation

---

---

## SCENARIO E: WINDOWS IIS SERVICE FAILURE

### Query E1: IIS HTTP Response Codes (Service Down Detection)
```kusto
requests
| where timestamp > ago(15m)
| where cloud_RoleName contains "win" or cloud_RoleName contains "reporting"
| summarize 
    HTTP_200 = sum(iff(resultCode == "200", 1, 0)),
    HTTP_500 = sum(iff(resultCode == "500", 1, 0)),
    HTTP_503 = sum(iff(resultCode == "503", 1, 0)),
    Timeouts = sum(iff(resultCode == "0" or duration > 30000, 1, 0)),
    TotalRequests = count()
    by bin(timestamp, 1m)
| render timechart
```
**Expected:** 100% 200s baseline → spike of 500s/timeouts during service stop → 100% 200s recovery  
**Pass Criteria:** All requests 200 status within 10 seconds of Start-Service

---

### Query E2: Windows Application Crash Detection
```kusto
customMetrics
| where name == "iis_apppool_crashes" or name == "w3svc_restarts"
| where timestamp > ago(15m)
| summarize CrashCount = sum(value) by bin(timestamp, 1m)
| render barchart
```
**Expected:** Zero baseline → zero during stop (expected) → zero post-start  
**Pass Criteria:** AppPool runs stably (no crashes) after recovery

---

### Query E3: Response Time Recovery (IIS Availability)
```kusto
requests
| where timestamp > ago(15m)
| where cloud_RoleName contains "reporting" or cloud_RoleName contains "iis"
| summarize 
    AvgResponseTime = avg(duration),
    SuccessRate = sum(iff(success == true, 1, 0)) * 100.0 / count()
    by bin(timestamp, 30s)
| render timechart
```
**Expected:** Baseline <500ms, 100% success → no response during stop → <500ms, 100% recovery  
**Pass Criteria:** Response time <1000ms and success rate = 100% within 10 seconds of Start-Service

---

---

## CROSS-SCENARIO: Overall Test Health

### Query: All Errors During Test Window
```kusto
exceptions
| where timestamp between (ago(20m) .. now())
| summarize 
    TotalErrors = count(),
    UniqueTypes = dcount(type)
    by bin(timestamp, 1m)
| render barchart
```
**Expected:** Baseline ~0–2 errors/min → spike during affected scenario → return to baseline  
**Pass Criteria:** Post-recovery error rate = pre-test baseline

---

### Query: Performance Degradation Index
```kusto
requests
| where timestamp between (ago(20m) .. now())
| extend 
    DegradedRequest = case(
        duration > 1000, "Slow",
        success == false, "Failed",
        "Normal"
    )
| summarize 
    DegradedPercent = sum(iff(DegradedRequest != "Normal", 1, 0)) * 100.0 / count(),
    FailurePercent = sum(iff(success == false, 1, 0)) * 100.0 / count()
    by bin(timestamp, 1m)
| render timechart
```
**Expected:** Baseline 0–2% degradation → spike to 50–100% during test → <5% post-recovery  
**Pass Criteria:** Degradation returns to baseline within 5 minutes

---

### Query: Resource Utilization Snapshot
```kusto
performanceCounters
| where timestamp > ago(5m)
| where counterName in ("% Processor Time", "% Committed Bytes In Use", "Available MBytes")
| summarize 
    Value = avg(value)
    by cloud_RoleInstance, counterName
| render table
```
**Expected:** CPU <10%, Memory <70%, Disk >20% free across all VMs  
**Pass Criteria:** All metrics within healthy ranges post-recovery

---

---

## Setup Instructions for Continuous Monitoring

### 1. Create Custom Metrics (If Not Already Sending)
Add to your application code to track DB-specific metrics:

```csharp
// C# / .NET example
var client = new TelemetryClient();

// Track active DB connections
client.GetMetric("db_connections_active").TrackValue(connectionPool.ActiveCount);

// Track DB query duration
client.TrackDependency("PostgreSQL", "SELECT", DateTime.UtcNow - queryStart, success: true);

// Track disk write failures
if (writeException?.Message.Contains("ENOSPC") == true) {
    client.TrackEvent("disk_write_failure");
}
```

### 2. Set Up Alerts (Azure Portal)
- **Alert A:** API latency > 1000ms for >30s → Severity 3 (warning)
- **Alert B:** DB connection count > 18 → Severity 2 (error)
- **Alert C:** Free disk space < 15% → Severity 2 (error)
- **Alert D:** DB query timeout count > 5 in 1m → Severity 1 (critical)
- **Alert E:** IIS HTTP 5xx > 10% in 1m → Severity 1 (critical)

### 3. Export Query Results for Test Report
```kusto
// Run after test, export CSV
requests
| where timestamp between (datetime(2026-06-16T10:00:00Z) .. datetime(2026-06-16T11:00:00Z))
| project timestamp, name, duration, success, resultCode
| order by timestamp desc
```

---

## Dashboard Template (Azure Portal)

Create a pinned dashboard with these tiles:

```
┌─────────────────────┬─────────────────────┬─────────────────────┐
│ API Latency (P95)   │ DB Connection Count │ Disk Free %         │
│ (Query A1)          │ (Query B1)          │ (Query C1)          │
└─────────────────────┴─────────────────────┴─────────────────────┘
┌─────────────────────┬─────────────────────┬─────────────────────┐
│ CPU Utilization     │ Error Rate          │ IIS HTTP 2xx %      │
│ (Query A2)          │ (Overall health)    │ (Query E1)          │
└─────────────────────┴─────────────────────┴─────────────────────┘
```

---

## Interpreting Results

| Metric | Baseline | During Test | Recovery Target | Indicates |
|--------|----------|-------------|-----------------|-----------|
| API Latency (P95) | <500ms | 1000–2000ms | <500ms in 30s | Scenario A working |
| DB Connections | 5–10 | 20+ | <15 in 10s | Scenario B working |
| Disk Free % | 85% | 20% | 85% in 5s | Scenario C working |
| DB Query Success | 100% | 0% | 100% in 30s | Scenario D working |
| HTTP 2xx % | 100% | 0% | 100% in 10s | Scenario E working |

---

**KQL Queries Version:** 1.0  
**Last Updated:** 2026-06-16  
**Application Insights Resource:** [Your App Insights Name]
