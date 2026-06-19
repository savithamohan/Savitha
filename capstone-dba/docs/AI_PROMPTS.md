# AI Prompt Log

Record the prompts you used during build, diagnosis, automation, and documentation. The programme requirement is to show prompts, not only outputs.

## Build

Prompt:

```text
Draft Terraform for Azure that creates a resource group, VNet, app subnet, a reserved DB subnet, an NSG allowing SSH only from my operator CIDR, and a public-IP Ubuntu VM that installs PostgreSQL 16 locally via cloud-init. Set max_connections low for a reversible connection-exhaustion drill.
```

What I kept:

```text
Accepted structure: RG, VNet/subnets, NSG, Ubuntu VM, cloud-init bootstrap.
Accepted behavior: low PostgreSQL max_connections for deterministic exhaustion testing.
Accepted safety controls: rollback self-test gate before fault injection.
```

What I rejected or changed:

```text
Rejected managed PostgreSQL Flexible Server design because policy and quota constraints made it non-deployable in this subscription.
Changed architecture to local PostgreSQL on the VM via cloud-init (localhost target) to preserve the DBA fault workflow.
```

## Fault Design

Prompt:

```text
Propose a reversible PostgreSQL availability fault for an Azure lab that does not change schema or delete data. I need a restore script tested before the fault runs.
```

Outcome:

```text
Chosen fault: open 30 sleeping psql sessions to consume non-superuser connection slots.
Reason: reversible, no data loss, fast to trigger, and strongly observable via pg_stat_activity and FATAL slot messages.
```

## Diagnosis

Prompt:

```text
Interpret this PostgreSQL incident evidence. Explain what is happening in plain English, rank likely root causes, list confirmation checks in order, and suggest the safest remediation sequence for Ubuntu 22.04 with PostgreSQL running locally on the VM.
```

Evidence supplied:

```text
2026-06-19T07:18:54Z inject command started with --connections 30 --duration 240
2026-06-19T07:18:57Z fault-active evidence showed:
	psql: FATAL: remaining connection slots are reserved for non-replication superuser connections
2026-06-19T07:19:02Z initial restore attempt produced same FATAL error
2026-06-19T07:19:51Z patched restore terminated 22 injected backends via postgres superuser
2026-06-19T07:19:52Z baseline check succeeded with injected_connections = 0
```

AI response summary:

```text
Most likely cause: non-superuser slot exhaustion, not host/network outage.
Key remediation guidance used: keep a privileged or reserved recovery path that does not depend on exhausted client slots.
Applied action: updated restore script to use local postgres superuser fallback and then verify normal client path recovery.
```

## RCA Drafting

Prompt:

```text
Turn this incident timeline, evidence pack, and remediation summary into an RCA with timeline, root cause, contributing factors, recovery steps, and preventative actions. Keep it factual and suitable for a receiving Ops team.
```

Final edits made by engineer:

```text
Added explicit timeline entries for failed initial restore and post-fix successful restore.
Recorded the script-level corrective action as the primary lesson learned.
Kept claims strictly to observed outputs and captured evidence files.
```

## Remediation Prompt Trail

Prompt:

```text
Restore failed under full connection exhaustion because pgadmin cannot connect. Propose the safest script-level fix that guarantees cleanup of injected sessions without touching non-fault sessions.
```

AI output used:

```text
1) Stop injector client processes first using recorded PID file.
2) Use local postgres superuser session to terminate sessions by application_name prefix (capstone_fault%).
3) Re-verify via normal pgadmin path after cleanup.
```

Engineer validation:

```text
Implemented and tested at 2026-06-19T07:19:51Z.
Observed: pg_terminate_backend returned true for 22 sessions; remaining_fault_sessions = 0; baseline check passed.
```