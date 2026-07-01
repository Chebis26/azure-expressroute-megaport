# Azure ExpressRoute + Megaport — Redundant Hybrid Connectivity

[![Azure](https://img.shields.io/badge/Azure-ExpressRoute-0078D4?logo=microsoft-azure)](https://azure.microsoft.com/)
[![Megaport](https://img.shields.io/badge/Megaport-MCR_Connectivity-E5004C)](https://www.megaport.com/)
[![BGP](https://img.shields.io/badge/Protocol-BGP_RFC_4271-blue)](https://www.rfc-editor.org/rfc/rfc4271)
[![Terraform](https://img.shields.io/badge/IaC-Terraform-623CE4?logo=terraform)](https://www.terraform.io/)

> Production-grade Azure ExpressRoute setup using Megaport as the Network Service Provider (NSP). Full redundancy with dual CE routers, dual MSEEs, BFD sub-second failover, and BGP dynamic routing throughout.

---

## Architecture Overview

```
ON-PREMISES DATA CENTER          MEGAPORT                    AZURE
┌─────────────────────┐    ┌──────────────────┐    ┌─────────────────────┐
│  CE Router A        │    │                  │    │  MSEE-1 (Primary)   │
│  AS 65001 PRIMARY   │────│   MCR            │────│                     │
│  LOCAL_PREF 200     │    │   AS 133937      │    │  MSEE-2 (Secondary) │
│                     │    │   Virtual BGP    │────│                     │
│  CE Router B        │────│   Route Hub      │    │  ER Gateway         │
│  AS 65001 SECONDARY │    │                  │    │  ErGw2AZ (AZ-HA)    │
│  LOCAL_PREF 100     │    │  VXC A (VLAN100) │    │                     │
│                     │    │  VXC B (VLAN200) │    │  Hub VNet           │
│  BFD <1s failover   │    │  VXC→Azure       │    │  10.2.0.0/16        │
│                     │    │  VXC→Azure(sec)  │    │  Azure Firewall Prem│
│  Corporate LAN      │    │                  │    │                     │
│  10.10.0.0/16       │    │  Terraform       │    │  Spoke VNets        │
└─────────────────────┘    └──────────────────┘    └─────────────────────┘
```

### Redundancy Model

| Layer | Redundancy | Recovery Time |
|-------|-----------|---------------|
| On-prem router | Dual CE (A/B) + BFD | < 1 second |
| Physical circuit | Two Megaport Ports (separate patch panels) | Physical failover |
| MCR to on-prem | Two VXCs (VLAN 100 / VLAN 200) | BGP reconvergence |
| MCR to Azure | Two VXCs → two MSEEs | Automatic |
| Azure Gateway | ErGw2AZ (spans 3 AZs) | Zone failure transparent |
| BGP path preference | LOCAL_PREF 200 primary / 100 backup | Dynamic routing |

---

## Repository Structure

```
azure-expressroute-megaport/
├── terraform/
│   ├── megaport/
│   │   ├── main.tf          # Ports, MCR, VXCs
│   │   ├── variables.tf
│   │   └── outputs.tf
│   └── azure/
│       ├── main.tf          # ER circuit, gateway, hub VNet
│       ├── variables.tf
│       └── outputs.tf
├── configs/
│   └── cisco/
│       ├── ce-router-a.conf # Primary CE — LOCAL_PREF 200 + BFD
│       └── ce-router-b.conf # Secondary CE — LOCAL_PREF 100 + BFD
├── scripts/
│   ├── validate_bgp.sh      # Verify BGP sessions on all peers
│   └── monitor_er.py        # CloudWatch/Azure Monitor ER health check
├── .github/
│   └── workflows/
│       └── terraform-validate.yml
└── docs/
    └── deployment-guide.md
```

---

## Phase-by-Phase Deployment

### Phase 1 — Order Megaport Ports (Lead Time: 5–15 Business Days)

> **Start here first.** Physical cross-connect provisioning is the longest step.

```bash
cd terraform/megaport/
terraform init
terraform plan -var-file="prod.tfvars"
terraform apply -target=megaport_port.primary -target=megaport_port.secondary
```

After `apply`, Megaport generates a **Letter of Authorization (LOA)**. Submit this to your colocation DC to provision the physical cross-connect fiber.

**Verify port status:**
```bash
curl -s -H "Authorization: Bearer $MEGAPORT_TOKEN" \
  "https://api.megaport.com/v2/product/$PORT_UID" \
  | jq '.data.provisioningStatus'
# Expected: "LIVE"
```

---

### Phase 2 — Create the MCR (Megaport Cloud Router)

```bash
terraform apply -target=megaport_mcr.hub
```

The MCR is your virtual Layer 3 routing hub. It will terminate BGP from:
- Your CE routers (eBGP → AS 65001)
- Azure MSEEs (eBGP → AS 12076)

**MCR BGP IP plan:**

| Connection | MCR IP | CE/MSEE IP | VLAN | BGP ASN |
|-----------|--------|-----------|------|---------|
| CE Router A | 169.254.0.2/30 | 169.254.0.1/30 | 100 | 65001 |
| CE Router B | 169.254.0.6/30 | 169.254.0.5/30 | 200 | 65001 |
| Azure MSEE-1 | 169.254.20.0/30 | Azure-managed | 300 | 12076 |
| Azure MSEE-2 | 169.254.20.4/30 | Azure-managed | 400 | 12076 |

---

### Phase 3 — Create VXCs from MCR to CE Routers

```bash
terraform apply -target=megaport_vxc.mcr_to_ce_a -target=megaport_vxc.mcr_to_ce_b
```

---

### Phase 4 — Create Azure ExpressRoute Circuit

```bash
cd ../azure/
terraform apply -target=azurerm_express_route_circuit.main

# Extract service key for Megaport
terraform output express_route_service_key
```

> Copy the **service key** — you need it in Phase 5 to authorize Megaport to connect to your circuit.

---

### Phase 5 — Connect MCR to Azure (VXC to ExpressRoute)

```bash
# Back to Megaport Terraform
cd ../megaport/
terraform apply -target=megaport_vxc.mcr_to_azure_primary \
                -target=megaport_vxc.mcr_to_azure_secondary
```

Azure provisions two MSEEs automatically per circuit. You must create **two VXCs** (one to each MSEE) to achieve redundancy.

---

### Phase 6 — Configure Azure Private Peering + ER Gateway

```bash
cd ../azure/
terraform apply -target=azurerm_express_route_circuit_peering.private
# Then:
terraform apply -target=azurerm_virtual_network_gateway.er_gw
# ⏱ Gateway provisioning takes 30-45 minutes
terraform apply -target=azurerm_virtual_network_gateway_connection.er_conn
```

---

### Phase 7 — Configure CE Routers (Cisco IOS-XE)

Apply configs from `configs/cisco/`:

```bash
# CE Router A — Primary
ssh admin@10.10.1.1 < configs/cisco/ce-router-a.conf

# CE Router B — Secondary  
ssh admin@10.10.1.2 < configs/cisco/ce-router-b.conf
```

---

## Validation

```bash
# Run full BGP validation script
chmod +x scripts/validate_bgp.sh
./scripts/validate_bgp.sh

# Check Azure route tables (on-prem prefixes must appear)
az network express-route list-route-tables \
  --name erc-corp-to-azure \
  --resource-group rg-hub-network \
  --peering-name AzurePrivatePeering \
  --path primary \
  --query "value[*].{Prefix:network,NextHop:nextHop,AS_Path:asPath}" \
  --output table

# Check routes learned by ER Gateway
az network vnet-gateway list-learned-routes \
  --name ergw-hub \
  --resource-group rg-hub-network \
  --query "value[*].{Prefix:prefix,NextHop:nextHop,Source:sourcePeer}" \
  --output table

# Cisco CE verification
# show bgp summary
# show bgp ipv4 unicast 10.2.0.0/16
# show bfd neighbors detail
```

---

## BGP Path Selection Logic

```
BGP Decision Order (RFC 4271):
1. Highest WEIGHT (Cisco-specific, local only)
2. Highest LOCAL_PREF ← KEY CONTROL POINT
   Primary CE:   LOCAL_PREF 200
   Secondary CE: LOCAL_PREF 100
3. Locally originated (network/aggregate)
4. Shortest AS_PATH
5. Lowest Origin (IGP < EGP < Incomplete)
6. Lowest MED
7. eBGP over iBGP
8. Lowest IGP metric to next-hop
9. Lowest BGP Router-ID

Result: Traffic always prefers CE Router A → MCR → MSEE-1 (primary)
        Automatic failover to CE Router B path if primary goes down
```

---

## Failure Scenarios & Recovery

### Scenario 1: CE Router A physical failure
- BFD detects loss in < 900ms (300ms × 3 multiplier)
- BGP session withdraws from MCR
- MCR shifts traffic to CE Router B (LOCAL_PREF 100 still active)
- **RTO: < 1 second**

### Scenario 2: Primary VXC failure (MCR → MSEE-1)
- MCR BGP to MSEE-1 goes down
- Azure shifts to MSEE-2 VXC automatically
- BGP reconverges
- **RTO: < 30 seconds**

### Scenario 3: Azure Availability Zone failure
- ErGw2AZ spans 3 AZs — one zone failure is transparent
- Gateway continues operating on remaining zones
- **RTO: None (no impact)**

### Scenario 4: Full Megaport MCR failure
- Configure a second MCR in a different Megaport PoP for critical production
- Connect both CE routers to both MCRs with different LOCAL_PREF values
- **RTO: BGP reconvergence time (~30-90 seconds)**

---

## Cost Estimate (1 Gbps circuit, US regions)

| Component | Monthly Cost (est.) |
|-----------|---------------------|
| Azure ExpressRoute Premium 1 Gbps | ~$1,400 |
| Azure ErGw2AZ | ~$550 |
| Megaport Port A (1G) | ~$350 |
| Megaport Port B (1G) | ~$350 |
| Megaport MCR (1G) | ~$400 |
| Megaport VXCs (4 total) | ~$200 |
| **Total** | **~$3,250/month** |

> Actual costs vary by region and commitment term. 1-year terms typically 20-30% lower.

---

## Prerequisites

- Azure subscription with Contributor role
- Megaport account with billing set up
- Colocation space in a Megaport-connected PoP (or near one)
- Two CE routers (Cisco IOS-XE, ASR 1000, or Catalyst 8000V)
- Terraform >= 1.7
- Azure CLI >= 2.50
- Megaport Terraform provider ~> 1.0

## License

MIT License
