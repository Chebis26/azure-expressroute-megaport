variable "subscription_id" {
  description = "Azure Subscription ID"
  type        = string
}

variable "azure_region" {
  description = "Azure region for all resources"
  type        = string
  default     = "eastus"
}

variable "hub_vnet_cidr" {
  description = "CIDR for the hub VNet"
  type        = string
  default     = "10.2.0.0/16"
}

variable "gateway_subnet_cidr" {
  description = "CIDR for GatewaySubnet — must be /27 or larger"
  type        = string
  default     = "10.2.255.0/27"
}

variable "firewall_subnet_cidr" {
  description = "CIDR for AzureFirewallSubnet — must be /26 or larger"
  type        = string
  default     = "10.2.254.0/26"
}

variable "er_peering_location" {
  description = "ExpressRoute peering location — must match your Megaport PoP"
  type        = string
  # Run: az network express-route list-service-providers --query "[?name=='Megaport'].peeringLocations[]"
}

variable "er_bandwidth_mbps" {
  description = "ExpressRoute circuit bandwidth in Mbps"
  type        = number
  default     = 1000
  validation {
    condition     = contains([50, 100, 200, 500, 1000, 2000, 5000, 10000], var.er_bandwidth_mbps)
    error_message = "Bandwidth must be a valid ExpressRoute tier (50, 100, 200, 500, 1000, 2000, 5000, 10000)."
  }
}

variable "bgp_auth_key" {
  description = "MD5 BGP authentication key — must match Megaport MCR private peering config"
  type        = string
  sensitive   = true
}
