# Resilience Test Plan — Quick Execution Checklist

**Test Lead:** _____________________  
**Date:** _____________________  
**Start Time (UTC):** _____________________  

---

## PRE-TEST PHASE

### Team Preparation
- [ ] All participants briefed (Slack #incidents channel notified)
- [ ] No emergency maintenance scheduled during test window
- [ ] On-call engineer standing by
- [ ] Slack / PagerDuty escalation paths clear
- [ ] Monitoring dashboards open: Azure Portal → Application Insights, VM Metrics
- [ ] Backup contact numbers recorded: _______________

### Infrastructure Verification
- [ ] Azure subscription access verified (`az account show`)
- [ ] Bastion SSH key or RDP access confirmed
- [ ] VMs running: vm-app, vm-db, vm-win (check `az vm list -d`)
- [ ] Storage account accessible (read ACL verified)
- [ ] NSGs unchanged from baseline (compare rule count to previous export)

### Baseline Capture (CRITICAL)
```bash
# Run these commands and save output in /tmp/baseline_*.txt

# Disk space
df -h / | tee /tmp/baseline_disk.txt

# CPU/Memory
ps aux | head -20 | tee /tmp/baseline_processes.txt

# DB connections
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;" | tee /tmp/baseline_db_conn.txt

# IIS status (on vm-win)
Get-Service W3SVC | tee /tmp/baseline_iis.txt

# Network baseline (capture from Azure Monitor)
# (Screenshot Azure Metrics dashboard)
```

---

## SCENARIO A: VM-APP CPU EXHAUSTION

**Test Window:** _________________ UTC  
**Expected Duration:** 10 min (600s auto-stop)

### Pre-Test GO/NO-GO
- [ ] vm-app SSH accessible
- [ ] CPU baseline <10%
- [ ] App health endpoint responding (<500ms)
- [ ] DB connectivity confirmed
- [ ] Go/No-Go Decision: **GO ☐  |  NO-GO ☐**
- [ ] If NO-GO, reason: _____________________

### Execute Trigger
```bash
ssh labadmin@10.0.1.10
sudo stress-ng --cpu 4 --timeout 600s --verbose &
STRESS_PID=$!
echo "Started PID: $STRESS_PID"
sleep 5
top -b -n 1 | grep "Cpu(s)"
```
- [ ] Command executed; CPU now ~99%
- [ ] Stress PID recorded: _____________________
- [ ] Impact confirmed (API latency spike visible in dashboard)

### Monitor (5-minute observation window)
- [ ] ⏱ Minute 1: Observe CPU sustained at 99%, API latency >1000ms
- [ ] ⏱ Minute 2-4: Continue monitoring; no db connection increase expected
- [ ] ⏱ Minute 5: Document peak latency observed: _____________________
- [ ] No unexpected VM restart or Bastion disconnect observed

### Execute Recovery
```bash
pkill -f stress-ng
# Verify
ps aux | grep stress-ng | grep -v grep
sleep 3
top -b -n 1 | grep "Cpu(s)"  # should show <10% us
```
- [ ] Kill command executed
- [ ] Process confirmed dead
- [ ] CPU recovery observed within 30 seconds

### Validate Recovery
```bash
# Run validation script (from main test plan Scenario A section)
avg_cpu=$(top -b -n 10 -d 0.5 | grep "Cpu(s)" | tail -1 | awk -F'[^0-9]*' '{print $2}')
echo "CPU: $avg_cpu%"

response_time=$(curl -w '%{time_total}' -o /dev/null -s http://localhost:8080/health)
echo "API latency: ${response_time}s"
```
- [ ] CPU baseline restored (<20%)
- [ ] API latency <500ms on first request
- [ ] No DB connection errors in logs
- [ ] **SCENARIO A PASSED ✓**

---

## SCENARIO B: DATABASE CONNECTION POOL EXHAUSTION

**Test Window:** _________________ UTC  
**Expected Duration:** 10 min (600s auto-expire connections)

### Pre-Test GO/NO-GO
- [ ] vm-db SSH accessible
- [ ] Current connection count <15 (run: `psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;"`)
- [ ] DB query response time <100ms
- [ ] Go/No-Go Decision: **GO ☐  |  NO-GO ☐**
- [ ] If NO-GO, reason: _____________________

### Execute Trigger
```bash
# From vm-app or vm-db; start 25 concurrent test connections
cat > /tmp/hold_connections.sql << 'EOF'
SELECT pg_sleep(600);
EOF

for i in {1..25}; do
  (psql -h 10.0.2.10 -U labuser -d labdb -f /tmp/hold_connections.sql 2>/dev/null &)
  sleep 0.1
done

# Verify pool saturated
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;"
# Expected: ≥25
```
- [ ] Command executed; 25 test connections started
- [ ] Connection count confirmed ≥25 in pg_stat_activity
- [ ] New connection attempts from vm-app timeout (if tested)

### Monitor (5-minute observation window)
- [ ] ⏱ Minute 1: Observe connection saturation; DB CPU stable <5%
- [ ] ⏱ Minute 2-4: Monitor app error logs for "too many connections" messages
- [ ] ⏱ Minute 5: Document app behavior (errors, timeouts): _____________________

### Execute Recovery
```bash
# Kill test connections
pkill -f "pg_sleep"
# Verify dropped
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;"
# Expected: <15
```
- [ ] Test processes killed
- [ ] Connection count confirmed dropped to baseline (<15)
- [ ] New query attempts succeed immediately

### Validate Recovery
```bash
conn_count=$(psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;" 2>&1 | grep -oE '[0-9]+' | head -1)
echo "Connection count: $conn_count / 20"

query_time=$( { time psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT 1;" > /dev/null; } 2>&1 | grep real | awk '{print $2}')
echo "Query response: $query_time"
```
- [ ] Connection count baseline restored (<15)
- [ ] Query execution <100ms on first attempt
- [ ] PostgreSQL logs clean (no FATAL errors)
- [ ] **SCENARIO B PASSED ✓**

---

## SCENARIO C: DISK FILL ON VM-APP

**Test Window:** _________________ UTC  
**Expected Duration:** 2 min (file creation) + 3 min (recovery)

### Pre-Test GO/NO-GO
- [ ] vm-app SSH accessible
- [ ] Current disk usage <15% (run: `df / | tail -1 | awk '{print $5}'`)
- [ ] No app-critical files in /tmp
- [ ] Go/No-Go Decision: **GO ☐  |  NO-GO ☐**
- [ ] If NO-GO, reason: _____________________

### Execute Trigger
```bash
ssh labadmin@10.0.1.10

df_before=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
echo "Disk before: $df_before%"

sudo fallocate -l 25G /tmp/fillfirst.bin
# If fallocate not available, use: dd if=/dev/zero of=/tmp/fillfirst.bin bs=1M count=25600

df_after=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
echo "Disk after: $df_after%"
```
- [ ] Fallocate command executed (or dd fallback)
- [ ] Disk now 75%+ full (screenshot df output)
- [ ] **Verify:** App still running? Application behavior? _____________________

### Monitor (3-minute observation window)
- [ ] ⏱ Minute 1: Observe app behavior under disk pressure
- [ ] ⏱ Minute 2: Check system logs for I/O errors
- [ ] ⏱ Minute 3: Document disk state: _____________________

### Execute Recovery
```bash
sudo rm -f /tmp/fillfirst.bin

# Verify space recovered
df -h / | tail -1
```
- [ ] Fill file deleted
- [ ] Disk space instantly returned to normal
- [ ] App resumes normal operation (if crashed, restart with `systemctl restart payment-service`)

### Validate Recovery
```bash
available_pct=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
echo "Disk available: $available_pct%"

# Test write
test_file="/tmp/recovery_$(date +%s).txt"
if echo "test" > "$test_file" 2>/dev/null; then
  rm "$test_file"
  echo "✓ Can write to /tmp"
fi

# Check logs are actively written
ls -l /var/log/syslog | tail -1
```
- [ ] Disk free >20%
- [ ] Can write to /tmp successfully
- [ ] System logs actively written (recent timestamp)
- [ ] **SCENARIO C PASSED ✓**

---

## SCENARIO D: NETWORK ROUTING MISCONFIGURATION

**Test Window:** _________________ UTC  
**Expected Duration:** <1 min (trigger) + 2 min (recovery + propagation)

### Pre-Test GO/NO-GO
- [ ] vm-app SSH accessible
- [ ] DB connectivity working: `psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT 'DB OK';"`
- [ ] NSG rule "AllowPostgres" exists (verify with `az network nsg rule list`)
- [ ] Go/No-Go Decision: **GO ☐  |  NO-GO ☐**
- [ ] If NO-GO, reason: _____________________

### Execute Trigger (NSG Method - Recommended for Lab)
```bash
# From your workstation (with az CLI and Azure login)
az network nsg rule create \
  --resource-group rg-ailab-savitha \
  --nsg-name nsg-db \
  --name "DenyAppSubnet" \
  --priority 90 \
  --direction Inbound \
  --access Deny \
  --protocol Tcp \
  --source-address-prefixes "10.0.1.0/24" \
  --destination-port-ranges 5432 \
  --description "TEST: Block app subnet from DB (scenario D)"

# Verify rule created
az network nsg rule list --resource-group rg-ailab-savitha --nsg-name nsg-db --query "[?name=='DenyAppSubnet']"
```

**Alternative: iptables Method (Direct VM, faster)**
```bash
ssh labadmin@10.0.2.10
sudo iptables -A INPUT -s 10.0.1.0/24 -p tcp --dport 5432 -j DROP
```

- [ ] Block rule/iptables rule created
- [ ] Rule verified in place (screenshot output)
- [ ] DB unreachable from vm-app: `psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT 1;" 2>&1` (expect timeout after 30s)

### Monitor (2-minute observation window)
- [ ] ⏱ Minute 1: Observe connection timeouts from app
- [ ] ⏱ Minute 2: Document network layer metrics (Azure Network Watcher if available)

### Execute Recovery
```bash
# NSG method (remote)
az network nsg rule delete \
  --resource-group rg-ailab-savitha \
  --nsg-name nsg-db \
  --name "DenyAppSubnet"

# OR iptables method (local)
ssh labadmin@10.0.2.10
sudo iptables -D INPUT -s 10.0.1.0/24 -p tcp --dport 5432 -j DROP
```

- [ ] Rule deleted / iptables rule removed
- [ ] Deletion confirmed in Azure portal (NSG method) or `sudo iptables -L` (iptables)
- [ ] **Wait 10–30 seconds for NSG propagation** (if using NSG method)

### Validate Recovery
```bash
# From vm-app
start_time=$(date +%s)
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT NOW();" 2>&1 | tee /tmp/db_recovery.log
end_time=$(date +%s)
echo "Connection time: $((end_time - start_time)) seconds"
```

- [ ] DB connection succeeds on first attempt
- [ ] Query response time <2 seconds (no retry/backoff)
- [ ] Timestamp in output confirms live DB response
- [ ] NSG rule confirmed deleted or iptables rule confirmed removed
- [ ] **SCENARIO D PASSED ✓**

---

## SCENARIO E: WINDOWS IIS SERVICE FAILURE

**Test Window:** _________________ UTC  
**Expected Duration:** <1 min (trigger) + 1 min (recovery)

### Pre-Test GO/NO-GO
- [ ] vm-win RDP accessible via Bastion
- [ ] IIS service running: `Get-Service W3SVC | Select-Object Status` (expect "Running")
- [ ] HTTP responds: `curl http://localhost/` or `Invoke-WebRequest -Uri http://localhost/`
- [ ] Go/No-Go Decision: **GO ☐  |  NO-GO ☐**
- [ ] If NO-GO, reason: _____________________

### Execute Trigger
```powershell
# On vm-win PowerShell (via Bastion RDP)
Stop-Service -Name W3SVC -Force

# Verify stopped
Get-Service W3SVC | Select-Object Status
# Expected: Status = Stopped
```

- [ ] Stop command executed
- [ ] Service status confirmed "Stopped"
- [ ] HTTP port 80 no longer responding (connection refused)

### Monitor (1-minute observation window)
- [ ] ⏱ Minute 1: Verify HTTP requests fail consistently
- [ ] Document observed HTTP error: _____________________
- [ ] Confirm Bastion RDP session still active (no VM restart triggered)

### Execute Recovery
```powershell
Start-Service -Name W3SVC

# Verify running
Get-Service W3SVC | Select-Object Status
# Expected: Status = Running

# Wait for HTTP port to bind
Start-Sleep -Seconds 3

# Test connectivity
Invoke-WebRequest -Uri http://localhost/ -TimeoutSec 5
```

- [ ] Start command executed
- [ ] Service status confirmed "Running"
- [ ] HTTP port responding again (<2 seconds)

### Validate Recovery
```powershell
# Check 1: Service status
$svc = Get-Service -Name W3SVC
if ($svc.Status -eq "Running") { Write-Host "✓ Service running" } else { exit 1 }

# Check 2: Port 80 listening
$listen = Get-NetTCPConnection -LocalPort 80 -ErrorAction SilentlyContinue | Where {$_.State -eq "Listen"}
if ($listen) { Write-Host "✓ Port 80 listening" } else { exit 1 }

# Check 3: HTTP 200
try {
  $resp = Invoke-WebRequest -Uri http://localhost/ -TimeoutSec 5 -ErrorAction Stop
  Write-Host "✓ HTTP $($resp.StatusCode) response"
} catch { exit 1 }

Write-Host "✓✓ SCENARIO E PASSED"
```

- [ ] Service confirmed running
- [ ] Port 80 listening
- [ ] HTTP returns 200 status code
- [ ] AppPool not in "Stopped" state
- [ ] No recent errors in Event Viewer System log
- [ ] **SCENARIO E PASSED ✓**

---

## POST-TEST PHASE

### Cleanup
- [ ] All temporary files deleted:
  - `/tmp/fillfirst.bin` (if not auto-deleted)
  - `/tmp/stress.pid`
  - `/tmp/hold_connections.sql`
  - All NSG block rules deleted
  - All iptables rules removed
- [ ] All services restored to baseline state
- [ ] All VMs rebooted (optional, confirms clean state): ___ vm-app ☐  vm-db ☐  vm-win ☐

### Baseline Comparison
```bash
# Re-run baseline capture and compare to pre-test
df -h /
ps aux | head -20
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;"
Get-Service W3SVC | Select-Object Status
```

- [ ] Disk: Matches baseline (±2%)
- [ ] CPU/Memory: Matches baseline
- [ ] DB connections: Matches baseline
- [ ] Service status: All running
- [ ] **No data loss confirmed** (compare row counts, storage size before/after)

### Incident Report
- [ ] All RTO targets met: A ☐ B ☐ C ☐ D ☐ E ☐
- [ ] All scenarios marked PASSED above
- [ ] Any unexpected behavior documented: _____________________
- [ ] Findings shared with team in #incidents Slack channel
- [ ] Post-incident review scheduled (if issues found)

### Sign-Off
```
Test Lead Signature: _____________________  Date: ______________

On-Call Engineer Sign-Off: _____________________  Date: ______________

Approved for Production Readiness: ☐ YES  ☐ NO (conditional)
```

---

## Emergency Abort Procedure

**If test becomes unsafe or exceeds RTO targets:**

1. **STOP immediately** — cease all test operations
2. **ISOLATE** — disable any partial state changes
3. **NOTIFY** — page on-call engineer
4. **REVERT** — manually restore all baseline settings:
   ```bash
   # Kill all test processes
   pkill -f stress-ng
   pkill -f pg_sleep
   
   # Remove fill file
   sudo rm -f /tmp/fillfirst.bin
   
   # Delete NSG rules (if used)
   az network nsg rule delete --resource-group rg-ailab-savitha --nsg-name nsg-db --name "DenyAppSubnet" 2>/dev/null
   
   # Start IIS if stopped
   # Get-Service W3SVC | Start-Service
   
   # Restart all VMs if needed
   # az vm restart --resource-group rg-ailab-savitha --name vm-app vm-db vm-win
   ```
5. **VERIFY** — run full baseline check
6. **DOCUMENT** — record abort reason in incident log

---

**Document Version:** 1.0  
**Print and keep at test terminal**
