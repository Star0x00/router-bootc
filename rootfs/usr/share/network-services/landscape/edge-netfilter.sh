#!/usr/bin/env bash
# netavark drops `ct state invalid` in its FORWARD chain, which is exactly how
# landscape hands a flow packet to the edge container's netns. Accept the LAN
# interface ahead of those rules, both directions. Idempotent.
set -euo pipefail

lan_interface=${1:-enp0s20f0u1}
# Podman may still be finishing the container network setup.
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
