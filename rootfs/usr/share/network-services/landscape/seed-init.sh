#!/bin/bash
# First boot only: Landscape imports landscape_init.toml while no lock file
# exists, so hand it a copy and leave an existing one alone.
set -euo pipefail

dir=/var/lib/landscape-router

if [ -e "$dir/landscape_init.lock" ] || [ -e "$dir/landscape_init.toml" ]; then
    exit 0
fi

install -d -m 0700 "$dir"
install -m 0640 /usr/share/network-services/landscape/landscape_init.toml \
    "$dir/landscape_init.toml"
