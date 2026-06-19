# FinBridge DBA Capstone Pack

This pack covers the DBA tower scenario for the FinBridge Azure migration lab. It gives you a fresh Terraform deployment, a rollback-first fault injection workflow, evidence capture helpers, and handover documents you can use to brief an incoming Ops team.

## Scenario Choice

Tower: DBA  
Fault: PostgreSQL connection exhaustion caused by an intentional connection storm from the operator VM  
Why this choice: it is fully reversible, produces clear application and database symptoms, and lets you demonstrate build, break, detect, diagnose, restore, and handover without introducing destructive schema or data changes.

## Folder Layout

- `terraform/`: fresh Azure IaC for the resource group, VNet, subnets, NSG, and public-IP Linux VM with PostgreSQL running locally via cloud-init
- `ops-scripts/`: baseline, fault, restore, and evidence scripts intended to run on the Linux VM after SSH
- `docs/`: AI prompt log, evidence template, RCA template, execution checklist, and handover pack

## Prerequisites

- Azure CLI authenticated to the target subscription
- Terraform 1.5+
- `tflint` if you want a dedicated lint gate
- SSH client

## Phase 1: Build

1. Copy `terraform/terraform.tfvars.example` to `terraform/terraform.tfvars` and set `owner` plus `allowed_ssh_cidr`.
2. Run the Day 4 gates from `capstone-dba/terraform`.

```powershell
terraform fmt -check -recursive
terraform init
terraform validate
tflint
terraform plan -out capstone.tfplan
terraform show -no-color capstone.tfplan
```

Gate intent:

- Lint: `tflint` and `terraform validate`
- Dry-run: `terraform plan -out capstone.tfplan`
- Idempotency: rerun `terraform plan` after `terraform apply` and expect `No changes`
- Bounded scope: inspect `terraform show -no-color capstone.tfplan` and confirm only the capstone resources are in scope

3. Apply after the four gates pass.

```powershell
terraform apply capstone.tfplan
terraform output -raw ssh_private_key_pem > finbridge-capstone.pem
```

4. Lock down the SSH key and connect.

```powershell
ssh -i finbridge-capstone.pem azureuser@<vm_public_ip>
```

## Phase 2: Arm

Copy the scripts to the VM and make them executable.

```powershell
scp -i finbridge-capstone.pem -r .\ops-scripts azureuser@<vm_public_ip>:/home/azureuser/
ssh -i finbridge-capstone.pem azureuser@<vm_public_ip> "chmod +x /home/azureuser/ops-scripts/*.sh"
```

Run the restore self-test before you inject the fault. The fault script will refuse to run until that proof exists.

```bash
cd /home/azureuser/ops-scripts
./baseline-db-check.sh
./restore-connection-storm.sh --self-test
./collect-evidence.sh baseline
```

## Phase 3: Break And Detect

```bash
cd /home/azureuser/ops-scripts
./inject-connection-storm.sh --connections 45 --duration 600
./collect-evidence.sh fault-active
```

Expected indicators:

- `pg_isready` starts failing or slows noticeably
- `pg_stat_activity` shows many `capstone_fault` sessions
- Application queries from the VM return `too many clients already` or wait longer than baseline
- The database host is `127.0.0.1`, which helps isolate symptoms to connection pressure rather than external network path failure

## Phase 4: Diagnose And Resolve

Use the prompts in `docs/AI_PROMPTS.md` with the captured evidence. Confirm the hypothesis against live data, then restore.

```bash
cd /home/azureuser/ops-scripts
./restore-connection-storm.sh
./collect-evidence.sh recovered
./baseline-db-check.sh
```

Recovery target:

- `pg_isready` returns success
- `SELECT now()` succeeds
- active connection count falls back near baseline
- no injected `capstone_fault` sessions remain

## Deliverables To Hand Over

- Completed `docs/AI_PROMPTS.md` with your actual prompts and AI outputs
- Completed `docs/EVIDENCE_LOG.md` or exported notes with UTC timestamps
- Completed `docs/RCA.md`
- Completed `docs/HANDOVER.md`
- `terraform plan` and post-apply `terraform plan` outputs proving dry-run and idempotency

## Submission Summary

- IaC module: `terraform/` with gate notes: Lint passed (`terraform fmt -check -recursive` and `terraform validate` clean), Dry-Run passed (`terraform plan -out capstone.tfplan` completed), Idempotency passed (`terraform plan -detailed-exitcode` returned no changes), Bounded Scope passed (`terraform show -no-color capstone.tfplan` showed no out-of-scope actions).
- Fault and restore scripts: `ops-scripts/inject-connection-storm.sh` and `ops-scripts/restore-connection-storm.sh`; restore was tested first via `./restore-connection-storm.sh --self-test` before any fault injection.
- Evidence log: ordered, timestamped break/detect/restore observations are in `docs/EVIDENCE_LOG.md`.
- Prompt library: diagnosis and remediation prompt trail with keep/change/reject notes is in `docs/AI_PROMPTS.md`.
- RCA document: summary, timeline, root cause, fix, recovery confirmation, and preventive actions are in `docs/RCA.md`.