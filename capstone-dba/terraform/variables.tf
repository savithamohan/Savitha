variable "owner" {
  description = "Short owner or participant handle"
  type        = string
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "lab"
}

variable "location" {
  description = "Azure region"
  type        = string
  default     = "eastus"
}

variable "allowed_ssh_cidr" {
  description = "CIDR that can SSH to the VM public IP"
  type        = string
}

variable "admin_username" {
  description = "Linux VM admin username"
  type        = string
  default     = "azureuser"
}

variable "vm_size" {
  description = "Linux VM size"
  type        = string
  default     = "Standard_B2s"
}

variable "postgres_admin_username" {
  description = "PostgreSQL admin username"
  type        = string
  default     = "pgadmin"
}

variable "postgres_database_name" {
  description = "Application database name"
  type        = string
  default     = "finbridge"
}

variable "postgres_max_connections" {
  description = "max_connections for the local PostgreSQL instance (keep low to make connection-exhaustion fault realistic)"
  type        = number
  default     = 25
}
