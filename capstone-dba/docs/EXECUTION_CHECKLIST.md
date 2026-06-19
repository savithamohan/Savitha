# Execution Checklist

## Build

- [ ] `terraform fmt -check -recursive`
- [ ] `terraform init`
- [ ] `terraform validate`
- [ ] `tflint`
- [ ] `terraform plan -out capstone.tfplan`
- [ ] bounded-scope review of `terraform show -no-color capstone.tfplan`
- [ ] `terraform apply capstone.tfplan`
- [ ] post-apply `terraform plan` returns `No changes`

## Arm

- [ ] copied `ops-scripts/` to the VM
- [ ] `./baseline-db-check.sh`
- [ ] `./restore-connection-storm.sh --self-test`
- [ ] captured baseline evidence

## Break And Detect

- [ ] ran `./inject-connection-storm.sh`
- [ ] captured fault-active evidence
- [ ] recorded alert order with timestamps
- [ ] saved AI diagnosis prompt and response summary

## Resolve

- [ ] ran `./restore-connection-storm.sh`
- [ ] captured recovered evidence
- [ ] reran `./baseline-db-check.sh`
- [ ] completed RCA and handover documents