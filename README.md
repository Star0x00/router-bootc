# Router-bootc

This repository has a container that can become my homelab server in charge of network router and some service. It uses `bootc` and bases on `fedora-bootc`.

## Main Information

| Key        | Value                                                        |
| ---------- | ------------------------------------------------------------ |
| Hostname   | router                                                       |
| WAN        | `eno1`,DHCP                                                  |
| LAN        | `enp0s20f0u1` (USB RTL8153), `10.10.10.1/24`                 |
| Root SSH   | see rootfs/etc/ssh/authorized_keys/root(./rootfs/etc/ssh/authorized_keys/root) |
| Base image | `quay.io/fedora/fedora-bootc:44`                             |
| Service    | `sub-store` `mihomo` `dae` `caddy` `dsh` `traffic-monitor`      |
| LAN names  | `*.router.lan` → `10.10.10.1` (dnsmasq)                    |

## Layout

```text
├── Containerfile.dsh                                        # standalone image for the dsh quadlet
├── .github
│   └── workflows
│       └── build.yml                                       # CI: build + lint + push to GHCR
├── rootfs                                                  # copied verbatim onto /
│   ├── etc
│   │   ├── containers
│   │   │   └── registries.conf.d                           # container registries
│   │   │       └── 10-forgejo-insecure-registry.conf       # allow the LAN Forgejo registry over HTTP
│   │   ├── caddy                                           # LAN reverse proxy
│   │   │   └── Caddyfile                                   # serve *.router.lan over HTTPS (internal CA)
│   │   ├── dae                                             # dae config
│   │   │   ├── config.d
│   │   │   │   ├── 10-global.dae
│   │   │   │   ├── 20-node.dae
│   │   │   │   ├── 30-dns.dae
│   │   │   │   ├── 40-group.dae
│   │   │   │   └── 50-routing.dae
│   │   │   └── config.dae
│   │   └── ssh
│   │       ├── authorized_keys                             # ssh key
│   │       │   └── root
│   │       └── sshd_config.d                               # ssh config
│   │           └── 10-lan-only-key-auth.conf               # listen on LAN, root key-only
│   └── usr
│       ├── lib
│       │   ├── bootc
│       │   │   └── kargs.d                                 # kernel args
│       │   │       └── 50-selinux.toml                     # disable SELinux
│       │   ├── dracut
│       │   │   └── dracut.conf.d
│       │   │       └── 50-r8152-usb-nic.conf               # load r8152 in the initrd
│       │   ├── modprobe.d
│       │   │   └── 99-blacklist-r8153-ecm.conf             # disable conflicting r8153_ecm
│       │   ├── sysctl.d
│       │   │   └── 90-ip-forwarding.conf                   # enable IPv4 forwarding
│       │   ├── systemd
│       │   │   ├── network                                 # systemd-networkd
│       │   │   │   ├── 10-lan.network                      # LAN address + DHCP server
│       │   │   │   └── 10-wan.network                      # WAN DHCP client
│       │   │   └── system                                  # systemd service units
│       │   │       ├── dae.service.d
│       │   │       │   └── 10-mihomo-and-assets.conf       # start after mihomo, seed assets
│       │   │       ├── nftables.service.d
│       │   │       │   └── 10-use-local-rules.conf         # load the rules shipped in the image
│       │   │       ├── sshd.service.d
│       │   │       │   └── 10-wait-lan-device.conf         # wait for the LAN NIC before binding
│       │   │       ├── llama-model-fetch.service           # pull Hy-MT2 GGUF
│       │   │       ├── local-dns.service                   # LAN DNS: 10.10.10.1:53 + router.lan
│       │   │       └── mihomo.service.d
│       │   │           └── 10-router.conf                  # unprivileged user, state in /var, config from /usr
│       │   ├── sysusers.d                                  # create user
│       │   │   └── mihomo.conf                             # mihomo user and group
│       │   ├── tmpfiles.d                                  # systemd-tmpfiles
│       │   │   └── 10-persistent-state-dirs.conf           # create /var state dirs
│       │   └── udev                                        # device
│       │       └── rules.d                                 # rules
│       │           └── 90-usb-nic-power.rules              # keep USB NICs from autosuspending
│       └── share
│           ├── containers                                  # containers
│           │   └── systemd                                 # podman quadlets
│           │       ├── caddy.container                     # reverse proxy
│           │       ├── dsh-web.container                   # DeepSeek Harness web UI
│           │       ├── forgejo.container                   # self-hosted git + push mirrors
│           │       ├── llama-server.container              # llama translate service
│           │       ├── sub-store.container                 # sub-store
│           │       └── traffic-monitor.container           # per-domain traffic stats from mihomo
│           └── network-services                            # static assets/scripts used by the network services
│               ├── dae
│               │   └── seed-assets.sh                      # cp dae geoip/geosite to /var
│               ├── dnsmasq
│               │   └── router-lan.conf                     # LAN DNS on 10.10.10.1:53, router.lan zone
│               ├── llama
│               │   └── fetch-model.sh                      # download models
│               ├── mihomo
│               │   └── config.yaml                         # two providers, two SOCKS5 listeners
│               ├── nftables
│               │   └── nftables.conf                       # nftables rules
```

## Service

| Service      | Informations                                |
| ------------ | ------------------------------------------- |
| caddy        | `https://*.router.lan` (80/443)             |
| sub-store    | `https://sub.router.lan/`                   |
| mihomo       | `https://mihomo.router.lan/` (Yacd panel)   |
| llama-server | `https://llm.router.lan`                    |
| dsh          | `https://dsh.router.lan`                    |
| forgejo      | `https://git.router.lan` (web UI, git, OCI registry) |
| traffic-monitor | `https://traffic.router.lan` (per-domain traffic)  |

`dae` and `mihomo` are installed but **not** enabled: start them together with
`systemctl start dae` (dae pulls mihomo in). LAN devices stay on the fast path
for Chinese traffic and take the proxy for everything else, using the router as
gateway and DNS server.

dae has two exits. `proxy_big` is mihomo's `:2080` listener for bulk downloads
and streaming; `proxy_small` is its `:2081` listener for everything else that
needs a proxy. The split is by download/CDN host, not by site: web frontends
(`github.com`, `hub.docker.com`, `pypi.org`, `quay.io`, `huggingface.co`, ...)
stay on the small pipe. The host list lives in `config.d/50-routing.dae`; dae
only decides which of the two ports to dial.

`mihomo` (Clash.Meta) comes from the upstream RPM release asset (the package has
no repository, so the version is pinned in the Containerfile). That RPM ships its
own unit that runs it as root out of `/etc/mihomo`, with the capabilities a TUN
setup wants; `mihomo.service.d/10-router.conf` overrides that to an unprivileged
user, state in `/var/lib/mihomo`, config from `/usr/share/network-services/mihomo/`,
and no ambient capabilities.

It owns both node pools in one process. Its config
declares a proxy provider per pipe — the Sub-Store collections `singbox_big`
and `singbox_small`, fetched as `?target=mihomo` — and one SOCKS5 listener per
pipe with `proxy:` pinned to that pipe's group, so no rule matching happens in
mihomo at all. Providers refresh in place every hour: nodes are added or removed
without restarting the process, so open connections survive a subscription
change. Each listener is loopback-only (`127.0.0.1:2080`, `127.0.0.1:2081`),
which is also why the ports must be changed in two places at once
(`20-node.dae` and `mihomo/config.yaml`).

Mihomo's own outbound connections must never be captured by dae again; that is
what `pname(mihomo) -> must_direct` in `50-routing.dae` is for. Drop it and the
router loops until mihomo times out. The same applies one layer up, inside
mihomo: provider pulls go through its rule table, so `rules:` starts with
`IP-CIDR,127.0.0.0/8,DIRECT` — Sub-Store is on the loopback, and without that
line the node list freezes on the first boot's fetch and never refreshes again.

The dashboard is Yacd-meta, baked into the image from a pinned gh-pages commit
and served by mihomo at `/ui/`; the vhost redirects `/` there, so the panel is
`https://mihomo.router.lan/`. It shows per-node latency and is where a node is
picked (the choice survives restarts and provider refreshes through
`profile.store-selected`). mihomo only serves a UI from outside its work
directory when the path is in `SAFE_PATHS`, which the unit drop-in sets — drop
that line and mihomo exits at startup. The API has no authentication of its own,
so the Caddy vhost is the only way in; never expose 9090 on the LAN side.

traffic-monitor samples that API every 2s and keeps what mihomo throws away: it
turns the byte deltas into per-minute buckets in SQLite and serves
`https://traffic.router.lan/`, where the totals for a day can be read by domain,
outbound node or rule. Without it a burst that has already finished cannot be
attributed — mihomo's `/connections` only ever shows live connections, so a
70 MB download is invisible the moment it closes. Two consequences worth
knowing: flows shorter than one poll (a few MB on a fast node) are missed, and
the device dimension is useless here, because dae's TPROXY dials the SOCKS
listener from loopback and every connection arrives as `127.0.0.1`. The volume
mounts `/root/data`, not `/data`: this build hardcodes `./data/traffic_monitor.db`
and ignores `TRAFFIC_MONITOR_DB`.

TLS uses Caddy's internal CA (`local_certs`): `.lan` is not a public suffix, so
no public CA can issue for it. Clients must trust the root certificate once:

```sh
find /var/lib/caddy -name root.crt   # .../caddy/pki/authorities/local/root.crt
```

dsh mints a new launch token per process and refuses `--host 0.0.0.0`, so it
shares the host network and listens on loopback. The first visit needs that
token; afterwards a 30-day cookie (secret kept in `/var/lib/dsh`) keeps you in:

```sh
TOKEN=$(journalctl -u dsh-web | grep -o 'token=[A-Za-z0-9_-]*' | tail -1 | cut -d= -f2)
echo "https://dsh.router.lan/?token=$TOKEN"
```

Forgejo is not locked: on the first visit the installer at
`https://git.router.lan/install` asks for the database (sqlite3), the app URL
and the admin account, then writes `INSTALL_LOCK = true` into
`/var/lib/forgejo/gitea/conf/app.ini`, so the page closes itself afterwards and
won't come back across upgrades. The `FORGEJO__*` variables in the quadlet keep
overriding that file on every start.

Git over SSH runs on the built-in server, port 2222 (`START_SSH_SERVER`,
`SSH_LISTEN_PORT`), independently of the host sshd on 22. Add the public key in
the web UI under *Settings > SSH / GPG Keys* and clone with the URL the UI
prints:

```sh
ssh://git@git.router.lan:2222/<you>/<repo>.git
```

With `Port 2222` under a `Host git.router.lan` entry in `~/.ssh/config` the
scp-style `git@git.router.lan:<you>/<repo>.git` works too.

Push mirrors are configured in the web UI (`Settings > Repository > Mirror
Settings`), one entry per target — GitHub and Codeberg both get their own token
(GitHub fine-grained PAT with Contents read/write, plus Workflows if the repo
carries `.github/workflows`; Codeberg token as the password). Check *Sync when
new commits are pushed* so a single `git push` to the router fans out. Push
mirrors force-push: the remote repos must already exist and share history, and
anything committed only there is overwritten. All state is in `/var/lib/forgejo`.
