#!/usr/bin/env bash
# netavark (podman's network driver) drops `ct state invalid` in the FORWARD
# chain it owns. landscape moves LAN traffic into a flow's netns by forwarding
# it to the edge container's veth, and conntrack cannot classify those packets,
# so every flow packet was silently dropped before it ever reached the proxy.
#
# Accept the router's LAN interface before netavark's rules, both directions
# (requests into the container, replies back out). netavark rebuilds its table
# on every container start, so the flow-edge quadlets run this afterwards.
set -euo pipefail

lan_interface=${1:-enp0s20f0u1}
# netavark sets up the container network before the container process starts,
# but a start that races us is cheaper to handle with a short retry than with
# an ordering rule that would also pull this script into everything else.
for _ in $(seq 20); do
    if nft list chain inet netavark FORWARD >/dev/null 2>&1; then
        break
    fi
    sleep 0.5
done

if ! nft list chain inet netavark FORWARD >/dev/null 2>&1; then
    echo "netavark FORWARD chain not present; nothing to adjust" >&2
    exit 0
fi

for direction in iifname oifname; do
    if nft list chain inet netavark FORWARD | grep -qF "$direction \"$lan_interface\" accept"; then
        continue
    fi
    nft insert rule inet netavark FORWARD "$direction" "$lan_interface" accept
done
