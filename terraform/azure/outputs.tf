output "express_route_service_key" {
  description = "Service key to provide to Megaport for VXC provisioning"
  value       = azurerm_express_route_circuit.main.service_key
  sensitive   = true
}

output "express_route_circuit_id" {
  value = azurerm_express_route_circuit.main.id
}

output "er_gateway_id" {
  value = azurerm_virtual_network_gateway.er_gw.id
}

output "hub_vnet_id" {
  value = azurerm_virtual_network.hub.id
}

output "azure_firewall_private_ip" {
  description = "Azure Firewall private IP — use as next-hop in UDRs"
  value       = azurerm_firewall.hub.ip_configuration[0].private_ip_address
}
