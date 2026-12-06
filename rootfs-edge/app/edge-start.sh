#!/bin/bash
# Landscape flow edge: takes the traffic landscape redirects into this netns and
# proxies it with the sing-box profile mounted at /etc/sing-box/config.json
# (rendered by singbox-fetch@<profile>.service from a Sub-Store collection).
#
# The mounted config is a stock host config with SOCKS inbounds; the inbounds are
# replaced here because a flow edge needs to accept transparent connections, and
# a published SOCKS port so the host can reuse the same node pool.
#
# Env:
#   LAND_PROXY_SERVER_PORT  transparent port landscape steers to (default 12345)
set -euo pipefail

port="${LAND_PROXY_SERVER_PORT:-12345}"
source_config=/etc/sing-box/config.json
runtime_config=/run/sing-box/config.json

if [ ! -s "$source_config" ]; then
    echo "missing $source_config" >&2
    exit 1
fi

# Same local-table setup as upstream's start.sh: the handler marks redirected
# packets, the rule sends them to lo, and the transparent socket accepts them.
ip rule add fwmark 0x1/0x1 lookup 100 2>/dev/null || true
ip route add local default dev lo table 100 2>/dev/null || true
ip -6 rule add fwmark 0x1 lookup 106 2>/dev/null || true
ip -6 route add local ::/0 dev lo table 106 2>/dev/null || true

mkdir -p /run/sing-box
jq --argjson port "$port" '
    .inbounds = [
        {type: "tproxy", tag: "landscape-flow", listen: "::", listen_port: $port},
        {type: "socks", tag: "socks-host", listen: "0.0.0.0", listen_port: 2080}
    ]
    | if .experimental.cache_file then
        .experimental.cache_file.path = "/run/sing-box/cache.db"
      else . end
    # The Clash API is also where the dashboard is served. The profile already
    # has sing-box download it, so the only change is the listen address: eth0
    # instead of loopback, so the quadlet can publish it.
    | .experimental = (.experimental // {})
    | .experimental.clash_api = ((.experimental.clash_api // {})
        + {external_controller: "0.0.0.0:9090"})
' "$source_config" > "$runtime_config"

sing-box check -c "$runtime_config"

# Registers this netns with landscape over /ld_unix_link (/var/lib/landscape-router
# /unix_link mounted by the quadlet). Must keep running.
/app/redirect_pkg_handler &

exec sing-box run -c "$runtime_config"
