variable "participant_name" {
  description = "Your participant name (lowercase, no spaces)"
  type        = string
}

variable "location" {
  description = "Azure region"
  type        = string
  default     = "eastus"
}

variable "admin_password" {
  description = "Admin password for all VMs"
  type        = string
  sensitive   = true
}

variable "bastion_enabled" {
  description = "Set to false outside lab hours to suspend Bastion (~$99/month saving). Apply with -var bastion_enabled=false to tear down, true to restore."
  type        = bool
  default     = true
}