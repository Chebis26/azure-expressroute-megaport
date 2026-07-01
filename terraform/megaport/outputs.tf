output "mcr_product_uid" {
  description = "MCR product UID — reference in other Terraform configs"
  value       = megaport_mcr.hub.product_uid
}

output "port_a_uid" {
  description = "Primary port UID"
  value       = megaport_port.primary.product_uid
}

output "port_b_uid" {
  description = "Secondary port UID"
  value       = megaport_port.secondary.product_uid
}

output "vxc_ce_a_uid" {
  description = "VXC to CE Router A"
  value       = megaport_vxc.mcr_to_ce_a.product_uid
}

output "vxc_ce_b_uid" {
  description = "VXC to CE Router B"
  value       = megaport_vxc.mcr_to_ce_b.product_uid
}

output "vxc_azure_primary_uid" {
  description = "VXC to Azure MSEE-1 (primary)"
  value       = megaport_vxc.mcr_to_azure_primary.product_uid
}

output "vxc_azure_secondary_uid" {
  description = "VXC to Azure MSEE-2 (secondary)"
  value       = megaport_vxc.mcr_to_azure_secondary.product_uid
}

output "bgp_ip_plan" {
  description = "BGP IP addressing summary for CE router configuration"
  value = {
    ce_a_interface_ip  = "169.254.0.1/30"
    mcr_ce_a_peer_ip   = "169.254.0.2"
    ce_b_interface_ip  = "169.254.0.5/30"
    mcr_ce_b_peer_ip   = "169.254.0.6"
    mcr_asn            = "133937"
    on_prem_asn        = "65001"
  }
}
