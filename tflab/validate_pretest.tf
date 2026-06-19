# validate_pretest.tf
# Companion outputs file for pre-test validation reference
# Only contains outputs; uses variables and provider from main.tf

# Local reference values for test commands
locals {
  test_ips = {
    vm_app = "10.0.1.10"
    vm_db  = "10.0.2.10"
    vm_win = "10.0.1.20"
  }
  
  test_subnets = {
    app = "10.0.1.0/24"
    db  = "10.0.2.0/24"
  }
}

# Output pre-test commands for reference
output "pretest_commands" {
  description = "Commands to run before resilience tests"
  value = {
    test_ssh_app     = "ssh -i ~/.ssh/id_rsa labadmin@${local.test_ips.vm_app}"
    test_ssh_db      = "ssh -i ~/.ssh/id_rsa labadmin@${local.test_ips.vm_db}"
    test_db_query    = "psql -h ${local.test_ips.vm_db} -U labuser -d labdb -c \"SELECT NOW();\""
    check_cpu_app    = "top -b -n 1 | grep 'Cpu(s)'"
    check_disk_app   = "df -h / | tail -1"
    check_connections = "psql -h ${local.test_ips.vm_db} -U labuser -d labdb -c \"SELECT count(*) FROM pg_stat_activity;\""
  }
}

# Output infrastructure reference
output "pretest_reference" {
  description = "Infrastructure details for tests"
  value = {
    resource_group = "rg-ailab-${var.participant_name}"
    location       = var.location
    vm_app_ip      = local.test_ips.vm_app
    vm_db_ip       = local.test_ips.vm_db
    vm_win_ip      = local.test_ips.vm_win
    app_subnet     = local.test_subnets.app
    db_subnet      = local.test_subnets.db
  }
}
