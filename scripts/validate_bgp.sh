#!/usr/bin/env bash
# validate_bgp.sh — Full BGP and ExpressRoute validation
# Run after completing all 7 deployment phases

set -euo pipefail

RESOURCE_GROUP="rg-hub-network"
ER_CIRCUIT_NAME="erc-corp-to-azure"
ER_GW_NAME="ergw-hub"
ON_PREM_PREFIX="10.10.0.0/16"
AZURE_HUB_PREFIX="10.2.0.0/16"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

pass() { echo -e "${GREEN}[PASS]${NC} $1"; }
fail() { echo -e "${RED}[FAIL]${NC} $1"; }
info() { echo -e "${YELLOW}[INFO]${NC} $1"; }

echo "======================================================"
echo " ExpressRoute + Megaport BGP Validation"
echo "======================================================"

# ---------------------------------------------------------
# 1. ER Circuit provisioning state
# ---------------------------------------------------------
info "Checking ExpressRoute circuit state..."
CIRCUIT_STATE=$(az network express-route show \
  --name "$ER_CIRCUIT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query "circuitProvisioningState" -o tsv 2>/dev/null)

PROVIDER_STATE=$(az network express-route show \
  --name "$ER_CIRCUIT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query "serviceProviderProvisioningState" -o tsv 2>/dev/null)

if [[ "$CIRCUIT_STATE" == "Enabled" ]]; then
  pass "ER circuit is Enabled"
else
  fail "ER circuit state: $CIRCUIT_STATE (expected: Enabled)"
fi

if [[ "$PROVIDER_STATE" == "Provisioned" ]]; then
  pass "Provider (Megaport) state: Provisioned"
else
  fail "Provider state: $PROVIDER_STATE (expected: Provisioned) — check Megaport portal"
fi

# ---------------------------------------------------------
# 2. BGP peering state on both paths (primary/secondary)
# ---------------------------------------------------------
info "Checking BGP peering status on primary path..."
PRIMARY_ROUTES=$(az network express-route list-route-tables \
  --name "$ER_CIRCUIT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --peering-name AzurePrivatePeering \
  --path primary \
  --query "value[?network=='$ON_PREM_PREFIX']" 2>/dev/null)

if echo "$PRIMARY_ROUTES" | grep -q "$ON_PREM_PREFIX"; then
  pass "On-prem prefix $ON_PREM_PREFIX visible via PRIMARY MSEE"
else
  fail "On-prem prefix $ON_PREM_PREFIX NOT visible via primary path — check CE Router A BGP"
fi

info "Checking BGP peering status on secondary path..."
SECONDARY_ROUTES=$(az network express-route list-route-tables \
  --name "$ER_CIRCUIT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --peering-name AzurePrivatePeering \
  --path secondary \
  --query "value[?network=='$ON_PREM_PREFIX']" 2>/dev/null)

if echo "$SECONDARY_ROUTES" | grep -q "$ON_PREM_PREFIX"; then
  pass "On-prem prefix $ON_PREM_PREFIX visible via SECONDARY MSEE"
else
  fail "On-prem prefix $ON_PREM_PREFIX NOT visible via secondary path — check CE Router B BGP"
fi

# ---------------------------------------------------------
# 3. ER Gateway learned routes
# ---------------------------------------------------------
info "Checking routes learned by ER Gateway..."
LEARNED=$(az network vnet-gateway list-learned-routes \
  --name "$ER_GW_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --query "value[?prefix=='$ON_PREM_PREFIX']" 2>/dev/null)

if echo "$LEARNED" | grep -q "$ON_PREM_PREFIX"; then
  pass "ER Gateway has learned on-prem prefix $ON_PREM_PREFIX"
else
  fail "ER Gateway has NOT learned $ON_PREM_PREFIX — connection or peering issue"
fi

# ---------------------------------------------------------
# 4. Route table summary
# ---------------------------------------------------------
info "Full route table (primary path):"
az network express-route list-route-tables \
  --name "$ER_CIRCUIT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --peering-name AzurePrivatePeering \
  --path primary \
  --query "value[*].{Prefix:network,NextHop:nextHop,AS_Path:asPath,LocPref:localPref}" \
  --output table 2>/dev/null || info "Could not retrieve route table"

# ---------------------------------------------------------
# 5. ER Gateway advertised routes (what Azure sends to on-prem)
# ---------------------------------------------------------
info "Routes Azure advertises to on-prem via ER Gateway..."
az network vnet-gateway list-advertised-routes \
  --name "$ER_GW_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --peer "169.254.20.1" \
  --query "value[*].{Prefix:prefix,NextHop:nextHop,ASPath:asPath}" \
  --output table 2>/dev/null || info "Could not retrieve advertised routes"

echo ""
echo "======================================================"
echo " Megaport API Checks (requires MEGAPORT_TOKEN env var)"
echo "======================================================"

if [[ -n "${MEGAPORT_TOKEN:-}" ]]; then
  MCR_UID="${MEGAPORT_MCR_UID:?Set MEGAPORT_MCR_UID}"

  MCR_STATUS=$(curl -s -H "Authorization: Bearer $MEGAPORT_TOKEN" \
    "https://api.megaport.com/v2/product/$MCR_UID" | jq -r '.data.provisioningStatus')

  if [[ "$MCR_STATUS" == "LIVE" ]]; then
    pass "MCR status: LIVE"
  else
    fail "MCR status: $MCR_STATUS (expected: LIVE)"
  fi

  info "MCR BGP peers:"
  curl -s -H "Authorization: Bearer $MEGAPORT_TOKEN" \
    "https://api.megaport.com/v2/product/$MCR_UID/bgppeers" | jq '.data[] | {peer: .peerAsn, state: .bgpState}'
else
  info "Skipping Megaport API checks — set MEGAPORT_TOKEN and MEGAPORT_MCR_UID to enable"
fi

echo ""
echo "======================================================"
echo " Cisco CE Router Checks (run manually on each router)"
echo "======================================================"
cat << 'EOF'
SSH to CE Router A and run:
  show bgp summary
  show bgp ipv4 unicast neighbors 169.254.0.2 advertised-routes
  show bgp ipv4 unicast 10.2.0.0/16
  show bfd neighbors detail
  Expected: neighbor 169.254.0.2, state = Established, LOCAL_PREF 200

SSH to CE Router B and run:
  show bgp summary
  show bgp ipv4 unicast 10.2.0.0/16
  Expected: neighbor 169.254.0.6, state = Established, LOCAL_PREF 100
  (Route via CE-B should NOT be best during normal ops — CE-A wins on LOCAL_PREF)
EOF
