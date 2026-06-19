# Azure Environment Resilience Test Plan
**Environment:** rg-ailab-savitha (eastus)  
**Last Updated:** 2026-06-16  
**Test Lead:** Senior Cloud Resilience Engineer  
**All Times UTC**  
**Terraform Source:** main.tf + cloud-init-db.yaml

---

## Infrastructure Reference
| Component | VM Size | RAM | Private IP | OS / Service |
|-----------|---------|-----|-----------|--------------|
| **vm-app** | Standard_B1ms | 2 GB | 10.0.1.10 | Ubuntu 22.04 — payment service (Java, -Xmx4g) |
| **vm-db** | Standard_B1ms | 2 GB | 10.0.2.10 | Ubuntu 22.04 — PostgreSQL 14, max_connections=20 |
| **vm-win** | Standard_B1s | 2 GB | 10.0.1.20 | Windows Server 2022 — IIS reporting service |
| **Azure Bastion** | Basic SKU | — | 10.0.3.0/27 | Only remote access path |
| **Storage** | Standard LRS | — | — | Boot diags, soft-delete 7 days |

**Auto-shutdown schedule (from Terraform):**
- vm-app: 17:00 UTC  |  vm-db: 17:15 UTC  |  vm-win: 17:00 UTC

> WARNING: User brief states 20:00 UTC shutdown; Terraform code sets 17:00 UTC.
> All test windows must end by 16:30 UTC to avoid auto-shutdown mid-scenario.

---

## CRITICAL PRE-TEST FINDINGS

### FINDING 1 — Java Heap Overcommit (BLOCKER)
`-Xmx4g` is configured on vm-app (Standard_B1ms = 2 GB RAM).
The JVM cannot reserve a 4 GB heap on a 2 GB host. On Linux with default overcommit,
the process may start but will be killed by the OOM killer at first significant allocation.
**The payment service is likely non-functional today.** Scenario A tests this directly.
**Fix:** Change to `-Xmx1g` (leaves ~1 GB for OS, JVM metaspace, and native threads).

### FINDING 2 — vm-db Has No SSH Ingest Rule (OPERATIONAL GAP)
`nsg-db` contains only one rule: AllowPostgres (port 5432 from 10.0.1.0/24).
There is **no rule permitting SSH (port 22) from the Bastion subnet (10.0.3.0/27)**.
Azure NSG default action is DenyAllInbound (priority 65500).
**Result: Azure Bastion CANNOT SSH to vm-db.** All database-tier commands in this plan
use `az vm run-command invoke` as the sole management path.

### FINDING 3 — vm-win Memory Near Limit
Standard_B1s has 2 GB RAM. Terraform comments note a p95 workset of ~1.9 GB.
Any memory spike (IIS worker recycle, log flush) can trigger the Windows OOM killer.
Scenario J tests this boundary.

### FINDING 4 — No Disk Backup Policy
OS disks use Standard_LRS with no Azure Backup vault configured.
Soft-delete covers only blob storage (7 days). A VM OS disk corruption event has no
managed recovery path other than rebuilding from the source image.

### FINDING 5 — Single-Instance Payment Path
No load balancer, no availability zone pinning, no standby instance.
Any compute failure on vm-app = full payment service outage.

---

## Access Command Reference

```bash
# PATH A: SSH via Bastion to vm-app (app subnet only — nsg-app has SSH rule)
az network bastion ssh \
  --name bastion-ailab \
  --resource-group rg-ailab-savitha \
  --target-ip-address 10.0.1.10 \
  --auth-type password \
  --username labadmin

# PATH B: az vm run-command (REQUIRED for vm-db — nsg-db has no SSH rule)
az vm run-command invoke \
  --resource-group rg-ailab-savitha \
  --name vm-db \
  --command-id RunShellScript \
  --scripts "COMMAND_HERE"

# PATH C: RDP via Bastion to vm-win
az network bastion rdp \
  --name bastion-ailab \
  --resource-group rg-ailab-savitha \
  --target-ip-address 10.0.1.20
```

---

# SCENARIO A: Java Heap Misconfiguration — JVM OOM on Payment Service

**Failure type:** APPLICATION
**Description:** The payment service JVM is configured with `-Xmx4g` on a host with 2 GB RAM.
This is a pre-existing misconfiguration. The Linux OOM killer terminates the JVM when it
attempts to commit pages for the 4 GB heap. This scenario validates the exact failure mode
and confirms the safe heap ceiling for this VM size.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-app | JVM killed; payment service completely down | CRITICAL |
| vm-db | Idle; no connections from dead JVM | NONE |
| vm-win | No impact | NONE |

### GO/NO-GO CHECK
```bash
# Via Bastion SSH on vm-app
ps aux | grep java | grep -v grep | grep -oE '\-Xmx[0-9]+[gGmM]'
# Expected: -Xmx4g (confirms misconfiguration is live)

free -m
# Total should be ~2048 MB; if JVM is running, MemFree will be near 0

sudo dmesg | grep -i "oom\|killed process" | tail -5
# Any output = JVM has already been killed in production
```

### TRIGGER
```bash
# Via Bastion SSH on vm-app
# Test the heap allocation directly — no service disruption
java -Xmx4g -version 2>&1
# Expected: java.lang.OutOfMemoryError or killed with signal 9

# If payment service is systemd-managed, trigger by restarting with bad flag:
sudo systemctl restart payment-service
sleep 10
sudo systemctl status payment-service
# Expected: Active: failed  ExitCode=killed  Signal=KILL

sudo dmesg | grep -i "oom\|killed" | tail -5
```

### EXPECTED IMPACT
- vm-app: JVM exits immediately; port 8080 stops responding; health probe fails
- Payment API: connection refused or HTTP 502 from any upstream caller
- PostgreSQL: zero new connections; existing idle connections may time out

### RECOVERY
```bash
# Via Bastion SSH on vm-app
# Lower JVM heap to safe value for 2 GB RAM
sudo sed -i 's/-Xmx4g/-Xmx1g/g' /etc/systemd/system/payment-service.service
# OR if stored in an environment file:
sudo sed -i 's/JAVA_OPTS=.*$/JAVA_OPTS=-Xmx1g -Xms256m/' /etc/payment-service/env

sudo systemctl daemon-reload
sudo systemctl start payment-service
sleep 8
sudo systemctl status payment-service | grep -E "Active:|Main PID"
# Expected: Active: active (running)
```

### VALIDATION
```bash
pid=$(pgrep -f payment-service)
[ -n "$pid" ] && echo "JVM running PID=$pid" || { echo "JVM not running"; exit 1; }
jvm_heap=$(ps -p "$pid" -o args= | grep -oE '\-Xmx[0-9]+[gGmM]')
[ "$jvm_heap" = "-Xmx1g" ] && echo "PASS: Heap corrected to $jvm_heap" || echo "FAIL: Heap is $jvm_heap"
curl -s -o /dev/null -w "HTTP %{http_code}\n" http://localhost:8080/health
# Expected: HTTP 200
```

**RTO target:** 3 minutes

---

# SCENARIO B: PostgreSQL Service Crash — Graceful Shutdown

**Failure type:** DATABASE
**Description:** PostgreSQL daemon stopped via `systemctl stop` (SIGTERM Fast Shutdown).
Active queries receive cancellation, connections close, checkpoint occurs, process exits cleanly.
Most common real-world DB failure pattern. Tests how the payment service handles unexpected
but clean DB connection drop.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-db | PostgreSQL offline; port 5432 closed | CRITICAL |
| vm-app | All DB queries fail immediately; payment processing halts | HIGH |
| vm-win | No direct DB dependency | NONE |

### GO/NO-GO CHECK
```bash
# PATH B — az vm run-command on vm-db (SSH not available via Bastion)
az vm run-command invoke \
  --resource-group rg-ailab-savitha \
  --name vm-db \
  --command-id RunShellScript \
  --scripts "
    systemctl is-active postgresql && echo 'READY: PostgreSQL active'
    sudo -u postgres psql -c 'SELECT count(*) AS connections FROM pg_stat_activity;'
  "
# Expected: active; connections <= 15
```

### TRIGGER
```bash
az vm run-command invoke \
  --resource-group rg-ailab-savitha \
  --name vm-db \
  --command-id RunShellScript \
  --scripts "
    echo 'Stopping PostgreSQL at: '\$(date -u)
    sudo systemctl stop postgresql
    systemctl is-active postgresql
    ss -tlnp | grep 5432 || echo 'Port 5432 closed (expected)'
  "
```

### EXPECTED IMPACT
- vm-db: Port 5432 immediately closed; all active connections receive EOF
- vm-app: In-flight SQL receives `server closed the connection unexpectedly`; new attempts get `Connection refused`; transactions roll back at app level
- Recovery is clean — no WAL replay required

### RECOVERY
```bash
az vm run-command invoke \
  --resource-group rg-ailab-savitha \
  --name vm-db \
  --command-id RunShellScript \
  --scripts "
    sudo systemctl start postgresql
    sleep 3
    systemctl is-active postgresql
    sudo -u postgres psql -c 'SELECT pg_postmaster_start_time();'
  "
# Expected: active; startup timestamp within last 10 seconds
```

### VALIDATION
```bash
# Via Bastion SSH on vm-app
timeout 5 bash -c "psql -h 10.0.2.10 -U labuser -d labdb -c 'SELECT NOW();'" \
  && echo "PASS: DB reachable from vm-app" || echo "FAIL: DB still unreachable"
```

**RTO target:** 2 minutes

---

# SCENARIO C: PostgreSQL Dirty Crash — SIGKILL + WAL Crash Recovery

**Failure type:** DATABASE
**Description:** PostgreSQL master process killed with SIGKILL (signal 9), bypassing graceful
shutdown. Simulates kernel OOM kill, host power loss, or Azure forced VM restart. PostgreSQL
must perform crash recovery from WAL on next start. Tests WAL integrity and whether the
payment service handles dirty-disconnect errors.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-db | PostgreSQL killed instantly; WAL replay required on restart | CRITICAL |
| vm-app | Active queries terminated mid-execution; in-flight transactions lost | HIGH |
| Data | No loss of committed transactions (WAL guarantees durability) | SAFE |

### GO/NO-GO CHECK
```bash
az vm run-command invoke \
  --resource-group rg-ailab-savitha \
  --name vm-db \
  --command-id RunShellScript \
  --scripts "
    systemctl is-active postgresql || { echo 'ABORT: PostgreSQL not running'; exit 1; }
    sudo -u postgres psql -c 'CHECKPOINT;'
    echo 'READY: Checkpoint complete — minimises WAL replay time after crash'
  "
```

### TRIGGER
```bash
az vm run-command invoke \
  --resource-group rg-ailab-savitha \
  --name vm-db \
  --command-id RunShellScript \
  --scripts "
    PG_PID=\$(cat /var/run/postgresql/*.pid 2>/dev/null | head -1)
    [ -z \"\$PG_PID\" ] && PG_PID=\$(pgrep -x postgres | head -1)
    echo \"Killing PostgreSQL master PID: \$PG_PID with SIGKILL at \$(date -u)\"
    sudo kill -9 \$PG_PID
    sleep 1
    systemctl is-active postgresql
    ss -tlnp | grep 5432 || echo 'Port 5432 closed (expected)'
  "
```

### EXPECTED IMPACT
- vm-db: PostgreSQL exits immediately; data directory inconsistent; WAL replay required on start
- vm-app: Connections receive `server terminated abnormally`; app should surface 503 or retry
- Startup: crash recovery replays WAL since last checkpoint; typically 5–30 seconds

### RECOVERY
```bash
az vm run-command invoke \
  --resource-group rg-ailab-savitha \
  --name vm-db \
  --command-id RunShellScript \
  --scripts "
    sudo systemctl start postgresql
    for i in \$(seq 1 30); do
      systemctl is-active postgresql --quiet && {
        echo 'PostgreSQL recovered'
        sudo -u postgres psql -c 'SELECT pg_postmaster_start_time();'
        break
      }
      echo \"Waiting for crash recovery... (\$i/30)\"
      sleep 2
    done
  "
```

### VALIDATION
```bash
# Via Bastion SSH on vm-app
for i in 1 2 3 4 5; do
  result=$(PGPASSWORD='Lab@2024!' psql -h 10.0.2.10 -U labuser -d labdb \
    -c "SELECT 'RECOVERED' AS status;" 2>&1)
  echo "$result" | grep -q "RECOVERED" && { echo "PASS: DB recovered on attempt $i"; break; }
  echo "Attempt $i — waiting..."
  sleep 3
done
```

**RTO target:** 3 minutes (WAL crash recovery on B1ms SSD: ~30 seconds)

---

# SCENARIO D: PostgreSQL Connection Pool Exhaustion

**Failure type:** DATABASE
**Description:** PostgreSQL `max_connections=20` (set in cloud-init-db.yaml) is extremely low.
A connection leak — one connection per request thread, missing close() in a finally block, or a
long-running transaction — fills the pool. New connection attempts receive:
`FATAL: sorry, too many clients already`. The payment service cannot execute any queries.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-db | Healthy but rejecting new connections | HIGH |
| vm-app | Cannot open DB sessions; payment API returns 503; connection timeout errors | CRITICAL |
| vm-win | No dependency | NONE |

### GO/NO-GO CHECK
```bash
# Via Bastion SSH on vm-app
PGPASSWORD='Lab@2024!' psql -h 10.0.2.10 -U labuser -d labdb \
  -c "SELECT count(*) AS active_connections FROM pg_stat_activity;"
# Expected: <= 10 connections — safe to proceed
# If >= 18, investigate before running test
```

### TRIGGER
```bash
# Via Bastion SSH on vm-app — open 22 long-running connections to saturate pool
cat > /tmp/hold_conn.sh << 'SCRIPT'
#!/usr/bin/env bash
for i in $(seq 1 22); do
  PGPASSWORD='Lab@2024!' psql -h 10.0.2.10 -U labuser -d labdb \
    -c "SELECT pg_sleep(300);" &>/dev/null &
  sleep 0.05
done
echo "22 holding connections launched"
SCRIPT
bash /tmp/hold_conn.sh

sleep 2
# Confirm pool is full — this command itself should fail:
PGPASSWORD='Lab@2024!' psql -h 10.0.2.10 -U labuser -d labdb \
  -c "SELECT count(*) FROM pg_stat_activity;" 2>&1
# Expected: FATAL: sorry, too many clients already
```

### EXPECTED IMPACT
- vm-db: `pg_stat_activity` at 20-row ceiling; new connections rejected at protocol level
- vm-app: Payment requests fail; Java connection pool logs `PSQLException: FATAL: sorry, too many clients already`

### RECOVERY
```bash
# Via Bastion SSH on vm-app
# Kill the holding background processes from this shell
kill $(jobs -p) 2>/dev/null
pkill -f "pg_sleep" 2>/dev/null
sleep 3
PGPASSWORD='Lab@2024!' psql -h 10.0.2.10 -U labuser -d labdb \
  -c "SELECT count(*) FROM pg_stat_activity;"
# Expected: drops to <= 5
```

### VALIDATION
```bash
conn_count=$(PGPASSWORD='Lab@2024!' psql -h 10.0.2.10 -U labuser -d labdb \
  -t -c "SELECT count(*) FROM pg_stat_activity;" 2>/dev/null | tr -d ' ')
echo "Active connections: $conn_count / 20"
[ "$conn_count" -le 10 ] && echo "PASS" || echo "FAIL: Still elevated"

time PGPASSWORD='Lab@2024!' psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT NOW();"
# Expected: < 0.5 seconds
```

**RTO target:** 1 minute

---

# SCENARIO E: App-to-DB Network Partition via NSG Rule Injection

**Failure type:** NETWORK
**Description:** A Deny NSG rule is injected into `nsg-db` at priority 90, above the existing
AllowPostgres (priority 100), blocking all TCP from app subnet (10.0.1.0/24) to port 5432.
Simulates a misconfigured firewall change, network policy deployment error, or accidental
rule insertion during an infrastructure pipeline run. Queries time out silently (no TCP RST).

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-app | DB queries time out silently; payment processing halted | CRITICAL |
| vm-db | PostgreSQL healthy; zero inbound connections from app subnet | HIGH |
| vm-win | No impact | NONE |

### GO/NO-GO CHECK
```bash
# From Azure Cloud Shell or local az CLI
az network nsg rule list \
  --resource-group rg-ailab-savitha \
  --nsg-name nsg-db \
  --query "[?priority < \`100\`]" -o table
# Expected: empty — no high-priority deny rules

az vm run-command invoke \
  --resource-group rg-ailab-savitha --name vm-app \
  --command-id RunShellScript \
  --scripts "timeout 3 bash -c 'cat /dev/null > /dev/tcp/10.0.2.10/5432' && echo 'PORT OPEN' || echo 'PORT CLOSED'"
# Expected: PORT OPEN
```

### TRIGGER
```bash
az network nsg rule create \
  --resource-group rg-ailab-savitha \
  --nsg-name nsg-db \
  --name "RESILIENCE-TEST-DenyApp" \
  --priority 90 \
  --direction Inbound \
  --access Deny \
  --protocol Tcp \
  --source-address-prefixes "10.0.1.0/24" \
  --destination-port-ranges 5432 \
  --description "RESILIENCE TEST - remove after Scenario E completes"

echo "Rule injected. Waiting 20s for NSG propagation..."
sleep 20

az vm run-command invoke \
  --resource-group rg-ailab-savitha --name vm-app \
  --command-id RunShellScript \
  --scripts "timeout 5 bash -c 'cat /dev/null > /dev/tcp/10.0.2.10/5432' && echo 'OPEN (not propagated)' || echo 'BLOCKED (expected)'"
```

### EXPECTED IMPACT
- vm-app: TCP SYN dropped silently; connections hang until timeout (~60–120s); payment service surfaces `connection timed out` after its connect-timeout expires
- vm-db: PostgreSQL has no awareness of the block; zero new connections in pg_log

### RECOVERY
```bash
az network nsg rule delete \
  --resource-group rg-ailab-savitha \
  --nsg-name nsg-db \
  --name "RESILIENCE-TEST-DenyApp" \
  --yes

echo "Rule removed. Waiting 15s for NSG propagation..."
sleep 15
```

### VALIDATION
```bash
rule_check=$(az network nsg rule show \
  --resource-group rg-ailab-savitha --nsg-name nsg-db \
  --name "RESILIENCE-TEST-DenyApp" 2>&1)
echo "$rule_check" | grep -q "not found\|ResourceNotFound" \
  && echo "PASS: Blocking rule removed" || echo "FAIL: Rule still present"

az vm run-command invoke \
  --resource-group rg-ailab-savitha --name vm-app \
  --command-id RunShellScript \
  --scripts "
    timeout 3 bash -c 'cat /dev/null > /dev/tcp/10.0.2.10/5432' && echo 'PASS: Port open' || echo 'FAIL: Still blocked'
    PGPASSWORD='Lab@2024!' psql -h 10.0.2.10 -U labuser -d labdb -c 'SELECT NOW();'
  "
```

**RTO target:** 2 minutes (NSG delete + 30-second propagation)

---

# SCENARIO F: vm-app OS Disk Exhaustion

**Failure type:** COMPUTE / STORAGE
**Description:** The vm-app OS disk is 30 GB Standard_LRS. Unrotated Java GC logs, heap
dumps triggered by OOM, or large transaction log files can silently fill the disk. When df shows
100% on `/`, all writes fail with ENOSPC. The payment service cannot write transaction records,
commit to temp directories, or create lock files. Most common silent killer of Java services.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-app | All local writes fail; JVM aborts on next GC log write; systemd journal stops | CRITICAL |
| vm-db | Separate disk; unaffected | NONE |
| Boot diagnostics | Azure Diagnostics extension may fail to ship logs | MEDIUM |

### GO/NO-GO CHECK
```bash
# Via Bastion SSH on vm-app
df -h /
# Expected: Used < 50%
# If Used > 60%, do NOT run this test without cleaning up first

du -sh /var/log/* 2>/dev/null | sort -rh | head -10
```

### TRIGGER
```bash
# Via Bastion SSH on vm-app
# Use fallocate — instantaneous, reserves space without writing data
avail_kb=$(df / | tail -1 | awk '{print $4}')
fill_kb=$(( avail_kb - 2097152 ))   # leave 2 GB free
fill_gb=$(( fill_kb / 1024 / 1024 ))
echo "Allocating ~${fill_gb}GB fill file (leaving 2GB free)"

sudo fallocate -l ${fill_kb}K /tmp/DISK_FILL_SCENARIO_F.bin
df -h /   # verify ~93%+ full

# Confirm ENOSPC on next write
dd if=/dev/zero of=/tmp/write_test.bin bs=1M count=1 2>&1 \
  | grep -i "no space\|enospc" && echo "ENOSPC confirmed" || echo "Write still succeeded"
```

### EXPECTED IMPACT
- vm-app: Write-dependent operations fail: Java GC logs, log4j/logback appenders, heap dumps, JVM crash reports
- systemd journal stops accepting entries when disk < 15% free
- PostgreSQL on vm-db: **not affected** (separate VM disk)

### RECOVERY
```bash
# Via Bastion SSH on vm-app
sudo rm -f /tmp/DISK_FILL_SCENARIO_F.bin
df -h /
# Optionally restart app if it crashed
sudo systemctl restart payment-service 2>/dev/null || true
```

### VALIDATION
```bash
used_pct=$(df / | tail -1 | awk '{print $5}' | tr -d '%')
[ "$used_pct" -lt 50 ] \
  && echo "PASS: Disk ${used_pct}% used" \
  || { echo "FAIL: Disk still ${used_pct}% used"; exit 1; }

echo "write_test" > /tmp/recovery_write_test.txt \
  && { rm /tmp/recovery_write_test.txt; echo "PASS: Write succeeds"; } \
  || { echo "FAIL: Write still failing"; exit 1; }
```

**RTO target:** 1 minute

---

# SCENARIO G: Auto-Shutdown Window — Transactions In-Flight

**Failure type:** COMPUTE
**Description:** Azure DevTest auto-shutdown sends ACPI shutdown to vm-app at 17:00 UTC
(from Terraform — not 20:00 as documented in the project brief; verify and reconcile).
The VM OS has ~5 minutes to gracefully stop all services before Azure forces off.
This scenario validates whether the payment service handles SIGTERM properly:
completing in-flight transactions, refusing new ones, draining connections, and leaving
PostgreSQL in a consistent state.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-app | Receives SIGTERM; should drain and exit; if SIGTERM unhandled: SIGKILL after OS timeout | HIGH |
| vm-db | In-flight transactions either commit or rollback per PostgreSQL protocol | MEDIUM |
| vm-win | Auto-shutdown fires simultaneously; no cross-dependency | LOW |

### GO/NO-GO CHECK
```bash
# Via Bastion SSH on vm-app
sudo systemctl cat payment-service 2>/dev/null \
  | grep -E "TimeoutStopSec|KillSignal|KillMode"
# Healthy pattern: TimeoutStopSec=30+; KillMode=control-group

# Check for long-running transactions on DB
az vm run-command invoke \
  --resource-group rg-ailab-savitha --name vm-db \
  --command-id RunShellScript \
  --scripts "
    sudo -u postgres psql -c \"
      SELECT pid, state, query_start, query
      FROM pg_stat_activity
      WHERE state != 'idle'
        AND query_start < NOW() - INTERVAL '10 seconds';
    \"
  "
# Expected: zero rows
```

### TRIGGER
```bash
# Via Bastion SSH on vm-app
# Simulate shutdown signal to the payment service only (NOT the OS — fully reversible)
echo "SIGTERM sent at: $(date -u)"
sudo systemctl stop payment-service
```

### EXPECTED IMPACT
- **Correct behaviour:** Service stops within TimeoutStopSec; all pending transactions complete or roll back; zero dirty connections left in PostgreSQL
- **Incorrect behaviour:** systemd sends SIGKILL after 90 seconds; in-flight transactions aborted; PostgreSQL sessions remain until TCP keepalive times out (up to 7200 seconds by default)

### RECOVERY
```bash
# Via Bastion SSH on vm-app
sudo systemctl start payment-service
sleep 8
sudo systemctl status payment-service | grep -E "Active:|PID"
# Expected: Active: active (running)
```

### VALIDATION
```bash
# Via Bastion SSH on vm-app
sudo systemctl is-active payment-service \
  && echo "PASS: payment-service active" \
  || { echo "FAIL: payment-service not active"; exit 1; }

# Confirm DB has no zombie connections from the stopped service
az vm run-command invoke \
  --resource-group rg-ailab-savitha --name vm-db \
  --command-id RunShellScript \
  --scripts "
    sudo -u postgres psql -c \"
      SELECT count(*) AS zombie_sessions
      FROM pg_stat_activity
      WHERE client_addr = '10.0.1.10'
        AND state = 'idle in transaction';
    \"
  "
# Expected: 0

curl -s -o /dev/null -w "HTTP %{http_code}\n" http://localhost:8080/health
# Expected: HTTP 200
```

**RTO target:** 2 minutes

---

# SCENARIO H: Windows IIS Application Pool Crash

**Failure type:** APPLICATION
**Description:** The IIS DefaultAppPool crashes (memory violation, unhandled exception,
or 5xx threshold). IIS recycles AppPools automatically but the recycle window leaves the
reporting service unavailable for 5–15 seconds. This scenario tests the full stop-to-recovery
path and whether Windows Event Viewer captures the crash correctly.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-win | IIS AppPool stopped; HTTP port 80 returns 503 | HIGH |
| vm-app | No dependency on vm-win | NONE |
| vm-db | No dependency | NONE |

### GO/NO-GO CHECK
```powershell
az vm run-command invoke `
  --resource-group rg-ailab-savitha --name vm-win `
  --command-id RunPowerShellScript `
  --scripts "
    Get-Service W3SVC | Select-Object Status,DisplayName
    Import-Module WebAdministration
    Get-WebAppPoolState -Name 'DefaultAppPool'
    (Invoke-WebRequest http://localhost/ -UseBasicParsing -ErrorAction SilentlyContinue).StatusCode
  "
# Expected: Running; Started; 200
```

### TRIGGER
```powershell
az vm run-command invoke `
  --resource-group rg-ailab-savitha --name vm-win `
  --command-id RunPowerShellScript `
  --scripts "
    Import-Module WebAdministration
    Stop-WebAppPool -Name 'DefaultAppPool'
    Write-Host ('AppPool stopped at: ' + (Get-Date).ToUniversalTime().ToString('HH:mm:ss UTC'))
    Get-WebAppPoolState -Name 'DefaultAppPool'
  "
```

### EXPECTED IMPACT
- vm-win: DefaultAppPool in Stopped state; w3wp.exe terminates; port 80 returns 503
- Windows Event Log: EventID 5002 (Application pool disabled)
- Bastion RDP: remains fully functional

### RECOVERY
```powershell
az vm run-command invoke `
  --resource-group rg-ailab-savitha --name vm-win `
  --command-id RunPowerShellScript `
  --scripts "
    Import-Module WebAdministration
    Start-WebAppPool -Name 'DefaultAppPool'
    Start-Sleep -Seconds 5
    Get-WebAppPoolState -Name 'DefaultAppPool'
    (Invoke-WebRequest http://localhost/ -UseBasicParsing -ErrorAction SilentlyContinue).StatusCode
  "
```

### VALIDATION
```powershell
az vm run-command invoke `
  --resource-group rg-ailab-savitha --name vm-win `
  --command-id RunPowerShellScript `
  --scripts "
    Import-Module WebAdministration
    \$pool = Get-WebAppPoolState -Name 'DefaultAppPool'
    if (\$pool.Value -eq 'Started') { Write-Host 'PASS: AppPool Started' }
    else { Write-Host ('FAIL: AppPool state: ' + \$pool.Value); exit 1 }
    \$r = Invoke-WebRequest http://localhost/ -UseBasicParsing -ErrorAction SilentlyContinue
    if (\$r.StatusCode -eq 200) { Write-Host 'PASS: HTTP 200 confirmed' }
    else { Write-Host ('FAIL: HTTP ' + \$r.StatusCode); exit 1 }
    \$w = Get-Process w3wp -ErrorAction SilentlyContinue
    Write-Host ('IIS worker PID: ' + \$w.Id + ' RAM: ' + [math]::Round(\$w.WorkingSet64/1MB) + 'MB')
  "
```

**RTO target:** 90 seconds

---

# SCENARIO I: CPU Credit Depletion on Burstable vm-app (Standard_B1ms)

**Failure type:** COMPUTE
**Description:** Standard_B1ms earns CPU credits at 10% of 1 vCPU baseline. When a payment
batch job or GC cycle exhausts the credit bank, the VM is throttled to 10% vCPU. Java GC
pauses that normally take 50 ms extend to 500 ms+; connection timeouts cascade.
This test burns credits to the low-threshold and observes service degradation.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-app | CPU throttled to 10% baseline; GC pauses 10x longer; API latency spikes | HIGH |
| vm-db | Indirect: longer-running queries from throttled app; connection hold time increases | LOW |
| vm-win | No impact | NONE |

### GO/NO-GO CHECK
```bash
# Via Bastion SSH on vm-app
top -b -n 1 | grep "Cpu(s)"
# Expected: idle > 80% before test

# Check credit balance via Azure Metrics (from az CLI)
az monitor metrics list \
  --resource $(az vm show -g rg-ailab-savitha -n vm-app --query id -o tsv) \
  --metric "CPU Credits Remaining" \
  --interval PT1M \
  --output table 2>/dev/null | tail -3
# If credits < 20, VM is already near throttle — do not run
```

### TRIGGER
```bash
# Via Bastion SSH on vm-app
sudo apt-get install -y stress-ng 2>/dev/null
sudo stress-ng --cpu 1 --cpu-load 90 --timeout 480s &
STRESS_PID=$!
echo "$STRESS_PID" | sudo tee /tmp/stress_scenario_i.pid
echo "Credit drain running for 480s max. Monitor: watch 'top -b -n 1 | grep Cpu'"
```

### EXPECTED IMPACT
- CPU throttled to baseline 10% when credit bank reaches zero (~5–10 minutes of 90% load)
- Java GC Full events extend; OOM cascade possible if combined with Finding 1
- stress-ng auto-expires at 480 seconds as a safety net

### RECOVERY
```bash
sudo kill $(cat /tmp/stress_scenario_i.pid) 2>/dev/null
sudo killall stress-ng 2>/dev/null
sudo rm -f /tmp/stress_scenario_i.pid
sleep 5
top -b -n 1 | grep "Cpu(s)"
# CPU returns to < 10% immediately after stress-ng killed
# Credit bank replenishment: full recovery ~10 hours; normal operation ~15 minutes
```

### VALIDATION
```bash
pgrep stress-ng && echo "FAIL: stress-ng still running" || echo "PASS: stress-ng stopped"

for i in 1 2 3; do
  cpu_idle=$(top -b -n 1 | grep "Cpu(s)" | awk '{print $8}' | tr -d '%id,')
  echo "CPU idle: ${cpu_idle}%"
  sleep 2
done
# Expected: idle > 80% within 30 seconds

curl -s -o /dev/null -w "HTTP %{http_code} in %{time_total}s\n" http://localhost:8080/health
# Expected: HTTP 200 in < 1.0s
```

**RTO target:** 2 minutes (process kill + GC normalisation)

---

# SCENARIO J: vm-win Memory Pressure — Near-Limit Workset

**Failure type:** COMPUTE
**Description:** Standard_B1s (vm-win) has 2 GB RAM. Terraform comments note the p95 workset
is ~1.9 GB — 100 MB safety margin. Any IIS worker pool recycle, Windows Update download, or
report generation can push into the final 100 MB, triggering the Windows Memory Manager to
aggressively page the IIS worker. Response times spike; the worker may terminate.
This scenario injects a controlled memory consumer to cross that boundary.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| vm-win | IIS w3wp pages heavily; latency spikes 5–20x; potential AppPool recycle | HIGH |
| vm-app | No dependency | NONE |
| vm-db | No dependency | NONE |

### GO/NO-GO CHECK
```powershell
az vm run-command invoke `
  --resource-group rg-ailab-savitha --name vm-win `
  --command-id RunPowerShellScript `
  --scripts "
    \$os = Get-CimInstance Win32_OperatingSystem
    \$freeMB = [math]::Round(\$os.FreePhysicalMemory / 1KB)
    \$totalMB = [math]::Round(\$os.TotalVisibleMemorySize / 1KB)
    Write-Host ('Free: ' + \$freeMB + 'MB / Total: ' + \$totalMB + 'MB')
    if (\$freeMB -lt 200) { Write-Host 'ABORT: Less than 200MB free'; exit 1 }
    Write-Host 'READY'
  "
```

### TRIGGER
```powershell
az vm run-command invoke `
  --resource-group rg-ailab-savitha --name vm-win `
  --command-id RunPowerShellScript `
  --scripts "
    \$leak = [System.Collections.Generic.List[byte[]]]::new()
    1..300 | ForEach-Object {
      \$leak.Add((New-Object byte[] (1MB)))
      if (\$_ % 50 -eq 0) {
        \$os = Get-CimInstance Win32_OperatingSystem
        Write-Host (\$_ + 'MB allocated — Free: ' + [math]::Round(\$os.FreePhysicalMemory/1KB) + 'MB')
      }
    }
    Write-Host 'Memory held. Sleeping 90 seconds...'
    Start-Sleep 90
    \$leak.Clear()
    [System.GC]::Collect()
    Write-Host 'Memory released'
  "
```

### EXPECTED IMPACT
- Free RAM drops from ~100 MB to near zero; Windows pages IIS worker to disk
- IIS response latency increases 5–20× as pages are read back from page file
- Standard_B1s may lack page file on Azure ephemeral OS disk — w3wp.exe may terminate

### RECOVERY
```powershell
# Script self-releases after 90 seconds.
# If AppPool crashed, restart it:
az vm run-command invoke `
  --resource-group rg-ailab-savitha --name vm-win `
  --command-id RunPowerShellScript `
  --scripts "
    Import-Module WebAdministration
    \$state = Get-WebAppPoolState -Name 'DefaultAppPool'
    if (\$state.Value -ne 'Started') {
      Start-WebAppPool -Name 'DefaultAppPool'
      Write-Host 'AppPool restarted'
    }
    [System.GC]::Collect()
    \$os = Get-CimInstance Win32_OperatingSystem
    Write-Host ('Free after GC: ' + [math]::Round(\$os.FreePhysicalMemory/1KB) + 'MB')
  "
```

### VALIDATION
```powershell
az vm run-command invoke `
  --resource-group rg-ailab-savitha --name vm-win `
  --command-id RunPowerShellScript `
  --scripts "
    \$os = Get-CimInstance Win32_OperatingSystem
    \$freeMB = [math]::Round(\$os.FreePhysicalMemory / 1KB)
    if (\$freeMB -gt 100) { Write-Host ('PASS: Free RAM ' + \$freeMB + 'MB') }
    else { Write-Host ('FAIL: Still constrained: ' + \$freeMB + 'MB'); exit 1 }
    Import-Module WebAdministration
    \$pool = Get-WebAppPoolState -Name 'DefaultAppPool'
    if (\$pool.Value -eq 'Started') { Write-Host 'PASS: AppPool running' }
    else { Write-Host ('FAIL: AppPool: ' + \$pool.Value); exit 1 }
    \$r = Invoke-WebRequest http://localhost/ -UseBasicParsing -ErrorAction SilentlyContinue
    Write-Host ('HTTP: ' + \$r.StatusCode)
  "
```

**RTO target:** 3 minutes

---

# SCENARIO K: Storage Account Soft-Delete Recovery

**Failure type:** STORAGE
**Description:** A blob is accidentally deleted from the storage account. Soft-delete is enabled
with 7-day retention. This scenario validates the recovery path — deleted blobs appear in the
soft-deleted list and can be undeleted within the retention window. Critical for validating that
boot-diagnostic data and any application files are recoverable.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| Storage account | Soft-deleted blob inaccessible; recoverable within 7 days | LOW |
| All VMs | No runtime impact | NONE |

### GO/NO-GO CHECK
```bash
STORAGE_ACCOUNT="stailabsavitha"
az storage account blob-service-properties show \
  --account-name "$STORAGE_ACCOUNT" \
  --resource-group rg-ailab-savitha \
  --query "deleteRetentionPolicy" -o json
# Expected: {"days": 7, "enabled": true}
```

### TRIGGER
```bash
STORAGE_ACCOUNT="stailabsavitha"
CONTAINER="test-softdelete-k"
BLOB_NAME="test-$(date +%s).txt"

az storage container create \
  --name "$CONTAINER" --account-name "$STORAGE_ACCOUNT" --auth-mode login

echo "Scenario K test data $(date -u)" \
  | az storage blob upload \
    --account-name "$STORAGE_ACCOUNT" --container-name "$CONTAINER" \
    --name "$BLOB_NAME" --data @- --auth-mode login

az storage blob delete \
  --account-name "$STORAGE_ACCOUNT" --container-name "$CONTAINER" \
  --name "$BLOB_NAME" --auth-mode login

echo "Blob deleted: $BLOB_NAME"
az storage blob list --account-name "$STORAGE_ACCOUNT" --container-name "$CONTAINER" \
  --auth-mode login -o table
# Expected: empty list
```

### EXPECTED IMPACT
- Blob invisible in normal listing; appears with `deleted=true` in `--include d` query
- Recoverable for 7 days; auto-purged on day 8

### RECOVERY
```bash
az storage blob list \
  --account-name "$STORAGE_ACCOUNT" --container-name "$CONTAINER" \
  --include d --auth-mode login \
  --query "[?deleted==\`true\`].{name:name,deletedTime:properties.deletedTime}" -o table

az storage blob undelete \
  --account-name "$STORAGE_ACCOUNT" --container-name "$CONTAINER" \
  --name "$BLOB_NAME" --auth-mode login
```

### VALIDATION
```bash
content=$(az storage blob download \
  --account-name "$STORAGE_ACCOUNT" --container-name "$CONTAINER" \
  --name "$BLOB_NAME" --auth-mode login --file /tmp/recovered.txt 2>&1 \
  && cat /tmp/recovered.txt)
[ -n "$content" ] && echo "PASS: Blob recovered: $content" || echo "FAIL: Recovery failed"

az storage container delete \
  --name "$CONTAINER" --account-name "$STORAGE_ACCOUNT" --auth-mode login
```

**RTO target:** 2 minutes

---

# SCENARIO L: Bastion Single-Point-of-Failure — Management Plane Outage

**Failure type:** NETWORK
**Description:** Azure Bastion Basic SKU is the ONLY remote access path to all three VMs.
No public IPs exist on any VM. If Bastion is deallocated (terraform apply -var bastion_enabled=false,
accidental deletion, or regional control-plane issue), all SSH and RDP sessions become impossible.
Tests operational resilience and confirms the only recovery path: re-deploy Bastion via Terraform.

> WARNING: This is the only scenario not fully reversible from inside the VMs.
> Recovery requires running terraform apply from a machine with Internet access.
> Run this scenario ONLY if you can confirm az CLI access from your local machine or Cloud Shell.

**Blast radius:**

| Component | Impact | Severity |
|-----------|--------|----------|
| All VMs | SSH and RDP impossible; VMs continue running; services unaffected | N/A |
| Operations | Zero ability to execute any remediation command on any VM | CRITICAL |
| Active incidents | Any concurrent fault cannot be fixed until Bastion is restored | CRITICAL |

### GO/NO-GO CHECK
```bash
# From local machine or Azure Cloud Shell
terraform state show 'azurerm_bastion_host.lab[0]' 2>/dev/null | grep -E "name|sku"
# Expected: name = "bastion-ailab"; sku = "Basic"

az account show --query name -o tsv
# Expected: your subscription name — confirms az CLI access for recovery

az vm list -g rg-ailab-savitha --query "[].{name:name,state:powerState}" -o table
# Confirm all 3 VMs powered on before disabling Bastion
```

### TRIGGER
```bash
cd /path/to/tflab
terraform apply \
  -var-file=terraform.tfvars \
  -var bastion_enabled=false \
  -auto-approve

echo "Bastion deprovisioned at: $(date -u)"

az resource list \
  --resource-group rg-ailab-savitha \
  --resource-type Microsoft.Network/bastionHosts -o table
# Expected: empty list
```

### EXPECTED IMPACT
- Azure portal Connect button returns error for all VMs
- `az network bastion ssh` and `az network bastion rdp` return BastionHostNotFound
- VMs continue running; all services (payment, PostgreSQL, IIS) operate normally
- `az vm run-command invoke` still works — this is the emergency out-of-band path

### RECOVERY
```bash
cd /path/to/tflab
terraform apply \
  -var-file=terraform.tfvars \
  -var bastion_enabled=true \
  -auto-approve
# Bastion re-provisioning takes approximately 4–6 minutes
```

### VALIDATION
```bash
az network bastion show \
  --name bastion-ailab \
  --resource-group rg-ailab-savitha \
  --query "{name:name,state:provisioningState,sku:sku.name}" -o json
# Expected: {"name": "bastion-ailab", "state": "Succeeded", "sku": "Basic"}

# Confirm SSH works again
az network bastion ssh \
  --name bastion-ailab --resource-group rg-ailab-savitha \
  --target-ip-address 10.0.1.10 \
  --auth-type password --username labadmin
# Type "hostname" then "exit" to confirm
```

**RTO target:** 8 minutes (Terraform apply + Azure Bastion provisioning)

---

## PRIORITY ORDER
*Ranked by risk to the payment service, highest first.*

| Rank | Scenario | Rationale |
|------|----------|-----------|
| 1 | **A — Java Heap OOM** | Pre-existing misconfiguration; payment service is likely non-functional today |
| 2 | **B — PG Crash (Graceful)** | Most common DB failure; directly halts all payment processing |
| 3 | **C — PG Crash (SIGKILL)** | WAL crash recovery is slower; tests uncommitted-transaction loss path |
| 4 | **D — Connection Pool Exhaustion** | max_connections=20 is critically low; single connection leak fills pool silently |
| 5 | **E — Network Partition** | Silent TCP drop causes maximum hang time; tests whether payment service has DB connect-timeout |
| 6 | **L — Bastion Outage** | Management SPOF: every other recovery becomes impossible; tests operational resilience |
| 7 | **G — Auto-Shutdown Drain** | Happens every day at 17:00 UTC; tests SIGTERM handling and DB connection cleanup |
| 8 | **I — CPU Credit Depletion** | B1ms running a Java payment service exhausts burst credits quickly under any sustained load |
| 9 | **F — Disk Exhaustion** | Java heap dumps + logs on 30 GB disk; ENOSPC crashes JVM silently |
| 10 | **H — IIS AppPool Crash** | Reporting service only; no payment processing dependency |
| 11 | **J — Windows Memory** | B1s dangerously undersized for IIS but reporting failure has no payment impact |
| 12 | **K — Soft-Delete Recovery** | Validates a safety net; lowest blast radius |

---

## DEPENDENCY MAP

```
Phase 1 — MUST run first
  A (Java OOM fix)
    Fix the heap misconfiguration before testing anything that relies on the app being up.
    Scenario G and I require a running payment service — they are blocked until A is resolved.

Phase 2 — Database tier (can run independently of Phase 1)
  B (PG Graceful Crash)     ← Establishes clean restart SOP; run before C
  C (PG Dirty Crash)        ← Builds on B; requires team familiarity with PG recovery
  D (Connection Exhaustion) ← Independent; can run in parallel with Phase 3

Phase 3 — Application + network (requires Phase 1 complete)
  E (Network Partition)     ← NSG injection; independent; can run any time
  G (Auto-Shutdown)         ← Requires payment service running (post-A fix)
  I (CPU Credits)           ← Requires payment service running (post-A fix)
  F (Disk Exhaustion)       ← Independent; does not require specific prior state

Phase 4 — OS / platform layer (fully isolated)
  H (IIS Crash)             ← Any time; no dependencies
  J (Windows Memory)        ← Any time; no dependencies
  K (Soft-Delete)           ← Any time; no dependencies

Phase 5 — Management plane (run LAST)
  L (Bastion Outage)
    Must be LAST. Disabling Bastion renders all other recovery commands impossible.
    If any Phase 1–4 scenario is mid-test when Bastion is taken down,
    you have no remediation path until Terraform restores it.
```

---

## KNOWN GAPS
*Risks that CANNOT be safely tested in a single-instance lab.*

### GAP 1 — Azure Regional Outage
**Risk:** All resources in `eastus`; no geo-redundancy. A regional Azure outage takes down
vm-app, vm-db, vm-win, and Bastion simultaneously. Standard_LRS is not replicated.
**Why untestable:** Testing a real regional outage requires a paired region, which does not
exist in this deployment.
**Mitigation:** Move to ZRS storage; pin VMs to separate Availability Zones; consider Azure Site Recovery.

### GAP 2 — PostgreSQL Disk-Level Corruption (Permanent Data Loss)
**Risk:** Standard_LRS OS disk failure on vm-db = permanent data loss. No Azure Backup vault,
no pg_dump schedule, no read replica.
**Why untestable:** Simulating block-level disk corruption on the only DB instance is irreversible
within the 5-minute constraint.
**Mitigation:** Enable Azure Backup for vm-db; schedule daily pg_dump to a separate storage container.

### GAP 3 — vm-db SSH Unreachable via Bastion (OPERATIONAL GAP — Not a test scenario)
**Risk:** `nsg-db` has no SSH rule from Bastion subnet (10.0.3.0/27). SSH to vm-db via Bastion
is blocked by the default DenyAllInbound NSG rule. Long-running DB operations (pg_upgrade,
vacuumdb, logical replication setup) cannot be run via `az vm run-command` (90-second timeout,
no interactive session).
**Fix:** Add the following to nsg-db in main.tf:
```hcl
security_rule {
  name                       = "AllowSSHFromBastion"
  priority                   = 110
  direction                  = "Inbound"
  access                     = "Allow"
  protocol                   = "Tcp"
  source_port_range          = "*"
  destination_port_range     = "22"
  source_address_prefix      = "10.0.3.0/27"
  destination_address_prefix = "*"
}
```

### GAP 4 — Cascading Failure: JVM OOM Kill → DB Connection Leak → Pool Exhaustion
**Risk:** When the JVM is OOM-killed (Scenario A), Java connection pool finalizers may not
run. PostgreSQL retains orphaned connections until TCP keepalive expires (default: 7200 seconds).
On next JVM restart, the pool immediately exhausts the remaining 20 slots. Payment service is
dead for up to 2 hours.
**Why untestable safely:** Reproducing the OOM → TCP orphan → reconnect race without a load
generator risks a 2-hour blackout, violating the 5-minute reversibility constraint.
**Mitigation:** Set `idle_in_transaction_session_timeout = 30s` in PostgreSQL; implement
`pg_terminate_backend` in the connection pool's reconnect hook.

### GAP 5 — Azure Platform Live Migration / Reboot Notification
**Risk:** Azure migrates VMs to new hardware with a brief freeze (<2 seconds Live Migration)
or a reboot notification (15-minute warning). Payment service may drop active transactions
if it has no heartbeat/reconnect logic.
**Why untestable:** Azure does not expose an API to trigger Live Migration on demand.
**Mitigation:** Implement Scheduled Events listener; handle `Freeze` and `Reboot` events with
graceful connection drain.

### GAP 6 — Bastion Subnet IP Exhaustion
**Risk:** The Bastion subnet (10.0.3.0/27 = 27 usable IPs). Concurrent session scaling
consumes Azure-internal addresses. If the subnet fills, new Bastion sessions are rejected
even when the Bastion host is healthy.
**Why untestable:** Cannot simulate Azure's internal IP assignment process.

### GAP 7 — Auto-Shutdown Discrepancy: Terraform (17:00 UTC) vs. Brief (20:00 UTC)
**Risk:** The project brief documents auto-shutdown at 20:00 UTC. Terraform sets 17:00 UTC
(vm-app, vm-win) and 17:15 UTC (vm-db). If operators rely on the brief, they may schedule
maintenance in the 17:00–20:00 window and be locked out.
**Action required:** Reconcile documentation. Verify `az vm show` against the Terraform state.

---

## Test Execution Tracking

| Scenario | Planned | Triggered | Recovered | Status | RTO Actual | Notes |
|----------|---------|-----------|-----------|--------|------------|-------|
| A — Java OOM | — | — | — | PENDING | — | Fix blocker first |
| B — PG Crash (Graceful) | — | — | — | PENDING | — | |
| C — PG Crash (SIGKILL) | — | — | — | PENDING | — | Run after B |
| D — Connection Exhaustion | — | — | — | PENDING | — | |
| E — Network Partition | — | — | — | PENDING | — | |
| F — Disk Exhaustion | — | — | — | PENDING | — | |
| G — Auto-Shutdown Drain | — | — | — | PENDING | — | Requires A fixed |
| H — IIS AppPool Crash | — | — | — | PENDING | — | |
| I — CPU Credit Depletion | — | — | — | PENDING | — | Requires A fixed |
| J — Windows Memory | — | — | — | PENDING | — | |
| K — Soft-Delete Recovery | — | — | — | PENDING | — | |
| L — Bastion Outage | — | — | — | PENDING | — | Run LAST |

---

**Plan Version:** 2.0  
**Last Updated:** 2026-06-16  
**Next Review:** 2026-07-16
