# Resilience Test — Command Reference Card
**Print & Keep at Test Terminal**

---

## QUICK ACCESS: Command Copy-Paste

### SCENARIO A: CPU EXHAUSTION

#### Trigger
```bash
ssh labadmin@10.0.1.10
sudo stress-ng --cpu 4 --timeout 600s --verbose &
STRESS_PID=$!
echo $STRESS_PID > /tmp/stress.pid
sleep 5 && top -b -n 1 | grep "Cpu(s)"
```

#### Recovery
```bash
sudo killall stress-ng
sleep 3 && top -b -n 1 | grep "Cpu(s)"
```

#### Validate
```bash
avg_cpu=$(top -b -n 10 -d 0.5 | grep "Cpu(s)" | tail -1 | awk -F'[^0-9]*' '{print $2}')
[ $(echo "$avg_cpu < 20" | bc -l) ] && echo "✓ PASSED" || echo "✗ FAILED"
```

---

### SCENARIO B: DB CONNECTION POOL

#### Trigger
```bash
ssh labadmin@10.0.1.10  # or from vm-db
cat > /tmp/hold_conn.sql << 'EOF'
SELECT pg_sleep(600);
EOF

for i in {1..25}; do
  (psql -h 10.0.2.10 -U labuser -d labdb -f /tmp/hold_conn.sql 2>/dev/null &)
  sleep 0.1
done

# Verify saturation
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;"
```

#### Recovery
```bash
pkill -f "pg_sleep"
sleep 2
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;"
```

#### Validate
```bash
conn=$(psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;" 2>&1 | grep -oE '[0-9]+' | head -1)
[ "$conn" -le 15 ] && echo "✓ PASSED: $conn/20 connections" || echo "✗ FAILED: $conn/20"
```

---

### SCENARIO C: DISK FILL

#### Trigger
```bash
ssh labadmin@10.0.1.10
df_before=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
sudo fallocate -l 25G /tmp/fillfirst.bin
df_after=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
echo "Disk: $df_before% → $df_after%"
```

#### Recovery
```bash
sudo rm -f /tmp/fillfirst.bin
sleep 2
df -h /
```

#### Validate
```bash
avail=$(df / | tail -1 | awk '{print $5}' | sed 's/%//')
test_file="/tmp/test_$(date +%s).txt"
echo "test" > "$test_file" 2>/dev/null && rm "$test_file"
[ $(echo "$avail < 20" | bc) -eq 1 ] && echo "✓ PASSED: $avail% free" || echo "✗ FAILED"
```

---

### SCENARIO D: NETWORK ROUTING BLOCK

#### Trigger (NSG Method - Recommended)
```bash
# From your workstation with Azure CLI
az network nsg rule create \
  --resource-group rg-ailab-savitha \
  --nsg-name nsg-db \
  --name "DenyAppSubnet" \
  --priority 90 \
  --direction Inbound \
  --access Deny \
  --protocol Tcp \
  --source-address-prefixes "10.0.1.0/24" \
  --destination-port-ranges 5432
```

#### Trigger (iptables Method - Faster)
```bash
ssh labadmin@10.0.2.10
sudo iptables -A INPUT -s 10.0.1.0/24 -p tcp --dport 5432 -j DROP
sudo iptables -L INPUT -n | grep 5432
```

#### Recovery (NSG)
```bash
az network nsg rule delete \
  --resource-group rg-ailab-savitha \
  --nsg-name nsg-db \
  --name "DenyAppSubnet"
# Wait 10-30 seconds for propagation
```

#### Recovery (iptables)
```bash
ssh labadmin@10.0.2.10
sudo iptables -D INPUT -s 10.0.1.0/24 -p tcp --dport 5432 -j DROP
```

#### Validate (from vm-app)
```bash
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT NOW();" 2>&1 | grep -q "2026" && echo "✓ PASSED" || echo "✗ FAILED"
```

---

### SCENARIO E: IIS SERVICE FAILURE

#### Trigger (from vm-win PowerShell via Bastion RDP)
```powershell
Stop-Service -Name W3SVC -Force
Get-Service W3SVC | Select-Object Status
```

#### Recovery
```powershell
Start-Service -Name W3SVC
Start-Sleep -Seconds 3
Get-Service W3SVC | Select-Object Status
```

#### Validate
```powershell
$svc = Get-Service W3SVC
$resp = Invoke-WebRequest -Uri http://localhost/ -TimeoutSec 5 -ErrorAction SilentlyContinue
if ($svc.Status -eq "Running" -and $resp.StatusCode -eq 200) {
  Write-Host "✓ PASSED"
} else {
  Write-Host "✗ FAILED"
}
```

---

## BASELINE CAPTURE (Run Before All Tests)

```bash
# From vm-app
df -h / | tee /tmp/baseline_disk.txt
ps aux | grep -v grep | tee /tmp/baseline_ps.txt

# From vm-db  
psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;" > /tmp/baseline_db.txt

# From vm-win (PowerShell)
Get-Service W3SVC | Out-File /tmp/baseline_svc.txt
```

---

## BASELINE RECOVERY (Run After All Tests)

```bash
# Clean up all test artifacts
pkill -f stress-ng
pkill -f pg_sleep
sudo rm -f /tmp/fillfirst.bin

# Restore NSG (if used)
az network nsg rule delete --resource-group rg-ailab-savitha --nsg-name nsg-db --name "DenyAppSubnet" 2>/dev/null

# Restore iptables (if used)
ssh labadmin@10.0.2.10 "sudo iptables -D INPUT -s 10.0.1.0/24 -p tcp --dport 5432 -j DROP" 2>/dev/null

# Ensure all services running
# Start-Service W3SVC (on vm-win)

# Verify baseline restored
df -h / && psql -h 10.0.2.10 -U labuser -d labdb -c "SELECT count(*) FROM pg_stat_activity;" && echo "✓ BASELINE RESTORED"
```

---

## EMERGENCY ABORT (ONE-LINER)

```bash
# Kill all test processes + clean NSG/iptables + restart services
pkill -f stress-ng; pkill -f pg_sleep; sudo rm -f /tmp/fillfirst.bin; \
az network nsg rule delete --resource-group rg-ailab-savitha --nsg-name nsg-db --name "DenyAppSubnet" 2>/dev/null; \
ssh labadmin@10.0.2.10 "sudo iptables -D INPUT -s 10.0.1.0/24 -p tcp --dport 5432 -j DROP" 2>/dev/null; \
echo "✓ ABORT COMPLETE — VERIFY ALL SERVICES RUNNING"
```

---

## MONITORING DASHBOARDS (Keep Open During Tests)

| Dashboard | URL / Command | Purpose |
|-----------|---------------|---------|
| Azure Portal Metrics | [Portal](https://portal.azure.com) → rg-ailab-savitha → VM → Metrics | CPU, Memory, Disk IOPS |
| App Insights | Application Insights resource → Performance | API latency, request count |
| SSH vm-app | `ssh labadmin@10.0.1.10` | Real-time `top`, logs |
| SSH vm-db | `ssh labadmin@10.0.2.10` | PostgreSQL queries, connections |
| RDP vm-win | Bastion RDP → vm-win | Event Viewer, Performance Monitor |
| Azure CLI Metrics | `az monitor metrics list --resource /subscriptions/.../virtualMachines/vm-app` | Programmatic metric pull |

---

## CONTACTS & ESCALATION

| Role | Name | Phone | Slack |
|------|------|-------|-------|
| Test Lead | _______________ | __________ | __________ |
| On-Call Engineer | _______________ | __________ | __________ |
| Azure Admin | _______________ | __________ | __________ |
| Incident Channel | — | — | #incidents |

---

## NOTES

- **All tests are reversible within 5 minutes**
- **No data loss guaranteed** (all operations above data tier)
- **NSG propagation time:** 10–30 seconds (may cause false positive during recovery validation)
- **iptables persistence:** Not saved; rules lost on reboot (fine for test)
- **RTO targets:**
  - Scenario A: 5 min (auto-expire stress)
  - Scenario B: 5 min (auto-expire connections)
  - Scenario C: 5 min (instant file removal)
  - Scenario D: 5 min (NSG deletion + propagation)
  - Scenario E: 5 min (service restart)

---

**Last Updated:** 2026-06-16  
**Test Runbook Version:** 1.0
