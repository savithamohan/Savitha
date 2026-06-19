output "resource_group_name" {
  description = "Resource group created for the capstone environment"
  value       = azurerm_resource_group.this.name
}

output "vm_public_ip" {
  description = "Public IP address for the Linux operator VM"
  value       = azurerm_public_ip.vm.ip_address
}

output "vm_private_ip" {
  description = "Private IP address for the Linux operator VM"
  value       = azurerm_network_interface.vm.private_ip_address
}

output "postgres_host" {
  description = "PostgreSQL host (localhost — DB runs on the operator VM)"
  value       = "127.0.0.1"
}

output "postgres_admin_username" {
  description = "Administrator username for PostgreSQL"
  value       = var.postgres_admin_username
}

output "postgres_admin_password" {
  description = "Administrator password for PostgreSQL"
  value       = random_password.postgres_admin.result
  sensitive   = true
}

output "ssh_private_key_pem" {
  description = "Generated private key for SSH access to the VM"
  value       = tls_private_key.ssh.private_key_pem
  sensitive   = true
}

output "operator_ssh_command" {
  description = "Convenience SSH command for the operator VM"
  value       = "ssh -i finbridge-capstone.pem ${var.admin_username}@${azurerm_public_ip.vm.ip_address}"
}