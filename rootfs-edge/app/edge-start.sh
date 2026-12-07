#!/bin/bash
# Landscape flow edge: proxy the traffic landscape redirects into this netns.
# The mounted profile is a stock sing-box config; its inbounds are replaced with
# a tproxy one (for landscape) and a SOCKS one (for the host).
#
# LAND_PROXY_SERVER_PORT  transparent port landscape steers to (default 12345)
set -euo pipefail

port="${LAND_PROXY_SERVER_PORT:-12345}"
source_config=/etc/sing-box/config.json
runtime_config=/run/sing-box/config.json

if [ ! -s "$source_config" ]; then
    echo "missing $source_config" >&2
    exit 1
fi

# Local table for the marked packets, as in upstream's start.sh.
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
    # Listen on eth0 so the quadlet can publish the dashboard.
    | .experimental = (.experimental // {})
    | .experimental.clash_api = ((.experimental.clash_api // {})
        + {external_controller: "0.0.0.0:9090"})
' "$source_config" > "$runtime_config"

sing-box check -c "$runtime_config"

# Registers this netns with landscape; must keep running.
/app/redirect_pkg_handler &

exec sing-box run -c "$runtime_config"
