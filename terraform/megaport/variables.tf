variable "megaport_access_key" {
  description = "Megaport API access key"
  type        = string
  sensitive   = true
}

variable "megaport_secret_key" {
  description = "Megaport API secret key"
  type        = string
  sensitive   = true
}

variable "prefix" {
  description = "Prefix for all Megaport resource names"
  type        = string
  default     = "CORP"
}

variable "megaport_pop_name" {
  description = "Megaport PoP location name — must match Azure peering location"
  type        = string
  # Example: "Equinix DC2", "Equinix LA1", "Digital Realty ATL1"
}

variable "port_speed_mbps" {
  description = "Physical port speed in Mbps (1000 or 10000)"
  type        = number
  default     = 1000
  validation {
    condition     = contains([1000, 10000], var.port_speed_mbps)
    error_message = "Port speed must be 1000 (1G) or 10000 (10G)."
  }
}

variable "mcr_speed_mbps" {
  description = "MCR throughput capacity in Mbps"
  type        = number
  default     = 1000
}

variable "vxc_rate_limit_mbps" {
  description = "VXC rate limit for CE router connections in Mbps"
  type        = number
  default     = 500
}

variable "azure_vxc_rate_limit_mbps" {
  description = "VXC rate limit for Azure connections — must match ER circuit bandwidth"
  type        = number
  default     = 1000
}

variable "contract_term_months" {
  description = "Contract term in months (1, 12, or 24)"
  type        = number
  default     = 12
  validation {
    condition     = contains([1, 12, 24], var.contract_term_months)
    error_message = "Contract term must be 1, 12, or 24 months."
  }
}

variable "azure_er_service_key" {
  description = "Azure ExpressRoute circuit service key (from az network express-route show)"
  type        = string
  sensitive   = true
}
