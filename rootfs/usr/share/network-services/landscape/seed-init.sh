#!/bin/bash
# Drop the shipped first-boot config into Landscape's state directory so a fresh
# box comes up with a LAN address and DHCP instead of no network at all.
#
# Runs as ExecStartPre of landscape-webserver. Landscape imports
# landscape_init.toml only while landscape_init.lock does not exist, so both
# files are left alone once the box has been set up (or someone dropped their
# own config here).
set -euo pipefail

dir=/var/lib/landscape-router

if [ -e "$dir/landscape_init.lock" ] || [ -e "$dir/landscape_init.toml" ]; then
    exit 0
fi

install -d -m 0700 "$dir"
install -m 0640 /usr/share/network-services/landscape/landscape_init.toml \
    "$dir/landscape_init.toml"
