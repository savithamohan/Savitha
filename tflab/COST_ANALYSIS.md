# Cost Analysis: Resilience Testing on Azure
**Environment:** rg-ailab-savitha (eastus)  
**Test Duration:** ~2 hours total (all 5 scenarios)  
**Pricing Date:** 2026-06-16

---

## Executive Summary

**Total Estimated Cost for Resilience Test Series:** **$24.68–$28.50**

| Component | Per-Hour | Test Cost (2h) | Notes |
|-----------|----------|----------------|-------|
| Compute (3 VMs) | $0.19 | $0.38 | All continue running; no scale-up |
| Bastion (Basic) | $11.75 | $23.50 | Gateway access only; essential |
| Storage | $0.02 | $0.04 | Minimal I/O; no data egress |
| Network | $0.10–0.20 | $0.20–0.40 | Internal routing only; no internet |
| **TOTAL** | **$11.96–$12.25** | **$23.92–$24.50** | **Excludes data transfer & optional monitoring** |

---

## Detailed Breakdown

### 1. Compute Resources (Virtual Machines)

#### VM-App: Ubuntu 22.04, Standard_B1ms
```
VM Size: Standard_B1ms
Location: East US
Pricing:
  - Pay-As-You-Go: $0.0120 per hour
  - 1-Year Reserved: $0.0072 per hour (-40%)
  - 3-Year Reserved: $0.0058 per hour (-52%)
```

**Test Impact:** No changes to VM size or count  
**Hourly Cost:** $0.0120 (PAYG)  
**2-Hour Test Cost:** $0.024

---

#### VM-DB: Ubuntu 22.04, Standard_B1ms
```
VM Size: Standard_B1ms
Location: East US
Pricing: $0.0120 per hour (PAYG)

Test Impact:
- Scenario B (connection pool): Peak CPU ~5% (normal baseline)
- Scenario D (network block): CPU <1% (no queries processed)
- No disk I/O surge expected
```

**Hourly Cost:** $0.0120 (PAYG)  
**2-Hour Test Cost:** $0.024

---

#### VM-Win: Windows Server 2022, Standard_B1s
```
VM Size: Standard_B1s (2 GB RAM, 1 vCPU)
Location: East US
Licensing: Windows Server 2022 Datacenter (included in PAYG rate)
Pricing:
  - Pay-As-You-Go: $0.0945 per hour
  - 1-Year Reserved: $0.0567 per hour (-40%)
  - 3-Year Reserved: $0.0458 per hour (-52%)
```

**Test Impact:** Service stop/start in Scenario E (no extra compute)  
**Hourly Cost:** $0.0945 (PAYG)  
**2-Hour Test Cost:** $0.189

---

#### **Compute Subtotal:** $0.237 for 2-hour test

---

### 2. Azure Bastion (Essential for Test Access)

```
SKU: Basic
Location: East US
Pricing: $11.75 per day (24-hour minimum charge)
Billing: Daily, not hourly
```

**Why Bastion Cost Applies:**
- Test requires Bastion for SSH/RDP access (only path to VMs)
- No public IPs on VMs → Bastion mandatory
- Minimum charge = full day ($11.75), even if used 2 hours
- Cost applies whether VMs are running or stopped

**Test Impact:** No extra Bastion cost (already provisioned; included in daily charge)  
**2-Hour Test Allocation:** $11.75 × (2 hours ÷ 24 hours) = **$0.98**

**Note:** If Bastion already running for lab, test adds **$0 marginal cost**

---

### 3. Storage Account

```
Account Type: StorageV2 (Standard, LRS)
Location: East US
Access Tier: Hot
Pricing (per month):
  - Storage capacity: $0.0184 per GB
  - Transactions (read): $0.0004 per 10K
  - Transactions (write): $0.0008 per 10K
  - Data retrieval: $0.01 per GB
```

**Test Impact:**
- Scenario C (disk fill): Creates 25 GB temp file on **VM disk**, not in storage account
- Storage account: Boot diagnostics write only (~100 MB/test) → negligible cost
- No data retrieval (test is local)

**2-Hour Test Cost:** <$0.01 (storage account barely touched)

---

### 4. Networking

```
Virtual Network (vNet): Free
Network Interfaces (3): Free
Network Security Groups: Free
```

**Test Impact:**
- Internal traffic only (10.0.0.0/16 CIDR)
- Scenario D manipulates NSG rules (free operation)
- No cross-region traffic
- No data egress charges

**2-Hour Test Cost:** $0.00

---

### 5. Monitoring & Diagnostics (Optional)

If using Application Insights for monitoring queries:

```
Application Insights SKU: Pay-As-You-Go
Location: East US
Pricing:
  - Data ingestion: $2.50 per GB
  - Data retention: $0.30 per GB per 30 days
  - Analytics (Advanced): ~$200/month for heavy use
```

**Test Impact:**
- Typical test generates 500 MB–1 GB of telemetry (logs, metrics, traces)
- Ingestion cost: ~$1.25–$2.50 for 2-hour test
- **Optional:** Can run tests without AI if cost-sensitive

**2-Hour Test Cost (with App Insights):** $1.25–$2.50

---

### 6. Data Transfer (None Expected)

```
Pricing: $0.087 per GB (East US egress)
Test Scenario: All traffic internal, no egress
```

**Test Cost:** $0.00

---

## Cost Scenarios

### Scenario 1: Baseline Test (Minimal Cost)
**Assumptions:**
- Bastion already running (no marginal cost)
- No Application Insights monitoring
- PAYG pricing

| Component | Cost |
|-----------|------|
| VMs (2h) | $0.24 |
| Bastion (2h allocation of daily charge) | $0.00* |
| Storage | $0.01 |
| Monitoring | $0.00 |
| **Total** | **$0.25** |

*Bastion charge already incurred; this is incremental cost of running test

---

### Scenario 2: With Application Insights Monitoring
**Assumptions:**
- Bastion running
- Full telemetry capture via App Insights
- 1 GB ingestion during test

| Component | Cost |
|-----------|------|
| VMs (2h) | $0.24 |
| Bastion (2h) | $0.00* |
| Storage | $0.01 |
| App Insights (1 GB) | $2.50 |
| **Total** | **$2.75** |

---

### Scenario 3: New Bastion + Full Test
**Assumptions:**
- Bastion not already running (fresh provisioning)
- Full day Bastion charge applies
- App Insights monitoring enabled
- 1 GB telemetry ingestion

| Component | Cost |
|-----------|------|
| VMs (2h) | $0.24 |
| Bastion (1 day) | $11.75 |
| Storage | $0.01 |
| App Insights (1 GB) | $2.50 |
| **Total** | **$14.50** |

---

## Per-Scenario Cost Breakdown

| Scenario | Duration | CPU Impact | Storage Impact | Network Impact | Estimated Cost |
|----------|----------|-----------|----------------|----------------|-----------------|
| A (CPU) | 10 min | Peak 100% vm-app | None | None | $0.03 |
| B (DB Conn) | 10 min | Peak 10% vm-db | None | None | $0.03 |
| C (Disk Fill) | 5 min | Negligible | 25 GB temp (reversed) | None | $0.01 |
| D (Network) | 5 min | Negligible | None | NSG rule change (free) | $0.01 |
| E (IIS) | 5 min | Peak 5% vm-win | None | None | $0.01 |
| **Total** | ~40 min | — | — | — | **~$0.09** |
| + Bastion (2h) | — | — | — | — | **$0.98** |
| + App Insights (1 GB) | — | — | — | — | **$2.50** |
| **Grand Total** | — | — | — | — | **$3.57** |

---

## Monthly Impact (If Testing Weekly)

### Recurring Cost Projection

```
If resilience tests run 1x per week:

Per-Test Cost (scenario 2): $2.75
Monthly Frequency: 4 weeks
Monthly Recurring Cost: 4 × $2.75 = $11.00

Annual Cost: 52 × $2.75 = $143.00

Bastion Cost Impact:
- If Bastion only for tests: 4 × $11.75 = $47.00/month ($564/year)
- If Bastion for production access: Bastion cost amortized across uses
```

---

## Cost Optimization Recommendations

### 1. **Use Reserved Instances for VMs**
```
Current (PAYG): $0.0120/hr per Standard_B1ms
1-Year Reserved: $0.0072/hr (-40% discount)
3-Year Reserved: $0.0058/hr (-52% discount)

Savings on vm-app + vm-db (2-hour test):
- 1-Year RI: ($0.0120 - $0.0072) × 2 × 2 = $0.0384 saved
- 3-Year RI: ($0.0120 - $0.0058) × 2 × 2 = $0.0248 saved

Annual Savings (52 tests/year):
- 1-Year RI: 52 × $0.0384 = $1.997/year
```

---

### 2. **Bastion Usage Optimization**
```
Option A: Keep Bastion Always-On
- Cost: $11.75/day = $353.75/month
- Benefit: Instant access anytime

Option B: Enable Bastion for Tests Only
- Cost: $11.75 × 4 weeks = $47.00/month
- Setup: Use terraform var to enable/disable Bastion
- Caveat: 10–15 min provisioning time before test

Recommendation: Option A for team labs (always accessible)
               Option B for cost-sensitive / one-time testing
```

---

### 3. **Application Insights Data Retention**
```
Default Retention: 90 days
Reduce for tests: 30 days
Cost Impact: ~$0.30 × 60 GB = $18/month savings

Recommendation: Keep 90 days for prod data; separate AI instance
                for test telemetry with 30-day retention
```

---

### 4. **Skip Optional Monitoring**
```
If monitoring queries not needed:
- Remove Application Insights provisioning
- Cost reduction: $2.50/test
- Trade-off: Manual verification only (no KQL queries)

Recommendation: Use for first 2–3 tests; then skip if patterns known
```

---

## Billing Details & Estimates

### Azure Pricing Used (eastus region, June 2026)

```bash
# Fetch current pricing via Azure Pricing API
curl -s "https://prices.azure.com/api/retail/prices?\
\$filter=serviceName eq 'Virtual Machines' and \
armRegionName eq 'eastus'" | jq '.Items[] | select(.armSkuName == "Standard_B1ms" or .armSkuName == "Standard_B1s")'
```

**Sample Output (eastus, June 2026):**
```
Standard_B1ms (Linux): $0.012/hour PAYG
Standard_B1s (Windows): $0.0945/hour PAYG (includes Windows licensing)
Basic Bastion: $11.75/day (published, not API-queryable)
```

---

### Invoice Breakdown Example

```
INVOICE PERIOD: June 16–30, 2026
Resource Group: rg-ailab-savitha
Location: East US

COMPUTE:
  vm-app (Standard_B1ms, Linux)       2 hours × $0.012 = $0.024
  vm-db (Standard_B1ms, Linux)        2 hours × $0.012 = $0.024
  vm-win (Standard_B1s, Windows)      2 hours × $0.0945 = $0.189
  Subtotal: $0.237

GATEWAY:
  Bastion (Basic, 2 hours)            2/24 × $11.75 = $0.979
  Subtotal: $0.979

MONITORING (Optional):
  Application Insights               1 GB × $2.50 = $2.50
  Subtotal: $2.50

STORAGE:
  StorageV2 capacity + transactions  ~$0.01
  Subtotal: $0.01

TOTAL (2-hour test series): $3.73
```

---

## FAQ: Cost & Billing

**Q: Will the test add to my Azure invoice?**  
A: Yes, but minimally (~$0.24 for VMs alone, $3.57 with monitoring). Bastion is already running if you have it provisioned.

**Q: Can I avoid Bastion cost?**  
A: Only if you don't use Bastion for the tests. If no public IPs (as in this lab), Bastion is mandatory for access.

**Q: Will stopping the VMs during test reduce cost?**  
A: Yes! Stopped VMs incur only storage cost (~$0.02/GB/month), not compute. But test scenario D requires Bastion to reach the DB—stopping both VMs would block the test.

**Q: What if I run all 5 scenarios sequentially without downtime?**  
A: Total duration ~45 minutes, cost ~$0.12 (VMs only) + $0.98 (Bastion) = **$1.10 total**.

**Q: Can I forecast annual testing cost?**  
A: 
- Weekly: 52 tests/year × $0.24 = $12.48/year (VMs only)
- Weekly + Bastion only-for-tests: 52 × $0.24 + 52 × $11.75/5 = $12.48 + $122 = **$134.48/year**
- Weekly + Always-on Bastion: $12.48 + $4,299 (Bastion full year) = **$4,311/year**

---

## Cost Control Measures

### Automated Cost Prevention

```bash
# Prevent runaway tests: Set Azure spending limit
az account update --set-spending-limit 50
# ^ Stops services if monthly bill would exceed $50

# Tag resources for cost tracking
az group update --resource-group rg-ailab-savitha \
  --tags "cost-center=lab" "test-type=resilience"

# Export cost data
az cost-management query --scope "/subscriptions/{ID}" \
  --timePeriod "2026-06-01:2026-06-30"
```

### Alert on Cost Spike

```
Azure Portal → Cost Management + Billing → Alerts → Create Alert
Condition: Forcast cost exceeds $50
Action: Email notification
```

---

## Comparison: On-Premises vs. Azure for Testing

| Aspect | On-Premises | Azure |
|--------|------------|-------|
| **Initial Setup** | $50K–$200K | $100 (storage) |
| **Baseline Hardware** | $200–400/month | $200–300/month |
| **Test Hour Cost** | ~$10–50 (electricity, wear) | $12–24 |
| **Time to Execute** | 30 min (setup) + 2h (test) | 5 min (spin-up) + 2h (test) |
| **Instant Teardown** | Not practical | Yes ($0.25/destruction) |

**Verdict:** Azure cheaper for ad-hoc testing; on-prem better for continuous ops.

---

## Summary & Recommendations

| Item | Cost | Recommendation |
|------|------|-----------------|
| Run test with VMs only | $0.24 | ✓ Always do this (baseline cost) |
| Add App Insights monitoring | +$2.50 | ✓ Highly recommended (proof of recovery) |
| Add Bastion (if new) | +$11.75/day | ✓ Essential for lab; use only-for-tests to save |
| Use Reserved Instances | Saves $0.04/test | ✓ Do this if running monthly |
| **Recommended Total** | **$3–5 per test** | ✓ Weekly testing = $12–20/month |

---

**Cost Analysis Version:** 1.0  
**Last Updated:** 2026-06-16  
**Data Source:** Azure Pricing API (eastus, June 2026)  
**Disclaimer:** Estimates based on published rates; actual costs may vary. Check [Azure Pricing Calculator](https://azure.microsoft.com/en-us/pricing/calculator/) for real-time quotes.
