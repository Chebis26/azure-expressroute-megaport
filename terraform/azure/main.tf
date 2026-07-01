terraform {
  required_version = ">= 1.7"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.90"
    }
  }
  backend "azurerm" {
    resource_group_name  = "rg-tfstate"
    storage_account_name = "tfstateenterprise"
    container_name       = "tfstate"
    key                  = "expressroute/terraform.tfstate"
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

# ---------------------------------------------------------------------------
# RESOURCE GROUP
# ---------------------------------------------------------------------------

resource "azurerm_resource_group" "networking" {
  name     = "rg-hub-network"
  location = var.azure_region
  tags     = local.tags
}

locals {
  tags = {
    Environment = "production"
    ManagedBy   = "terraform"
    Project     = "hybrid-connectivity"
  }
}

# ---------------------------------------------------------------------------
# HUB VIRTUAL NETWORK
# ---------------------------------------------------------------------------

resource "azurerm_virtual_network" "hub" {
  name                = "vnet-hub"
  resource_group_name = azurerm_resource_group.networking.name
  location            = azurerm_resource_group.networking.location
  address_space       = [var.hub_vnet_cidr]   # e.g. "10.2.0.0/16"
  tags                = local.tags
}

# GatewaySubnet — required name, must be /27 or larger
resource "azurerm_subnet" "gateway" {
  name                 = "GatewaySubnet"
  resource_group_name  = azurerm_resource_group.networking.name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [var.gateway_subnet_cidr]   # e.g. "10.2.255.0/27"
}

# Azure Firewall subnet
resource "azurerm_subnet" "firewall" {
  name                 = "AzureFirewallSubnet"
  resource_group_name  = azurerm_resource_group.networking.name
  virtual_network_name = azurerm_virtual_network.hub.name
  address_prefixes     = [var.firewall_subnet_cidr]  # e.g. "10.2.254.0/26"
}

# ---------------------------------------------------------------------------
# EXPRESSROUTE CIRCUIT
# ---------------------------------------------------------------------------

resource "azurerm_express_route_circuit" "main" {
  name                  = "erc-corp-to-azure"
  resource_group_name   = azurerm_resource_group.networking.name
  location              = azurerm_resource_group.networking.location
  service_provider_name = "Megaport"
  peering_location      = var.er_peering_location   # Must match Megaport PoP
  bandwidth_in_mbps     = var.er_bandwidth_mbps      # 1000 = 1 Gbps

  sku {
    tier   = "Premium"    # Premium = cross-region + Global Reach support
    family = "MeteredData"
  }

  tags = local.tags
}

# ---------------------------------------------------------------------------
# EXPRESSROUTE PRIVATE PEERING (BGP with MCR)
# ---------------------------------------------------------------------------

resource "azurerm_express_route_circuit_peering" "private" {
  peering_type                  = "AzurePrivatePeering"
  express_route_circuit_name    = azurerm_express_route_circuit.main.name
  resource_group_name           = azurerm_resource_group.networking.name
  peer_asn                      = 133937               # Megaport MCR ASN
  primary_peer_address_prefix   = "169.254.20.0/30"   # MSEE-1 BGP link
  secondary_peer_address_prefix = "169.254.20.4/30"   # MSEE-2 BGP link
  vlan_id                       = 300
  shared_key                    = var.bgp_auth_key     # MD5 auth — must match MCR config

  depends_on = [azurerm_express_route_circuit.main]
}

# ---------------------------------------------------------------------------
# EXPRESSROUTE GATEWAY — zone-redundant (ErGw2AZ)
# ---------------------------------------------------------------------------

resource "azurerm_public_ip" "er_gateway" {
  name                = "pip-ergw-hub"
  resource_group_name = azurerm_resource_group.networking.name
  location            = azurerm_resource_group.networking.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = ["1", "2", "3"]   # Zone-redundant — critical for HA
  tags                = local.tags
}

resource "azurerm_virtual_network_gateway" "er_gw" {
  name                = "ergw-hub"
  resource_group_name = azurerm_resource_group.networking.name
  location            = azurerm_resource_group.networking.location
  type                = "ExpressRoute"
  sku                 = "ErGw2AZ"   # AZ = Availability Zone redundant; 2 = 2Gbps throughput

  ip_configuration {
    name                          = "ipconfig-ergw"
    public_ip_address_id          = azurerm_public_ip.er_gateway.id
    private_ip_address_allocation = "Dynamic"
    subnet_id                     = azurerm_subnet.gateway.id
  }

  tags = local.tags

  # Gateway provisioning takes 30-45 minutes
  timeouts {
    create = "60m"
    update = "60m"
    delete = "60m"
  }
}

# ---------------------------------------------------------------------------
# CONNECT ER GATEWAY TO ER CIRCUIT
# ---------------------------------------------------------------------------

resource "azurerm_virtual_network_gateway_connection" "er_conn" {
  name                = "conn-ergw-to-erc"
  resource_group_name = azurerm_resource_group.networking.name
  location            = azurerm_resource_group.networking.location
  type                = "ExpressRoute"

  virtual_network_gateway_id = azurerm_virtual_network_gateway.er_gw.id
  express_route_circuit_id   = azurerm_express_route_circuit.main.id

  routing_weight = 10

  tags = local.tags

  depends_on = [
    azurerm_virtual_network_gateway.er_gw,
    azurerm_express_route_circuit_peering.private
  ]
}

# ---------------------------------------------------------------------------
# AZURE FIREWALL PREMIUM (hub inspection)
# ---------------------------------------------------------------------------

resource "azurerm_firewall_policy" "hub" {
  name                = "afwp-hub-premium"
  resource_group_name = azurerm_resource_group.networking.name
  location            = azurerm_resource_group.networking.location
  sku                 = "Premium"   # Premium required for IDPS + TLS inspection
  tags                = local.tags
}

resource "azurerm_public_ip" "firewall" {
  name                = "pip-afw-hub"
  resource_group_name = azurerm_resource_group.networking.name
  location            = azurerm_resource_group.networking.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = ["1", "2", "3"]
  tags                = local.tags
}

resource "azurerm_firewall" "hub" {
  name                = "afw-hub"
  resource_group_name = azurerm_resource_group.networking.name
  location            = azurerm_resource_group.networking.location
  sku_name            = "AZFW_VNet"
  sku_tier            = "Premium"
  firewall_policy_id  = azurerm_firewall_policy.hub.id
  zones               = ["1", "2", "3"]

  ip_configuration {
    name                 = "ipconfig"
    subnet_id            = azurerm_subnet.firewall.id
    public_ip_address_id = azurerm_public_ip.firewall.id
  }

  tags = local.tags
}
