terraform {
  required_version = ">= 1.7"
  required_providers {
    megaport = {
      source  = "megaport/megaport"
      version = "~> 1.0"
    }
  }
  backend "s3" {
    bucket         = "tfstate-enterprise"
    key            = "megaport/expressroute/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "tfstate-locks"
  }
}

provider "megaport" {
  access_key            = var.megaport_access_key
  secret_key            = var.megaport_secret_key
  accept_purchase_terms = true
  environment           = "production"
}

# ---------------------------------------------------------------------------
# DATA SOURCES
# ---------------------------------------------------------------------------

data "megaport_location" "pop" {
  name    = var.megaport_pop_name   # e.g. "Equinix DC2"
  has_mcr = true
}

# ---------------------------------------------------------------------------
# PORTS — one per CE router (physical redundancy)
# ---------------------------------------------------------------------------

resource "megaport_port" "primary" {
  product_name  = "${var.prefix}-PORT-A-PRIMARY"
  port_speed    = var.port_speed_mbps   # 1000 or 10000
  location_id   = data.megaport_location.pop.id
  term          = var.contract_term_months

  tags = {
    Environment = "production"
    Role        = "primary-uplink"
    CE          = "ce-router-a"
  }
}

resource "megaport_port" "secondary" {
  product_name  = "${var.prefix}-PORT-B-SECONDARY"
  port_speed    = var.port_speed_mbps
  location_id   = data.megaport_location.pop.id
  term          = var.contract_term_months

  tags = {
    Environment = "production"
    Role        = "secondary-uplink"
    CE          = "ce-router-b"
  }
}

# ---------------------------------------------------------------------------
# MCR — Megaport Cloud Router (virtual BGP hub)
# ---------------------------------------------------------------------------

resource "megaport_mcr" "hub" {
  product_name = "${var.prefix}-MCR-HUB"
  port_speed   = var.mcr_speed_mbps   # MCR throughput capacity
  location_id  = data.megaport_location.pop.id

  # MCR always uses Megaport public ASN 133937
  # ASN is not configurable on the MCR itself —
  # configure peer ASNs on each VXC BGP session
}

# ---------------------------------------------------------------------------
# VXCs — MCR to CE Routers (on-prem connectivity)
# ---------------------------------------------------------------------------

# Primary: MCR → CE Router A
resource "megaport_vxc" "mcr_to_ce_a" {
  product_name = "${var.prefix}-VXC-MCR-TO-CE-A"
  rate_limit   = var.vxc_rate_limit_mbps

  a_end {
    requested_product_uid = megaport_mcr.hub.product_uid
    vlan                  = 100
  }

  b_end {
    requested_product_uid = megaport_port.primary.product_uid
    vlan                  = 100   # Must match CE Router A subinterface VLAN
  }
}

# Secondary: MCR → CE Router B
resource "megaport_vxc" "mcr_to_ce_b" {
  product_name = "${var.prefix}-VXC-MCR-TO-CE-B"
  rate_limit   = var.vxc_rate_limit_mbps

  a_end {
    requested_product_uid = megaport_mcr.hub.product_uid
    vlan                  = 200
  }

  b_end {
    requested_product_uid = megaport_port.secondary.product_uid
    vlan                  = 200
  }
}

# ---------------------------------------------------------------------------
# VXCs — MCR to Azure (MUST have two VXCs for dual MSEE redundancy)
# ---------------------------------------------------------------------------

# Primary: MCR → Azure MSEE-1
resource "megaport_vxc" "mcr_to_azure_primary" {
  product_name = "${var.prefix}-VXC-MCR-TO-AZURE-PRI"
  rate_limit   = var.azure_vxc_rate_limit_mbps

  a_end {
    requested_product_uid = megaport_mcr.hub.product_uid
    vlan                  = 300
  }

  b_end_partner_config {
    partner = "azure"
    azure_config {
      service_key = var.azure_er_service_key
    }
  }

  depends_on = [megaport_mcr.hub]
}

# Secondary: MCR → Azure MSEE-2
# Same service key — Azure automatically maps second VXC to MSEE-2
resource "megaport_vxc" "mcr_to_azure_secondary" {
  product_name = "${var.prefix}-VXC-MCR-TO-AZURE-SEC"
  rate_limit   = var.azure_vxc_rate_limit_mbps

  a_end {
    requested_product_uid = megaport_mcr.hub.product_uid
    vlan                  = 400
  }

  b_end_partner_config {
    partner = "azure"
    azure_config {
      service_key = var.azure_er_service_key
    }
  }

  depends_on = [megaport_vxc.mcr_to_azure_primary]
}
