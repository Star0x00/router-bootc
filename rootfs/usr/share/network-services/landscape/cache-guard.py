#!/usr/bin/env python3
"""Drop stale entries from landscape's LAN route cache.

The cache key is only (source address, destination address) and it is consulted
before the flow verdict, so one entry pins a destination to a target until it is
evicted. Entries whose target interface no longer exists (a container was
recreated, or the flow briefly had no target at all) are kept forever and every
packet to that destination keeps getting dropped, which looks like a random
outage from the client side.

Run from a timer; deleting a cache entry only costs one re-lookup.
"""

import os
import re
import subprocess
import sys

PIN_DIR = "/sys/fs/bpf/landscape/default"
CACHE_MAP = os.path.join(PIN_DIR, "rt4_cache_map")
LAN_CACHE_KEY = "01 00 00 00"
# Layout of the value: mark, family, ifindex, then the MAC.
IFINDEX_WORD = 2


def run(command):
    return subprocess.run(command, shell=True, capture_output=True, text=True).stdout


def lan_cache_map_id():
    dump = run(f"bpftool map dump pinned {CACHE_MAP} 2>/dev/null")
    match = re.search(rf"key: {LAN_CACHE_KEY}\s+inner_map_id: (\d+)", dump)
    return match.group(1) if match else None


def parse_entries(dump):
    lines = dump.splitlines()
    entries = []
    index = 0
    while index < len(lines):
        if lines[index].strip() != "key:":
            index += 1
            continue
        key = lines[index + 1].strip()
        # value: "value:" then two lines of hex
        value = " ".join(lines[index + 3:index + 5]).split()
        entries.append((key, value))
        index += 5
    return entries


def main():
    if not os.path.exists(CACHE_MAP):
        return 0

    inner = lan_cache_map_id()
    if not inner:
        return 0

    live = set()
    for name in os.listdir("/sys/class/net"):
        try:
            live.add(int(open(f"/sys/class/net/{name}/ifindex").read().strip()))
        except (OSError, ValueError):
            continue

    stale = []
    for key, value in parse_entries(run(f"bpftool map dump id {inner} 2>/dev/null")):
        if len(value) <= IFINDEX_WORD:
            continue
        ifindex = int(value[IFINDEX_WORD], 16)
        if ifindex not in live:
            stale.append((key, ifindex))

    for key, ifindex in stale:
        run(f"bpftool map delete id {inner} key hex {key}")
        print(f"dropped stale LAN cache entry for ifindex {ifindex}: {key}")

    if stale:
        print(f"dropped {len(stale)} stale entries", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
