# Deployment Guide — Azure ExpressRoute + Megaport

Step-by-step operational guide for deploying and validating the redundant hybrid connectivity stack.

---

## Prerequisites Checklist

Before starting, confirm the following:

| Item | Required |
|------|----------|
| Azure subscription with **Contributor** role | Yes |
| Megaport account with billing enabled | Yes |
| Two CE routers (Cisco IOS-XE, ASR 1000, or C8000V) | Yes |
| Colocation space in a Megaport-connected PoP | Yes |
| Terraform >= 1.7 installed | Yes |
| Azure CLI >= 2.50 installed (`az login` complete) | Yes |
| Python 3.10+ (for monitor script) | Optional |
| `MEGAPORT_ACCESS_KEY` + `MEGAPORT_SECRET_KEY` exported | Yes |
| BGP MD5 auth key chosen and recorded | Yes |

**Find supported peering locations:**

```bash
az network express-route list-service-providers \
  --query "[?name=='Megaport'].peeringLocations[]" \
  --output table
```

---

## Environment Setup

Export the following variables in your shell before running Terraform. Never commit actual values.

```bash
# Azure
export ARM_SUBSCRIPTION_ID="<your-subscription-id>"
export ARM_TENANT_ID="<your-tenant-id>"
export ARM_CLIENT_ID="<your-sp-client-id>"
export ARM_CLIENT_SECRET="<your-sp-client-secret>"

# Megaport
export MEGAPORT_ACCESS_KEY="<megaport-access-key>"
export MEGAPORT_SECRET_KEY="<megaport-secret-key>"

# Shared
export TF_VAR_bgp_auth_key="<strong-md5-auth-key>"
export TF_VAR_azure_er_service_key=""   # populated in Phase 4
```

---

## Phase 1 — Order Megaport Ports

**Lead time: 5–15 business days.** Start this phase first — physical cross-connect provisioning drives the overall schedule.

```bash
cd terraform/megaport/

# Copy and edit the example tfvars
cp prod.tfvars.example prod.tfvars
# Edit prod.tfvars — set megaport_pop_name, prefix, port_speed_mbps

terraform init
terraform plan -var-file="prod.tfvars"
terraform apply -target=megaport_port.primary -target=megaport_port.secondary
```

After apply completes:

1. Log in to the [Megaport Portal](https://portal.megaport.com)
2. Navigate to your new ports and download the **Letter of Authorization (LOA)**
3. Submit the LOA to your colocation DC to provision physical cross-connect fiber

**Verify port status (poll until LIVE):**

```bash
curl -s -H "Authorization: Bearer $MEGAPORT_TOKEN" \
  "https://api.megaport.com/v2/product/$(terraform output -raw port_a_uid)" \
  | jq '.data.provisioningStatus'
# Expected: "LIVE"
```

---

## Phase 2 — Create the MCR

The MCR is the virtual Layer 3 routing hub. It terminates BGP from CE routers (AS 65001) and Azure MSEEs (AS 12076).

```bash
terraform apply -target=megaport_mcr.hub
```

Note the MCR product UID for future steps:

```bash
terraform output mcr_product_uid
```

**MCR BGP IP plan:**

| Connection | MCR IP | CE/MSEE IP | VLAN | BGP ASN |
|-----------|--------|-----------|------|---------|
| CE Router A | 169.254.0.2/30 | 169.254.0.1/30 | 100 | 65001 |
| CE Router B | 169.254.0.6/30 | 169.254.0.5/30 | 200 | 65001 |
| Azure MSEE-1 | 169.254.20.0/30 | Azure-managed | 300 | 12076 |
| Azure MSEE-2 | 169.254.20.4/30 | Azure-managed | 400 | 12076 |

---

## Phase 3 — VXCs to CE Routers

Creates two virtual cross-connects from the MCR to each on-premises CE router.

```bash
terraform apply -target=megaport_vxc.mcr_to_ce_a \
                -target=megaport_vxc.mcr_to_ce_b
```

Verify VXC state in the Megaport portal — both should show **Deployed** within a few minutes.

---

## Phase 4 — Create Azure ExpressRoute Circuit

```bash
cd ../azure/

# Copy and edit the example tfvars
cp prod.tfvars.example prod.tfvars
# Edit prod.tfvars — set subscription_id, er_peering_location, bgp_auth_key

terraform init
terraform apply -target=azurerm_express_route_circuit.main
```

Extract the service key — you need it in Phase 5:

```bash
terraform output -raw express_route_service_key
```

> The service key authorizes Megaport to connect to your circuit. Treat it as a secret.

Update your Megaport tfvars with the service key:

```bash
export TF_VAR_azure_er_service_key="$(cd ../azure && terraform output -raw express_route_service_key)"
```

---

## Phase 5 — VXCs to Azure (Dual MSEE)

Two VXCs are required — one to each MSEE — for full redundancy. Using the same service key, Azure automatically routes the second VXC to MSEE-2.

```bash
cd ../megaport/

terraform apply -target=megaport_vxc.mcr_to_azure_primary \
                -target=megaport_vxc.mcr_to_azure_secondary
```

After apply, the circuit's **Provider Provisioning State** will change to `Provisioned` within ~5 minutes. Verify:

```bash
az network express-route show \
  --name erc-corp-to-azure \
  --resource-group rg-hub-network \
  --query "serviceProviderProvisioningState" -o tsv
# Expected: Provisioned
```

---

## Phase 6 — Azure Private Peering + ER Gateway

Configure BGP peering, provision the zone-redundant gateway, and connect it to the circuit. Gateway provisioning takes **30–45 minutes**.

```bash
cd ../azure/

# BGP private peering (MCR ASN 133937 ↔ Azure AS 12076)
terraform apply -target=azurerm_express_route_circuit_peering.private

# ER Gateway — zone-redundant ErGw2AZ
terraform apply -target=azurerm_virtual_network_gateway.er_gw

# Connect gateway to circuit
terraform apply -target=azurerm_virtual_network_gateway_connection.er_conn

# Azure Firewall Premium (hub inspection)
terraform apply -target=azurerm_firewall.hub
```

Verify gateway state:

```bash
az network vnet-gateway show \
  --name ergw-hub \
  --resource-group rg-hub-network \
  --query "provisioningState" -o tsv
# Expected: Succeeded
```

---

## Phase 7 — Configure CE Routers

Apply Cisco IOS-XE configurations from `configs/cisco/`. Review and substitute your actual interface names and auth key before applying.

```bash
# CE Router A — PRIMARY path (LOCAL_PREF 200)
ssh admin@10.10.1.1 < configs/cisco/ce-router-a.conf

# CE Router B — SECONDARY path (LOCAL_PREF 100)
ssh admin@10.10.1.2 < configs/cisco/ce-router-b.conf
```

Allow 30–90 seconds for BGP to establish, then verify:

```bash
# On CE Router A
show bgp summary
show bgp ipv4 unicast neighbors 169.254.0.2 received-routes
show bfd neighbors detail
# Expected: BGP state = Established, BFD state = Up
```

---

## Validation

Run the automated validation script after all 7 phases complete:

```bash
chmod +x scripts/validate_bgp.sh

# Optional: enable Megaport API checks
export MEGAPORT_TOKEN="<token-from-megaport-portal>"
export MEGAPORT_MCR_UID="$(cd terraform/megaport && terraform output -raw mcr_product_uid)"

./scripts/validate_bgp.sh
```

All checks should show `[PASS]`. The script validates:

- ER circuit provisioning state (`Enabled`)
- Provider provisioning state (`Provisioned`)  
- On-prem prefix visible via primary MSEE path
- On-prem prefix visible via secondary MSEE path
- ER Gateway has learned the on-prem route
- MCR status `LIVE` (if `MEGAPORT_TOKEN` set)

### Manual spot-checks

**Azure route table — on-prem prefix must appear:**

```bash
az network express-route list-route-tables \
  --name erc-corp-to-azure \
  --resource-group rg-hub-network \
  --peering-name AzurePrivatePeering \
  --path primary \
  --query "value[*].{Prefix:network,NextHop:nextHop,AS_Path:asPath}" \
  --output table
```

**Azure hub VNet must see the route:**

```bash
az network vnet-gateway list-learned-routes \
  --name ergw-hub \
  --resource-group rg-hub-network \
  --query "value[?prefix=='10.10.0.0/16'].{Prefix:prefix,NextHop:nextHop,Source:sourcePeer}" \
  --output table
```

**Cisco CE Router A — confirm primary path is best:**

```bash
show bgp ipv4 unicast 10.2.0.0/16
# Best path: 169.254.0.2 (MCR), LOCAL_PREF 200
```

---

## Failover Testing

### Test 1: CE Router A failure simulation

Shut down the BGP session on CE Router A:

```bash
# On CE Router A
router bgp 65001
 neighbor 169.254.0.2 shutdown
```

Expected behavior:
- BFD detects loss within ~900ms (300ms × 3 multiplier)
- MCR withdraws CE-A routes, shifts to CE Router B
- Traffic switches to CE-B path (LOCAL_PREF 100)
- **RTO < 1 second**

Restore:
```bash
no neighbor 169.254.0.2 shutdown
```

### Test 2: Primary VXC failure simulation

In the Megaport portal, suspend the primary VXC (MCR → MSEE-1). Azure automatically shifts traffic to MSEE-2. BGP reconvergence takes ~30 seconds.

### Test 3: Azure zone failure (observation only)

ErGw2AZ spans 3 availability zones — a single zone failure is transparent. No action needed; Azure handles it automatically.

---

## Ongoing Operations

### Start the health monitor

```bash
export AZURE_SUBSCRIPTION_ID="$ARM_SUBSCRIPTION_ID"
export AZURE_RG="rg-hub-network"
export ER_CIRCUIT_NAME="erc-corp-to-azure"
export ER_BANDWIDTH_MBPS="1000"

python3 scripts/monitor_er.py
```

Schedule with cron for automated monitoring:

```cron
*/5 * * * * cd /opt/expressroute && python3 scripts/monitor_er.py >> /var/log/er-monitor.log 2>&1
```

### Expanding to a second MCR (Scenario 4 resilience)

For maximum resilience against a full MCR failure, provision a second MCR in a different Megaport PoP:

1. Add a second `megaport_mcr` resource in `terraform/megaport/main.tf`
2. Connect both CE routers to both MCRs via additional VXCs
3. Set a higher `LOCAL_PREF` on the primary MCR path (e.g. 200) and lower on the backup MCR (e.g. 150)
4. Azure sees two paths and uses ECMP or BGP best-path selection

---

## Teardown

Destroy in reverse order to avoid dependency errors:

```bash
# 1. Disconnect ER Gateway from circuit
cd terraform/azure
terraform destroy -target=azurerm_virtual_network_gateway_connection.er_conn

# 2. Destroy Azure VXCs (Megaport side)
cd ../megaport
terraform destroy -target=megaport_vxc.mcr_to_azure_primary \
                  -target=megaport_vxc.mcr_to_azure_secondary

# 3. Destroy CE VXCs
terraform destroy -target=megaport_vxc.mcr_to_ce_a \
                  -target=megaport_vxc.mcr_to_ce_b

# 4. Destroy MCR and ports
terraform destroy -target=megaport_mcr.hub \
                  -target=megaport_port.primary \
                  -target=megaport_port.secondary

# 5. Destroy Azure resources
cd ../azure
terraform destroy
```

> Megaport port cancellations may incur early-termination fees if within the contract term. Verify in the Megaport portal before destroying.
