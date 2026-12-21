variable "subscription_id" {
  description = "Azure subscription ID (set with TF_VAR_subscription_id)"
  type        = string
}

variable "my_ip" {
  description = "Your public IP, the only address allowed to RDP into DC01 (set with TF_VAR_my_ip)"
  type        = string
}

variable "admin_password" {
  description = "Local admin password for every VM (set with TF_VAR_admin_password, never saved in a file)"
  type        = string
  sensitive   = true
}

variable "location" {
  description = "Azure region"
  type        = string
  default     = "eastus"
}

variable "admin_username" {
  description = "Local admin username for every VM"
  type        = string
  default     = "labadmin"
}

variable "server_size" {
  description = "VM size for DC01, FS01, FS02 (2 vCPU, 4 GB)"
  type        = string
  default     = "Standard_D2as_v4"
}

variable "client_size" {
  description = "VM size for CLIENT01 (Windows 11 needs 4 GB)"
  type        = string
  default     = "Standard_D2as_v4"
}

variable "server_image_sku" {
  description = "Windows Server image SKU (30 GB small-disk, Gen2)"
  type        = string
  default     = "2022-datacenter-smalldisk-g2"
}

variable "client_image_sku" {
  description = "Windows 11 Pro image SKU"
  type        = string
  default     = "win11-24h2-pro"
}
