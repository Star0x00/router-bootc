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
| Service    | `sub-store` `singbox-big` `singbox-small` `landscape` `dae` `throne` `caddy` `dsh` |
| LAN names  | `*.router.lan` → `10.10.10.1` (Landscape DNS)               |

## Layout

```text
├── Containerfile.dsh                                        # standalone image for the dsh quadlet
├── Containerfile.edge                                       # Landscape flow-edge proxy image
│                                                             # (CI pushes it to ghcr.io)
├── archive                                                 # configs taken out of the image
│   ├── dnsmasq                                             # old LAN resolver + its unit
│   └── networkd                                            # old LAN/WAN profiles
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
│   │   ├── iwd                                             # wifi station (association + DHCP)
│   │   │   └── main.conf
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
│       │   │   └── system                                  # systemd service units
│       │   │       ├── dae.service.d
│       │   │       │   └── 10-sing-box-and-assets.conf     # start after sing-box, seed assets
│       │   │       ├── nftables.service.d
│       │   │       │   └── 10-use-local-rules.conf         # load the rules shipped in the image
│       │   │       ├── sshd.service.d
│       │   │       │   └── 10-wait-lan-device.conf         # wait for the LAN NIC before binding
│       │   │       ├── landscape-edge-pull.service         # the only podman pull, manual
│       │   │       ├── landscape-webserver.service         # eBPF router, owns the network
│       │   │       │   └── 10-seed-init.conf               # first-boot landscape_init.toml
│       │   │       ├── llama-model-fetch.service           # pull Hy-MT2 GGUF
│       │   │       ├── podman-network.service              # create the podman bridge up front
│       │   │       ├── sing-box.service                    # host sing-box (dae's outbound)
│       │   │       ├── singbox-fetch@.service              # profile <p> from Sub-Store
│       │   │       ├── throne.service.d
│       │   │       │   └── 10-inbound.conf                 # pin Throne inbound to :2081
│       │   │       └── throne-web.service.d
│       │   │           └── 10-router.conf                  # allow the Caddy vhost Host header
│       │   ├── sysusers.d                                  # create user
│       │   │   └── sing-box.conf                           # sing-box user and group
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
│           │       ├── singbox-big.container               # Landscape flow edge, singbox_big
│           │       ├── singbox-small.container             # Landscape flow edge, singbox_small
│           │       └── sub-store.container                 # sub-store
│           └── network-services                            # static assets/scripts used by the network services
│               ├── dae
│               │   └── seed-assets.sh                      # cp dae geoip/geosite to /var
│               ├── landscape
│               │   ├── landscape_init.toml                 # first-boot network config
│               │   └── seed-init.sh                        # copy it when /var is empty
│               ├── llama
│               │   └── fetch-model.sh                      # download models
│               ├── nftables
│               │   └── nftables.conf                       # nftables rules
│               ├── sing-box
│               │   ├── base.json                           # sing-box config template
│               │   └── update.py                           # render a Sub-Store profile
│               └── throne
│                   └── set-inbound.sh                      # pin Throne's mixed inbound
```

## Service

| Service      | Informations                                |
| ------------ | ------------------------------------------- |
| caddy        | `https://*.router.lan` (80/443)             |
| sub-store    | `https://sub.router.lan/`                   |
| throne       | `https://throne.router.lan/` (web UI)       |
| llama-server | `https://llm.router.lan`                    |
| dsh          | `https://dsh.router.lan`                    |
| forgejo      | `https://git.router.lan` (web UI, git, OCI registry) |

`dae` and its host `sing-box` are installed but **not** enabled: start them with
`systemctl start dae` (dae pulls sing-box and Throne in). Nothing proxies LAN
devices now; Landscape does that in the flow containers.

dae has two exits. `proxy_big` is sing-box (`127.0.0.1:2080`) for bulk downloads
and streaming; `proxy_small` is Throne (`127.0.0.1:2081`) for everything else
that needs a proxy. The split is by download/CDN host, not by site: web frontends
(`github.com`, `hub.docker.com`, `pypi.org`, `quay.io`, `huggingface.co`, ...)
stay on the small pipe. The host list lives in `config.d/50-routing.dae`.

`landscape` ([docs](https://landscape.whileaway.dev/)) is enabled and owns the
network: interfaces, LAN address, DHCP, DNS and NAT are configured in its UI and
live in `/var/lib/landscape-router` (SQLite + logs), **not** in this repo. The
`systemd-networkd` profiles and the `dnsmasq` zone that used to do this are in
`archive/`; `bootc rollback` brings them back, since `/usr` is what changes.

That makes the upgrade order matter: Landscape reads its config from `/var`, so
the box needs a config there before it can come up on its own. That is handled by
`usr/share/network-services/landscape/landscape_init.toml`,
which `10-seed-init.conf` copies into `/var/lib/landscape-router` when
`landscape_init.lock` is absent (Landscape only imports the file before it has
been set up once; an existing config or lock is never touched). It is the
working config exported from the router (`GET /api/v1/system/config/export`):
`eno1` as DHCP WAN, `br-lan` with `enp0s20f0u1` as its member, `10.10.10.1/24`,
DHCPv4 pool `10.10.10.2-10.10.10.100`, NAT, both route services, the DNS
upstreams, the two flows (`big` -> `singbox-big`, `small` -> `singbox-small`),
the rule set that replaces dae's `50-routing.dae`, and the redirect that answers
`*.router.lan` with `10.10.10.1`.

An import only accepts the exact version that wrote the file, so the
Containerfile asserts `version` in that toml matches the shipped binary; bump
both together. UI on `https://10.10.10.1:6443`, user/pass `root`/`root` — change
it.

Each proxy pipe is a pair of units, not something Landscape launches:

| container unit          | profile       | Sub-Store collection              | SOCKS for the host |
| ----------------------- | ------------- | --------------------------------- | ------------------ |
| `singbox-big.service`   | `singbox_big` | `.../download/collection/singbox_big`   | `10.88.0.1:2080` |
| `singbox-small.service` | `singbox_small` | `.../download/collection/singbox_small` | `10.88.0.1:2081` |

`singbox-fetch@<profile>.service` renders
`/var/lib/singbox/<profile>/config.json` with `update.py --profile`, ordered after
`sub-store.service`; Sub-Store only listens on `127.0.0.1:3001`, so the fetch
needs neither DNS nor TLS. The container mounts that file read-only and
`Containerfile.edge` supplies the rest: upstream's `landscape-edge` for the
redirect/registration half, sing-box for the proxying, and an entrypoint that
rewrites the inbounds to tproxy `:12345` plus SOCKS `:2080`.

The CI `edge` job builds that image and pushes
`ghcr.io/star0x00/landscape-edge:latest` (plus a `sha-*` tag). Only
`landscape-edge-pull.service` is the only thing that talks to the registry: it
pulls the tag once, and the two quadlets run with `Pull=never`, ordered after it.
Both flow containers have an `[Install]` section and come up at boot; the image
pull does not, so a fresh box (or one whose image was pruned) needs it once by
hand — that also brings both containers up:

```sh
systemctl start landscape-edge-pull.service      # pull, then start big + small
systemctl restart landscape-edge-pull.service    # re-pull and restart them
```

`just edge` builds the same image locally.

In Landscape, create two flows whose targets are `Netns / singbox-big` and
`Netns / singbox-small`. Containers still reach the Docker API through
`podman.socket` (`/run/docker.sock` symlink), which Landscape's own container page
uses.

WiFi is `iwd` (`systemctl status iwd`, `iwctl station wlan0 connect <ssid>`);
it does its own DHCP and leaves DNS alone.

`throne` (formerly Nekoray) is installed from the upstream signed RPM repo at
`/opt/Throne` with `thronectl` and the packaged `throne.service`, but **not**
enabled. Its data lives in `/var/lib/throne`. Throne keeps the mixed inbound
address/port in `throne.db`, not in a config file (no ExecStart flag sets it), so
`throne.service.d/10-inbound.conf` adds an `ExecStartPost=` that pins it to
`127.0.0.1:2081` once the API is READY; Throne's default 2080 is sing-box's. The
inbound only listens while a profile is connected. sing-box's `socks-lan` keeps
`10.10.10.1:2081`; a different bind address, so they coexist.

The package ships `throne.service` (headless, data in `/var/lib/throne`) and
`throne-web.service` (`thronectl web` on `127.0.0.1:9096`), both left disabled.
Start them explicitly; the profile reconnects on start:

```sh
systemctl start throne throne-web
journalctl -u throne-web | grep 'web UI password'   # printed once at first start
```

Caddy exposes the web UI at `https://throne.router.lan/`;
`throne-web.service.d/10-router.conf` allows that Host name (the gateway rejects
unknown hosts on loopback).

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
