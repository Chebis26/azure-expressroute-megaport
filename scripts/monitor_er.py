"""
monitor_er.py — ExpressRoute circuit health monitor
Checks BGP state, bits-per-second utilization, and alerts on anomalies.
"""
import boto3
import json
import os
import subprocess
from datetime import datetime, timedelta, timezone

RESOURCE_GROUP = os.environ.get("AZURE_RG", "rg-hub-network")
ER_CIRCUIT = os.environ.get("ER_CIRCUIT_NAME", "erc-corp-to-azure")
ALERT_THRESHOLD_PERCENT = 80   # Alert if utilization exceeds 80% of circuit capacity
CIRCUIT_BANDWIDTH_MBPS = int(os.environ.get("ER_BANDWIDTH_MBPS", "1000"))


def run_az(cmd: list[str]) -> dict:
    result = subprocess.run(
        ["az"] + cmd + ["--output", "json"],
        capture_output=True, text=True
    )
    if result.returncode != 0:
        raise RuntimeError(f"az command failed: {result.stderr}")
    return json.loads(result.stdout)


def check_circuit_state() -> dict:
    data = run_az([
        "network", "express-route", "show",
        "--name", ER_CIRCUIT,
        "--resource-group", RESOURCE_GROUP,
        "--query", "{circuit:circuitProvisioningState,provider:serviceProviderProvisioningState,bandwidth:serviceProviderProperties.bandwidthInMbps}"
    ])
    return data


def check_bgp_routes(path: str = "primary") -> list[dict]:
    data = run_az([
        "network", "express-route", "list-route-tables",
        "--name", ER_CIRCUIT,
        "--resource-group", RESOURCE_GROUP,
        "--peering-name", "AzurePrivatePeering",
        "--path", path,
        "--query", "value[*].{network:network,nextHop:nextHop,asPath:asPath}"
    ])
    return data


def check_utilization() -> dict:
    """Check bits-per-second on ER circuit via Azure Monitor."""
    end_time = datetime.now(timezone.utc)
    start_time = end_time - timedelta(minutes=5)

    try:
        data = run_az([
            "monitor", "metrics", "list",
            "--resource", f"/subscriptions/{os.environ['AZURE_SUBSCRIPTION_ID']}/resourceGroups/{RESOURCE_GROUP}/providers/Microsoft.Network/expressRouteCircuits/{ER_CIRCUIT}",
            "--metric", "BitsInPerSecond", "BitsOutPerSecond",
            "--interval", "PT1M",
            "--start-time", start_time.isoformat(),
            "--end-time", end_time.isoformat(),
            "--query", "value[*].{name:name.value,avg:timeseries[0].data[-1].average}"
        ])
        return {item["name"]: item.get("avg", 0) for item in data}
    except Exception as e:
        return {"error": str(e)}


def format_mbps(bits_per_sec: float) -> str:
    mbps = bits_per_sec / 1_000_000
    return f"{mbps:.1f} Mbps ({mbps / CIRCUIT_BANDWIDTH_MBPS * 100:.1f}% of {CIRCUIT_BANDWIDTH_MBPS}M)"


def main():
    print(f"\n{'='*60}")
    print(f"  ExpressRoute Monitor — {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
    print(f"  Circuit: {ER_CIRCUIT}")
    print(f"{'='*60}\n")

    # Circuit provisioning state
    print("[ Circuit State ]")
    state = check_circuit_state()
    circuit_ok = state.get("circuit") == "Enabled"
    provider_ok = state.get("provider") == "Provisioned"
    print(f"  Circuit:  {'✓ Enabled' if circuit_ok else '✗ ' + state.get('circuit', 'Unknown')}")
    print(f"  Provider: {'✓ Provisioned' if provider_ok else '✗ ' + state.get('provider', 'Unknown')}")
    print(f"  Bandwidth: {state.get('bandwidth', 'N/A')} Mbps\n")

    # BGP route table — primary
    print("[ BGP Routes — Primary Path ]")
    primary_routes = check_bgp_routes("primary")
    if primary_routes:
        for route in primary_routes[:10]:
            print(f"  {route.get('network', 'N/A'):<20} via {route.get('nextHop', 'N/A'):<18} AS_PATH: {route.get('asPath', 'N/A')}")
    else:
        print("  ✗ NO ROUTES — BGP session may be down on primary path")
    print()

    # BGP route table — secondary
    print("[ BGP Routes — Secondary Path ]")
    secondary_routes = check_bgp_routes("secondary")
    if secondary_routes:
        for route in secondary_routes[:5]:
            print(f"  {route.get('network', 'N/A'):<20} via {route.get('nextHop', 'N/A')}")
    else:
        print("  ✗ NO ROUTES — BGP session may be down on secondary path")
    print()

    # Utilization
    print("[ Utilization (last 5 minutes) ]")
    util = check_utilization()
    if "error" in util:
        print(f"  Could not retrieve metrics: {util['error']}")
    else:
        for metric, value in util.items():
            if value:
                formatted = format_mbps(float(value))
                mbps = float(value) / 1_000_000
                warn = " ⚠ HIGH" if mbps / CIRCUIT_BANDWIDTH_MBPS > ALERT_THRESHOLD_PERCENT / 100 else ""
                print(f"  {metric}: {formatted}{warn}")
    print()

    # Summary
    healthy = circuit_ok and provider_ok and len(primary_routes) > 0
    status = "HEALTHY ✓" if healthy else "DEGRADED ✗"
    print(f"[ Overall Status: {status} ]")
    if not healthy:
        print("  Action required — check Megaport portal and CE router BGP sessions")


if __name__ == "__main__":
    main()
