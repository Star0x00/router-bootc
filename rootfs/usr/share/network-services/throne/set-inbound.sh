#!/usr/bin/bash
# Throne keeps the mixed inbound address/port in throne.db, not in a config
# file; its default is 127.0.0.1:2080, which sing-box uses. Pin it to
# 127.0.0.1:2081, the port dae's proxy_small group dials. Idempotent; takes
# effect the next time a profile connects.
set -u
key=/var/lib/throne/config/api.key
thronectl=/usr/bin/thronectl

for _ in $(seq 1 20); do
    if [ -r "$key" ] && "$thronectl" --key-file "$key" status >/dev/null 2>&1; then
        exec "$thronectl" --key-file "$key" settings set \
            inbound_address=127.0.0.1 inbound_port=2081
    fi
    sleep 1
done

echo "throne: API not ready, mixed inbound not pinned" >&2
exit 0
