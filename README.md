# Router-bootc

A `bootc` image (`fedora-bootc:44`) for my homelab router and a few services.

| Key        | Value                                                               |
| ---------- | ------------------------------------------------------------------- |
| Hostname   | `router`                                                            |
| WAN        | `eno1`, DHCP                                                        |
| LAN        | `enp0s20f0u1` (USB RTL8153), `10.10.10.1/24`                        |
| Root SSH   | `rootfs/etc/ssh/authorized_keys/root`                               |
| UI         | `https://10.10.10.1:6443` (Landscape), `https://*.router.lan` (Caddy) |
| Base image | `quay.io/fedora/fedora-bootc:44`                                    |

## Layout

```text
Containerfile              router image
Containerfile.edge         Landscape flow-edge proxy (CI pushes it to GHCR)
Containerfile.dsh          image for the dsh quadlet
rootfs/                    copied verbatim onto /
  etc/                     caddy, ssh, iwd, container registries
  usr/lib/systemd/system/  units and drop-ins
  usr/share/containers/    podman quadlets
  usr/share/network-services/
    landscape/             seed config, first-boot import, nft fix, cache guard
    sing-box/              config template + Sub-Store renderer
    nftables/, throne/, llama/
.github/workflows/build.yml  build, lint, push to GHCR
```

## Network

Landscape ([docs](https://landscape.whileaway.dev/)) owns the interfaces, LAN
address, DHCP, DNS and NAT. Its state is a SQLite database in
`/var/lib/landscape-router`, not in this repo; a first-boot copy of
`rootfs/usr/share/network-services/landscape/landscape_init.toml` is imported
while `landscape_init.lock` is absent.

The config defines two flows whose targets are the netns of the edge
containers, so traffic is proxied by one of them:

| flow | target         | profile       | Sub-Store collection |
| ---- | -------------- | ------------- | -------------------- |
| 1    | `singbox-big`  | `singbox_big` | `singbox_big`        |
| 2    | `singbox-small`| `singbox_small` | `singbox_small`    |

Splitting happens twice, so it survives clients that resolve on their own (DoH,
cached records):

- **DNS rules** (`landscape_init.toml`): CN direct, then download/CDN hosts to
  `big`, then Google/AI/social to `small`, then a fallback to `big`;
- **destination-IP rules**: `CN` keeps the current flow, `big-cdn` (Fastly,
  CloudFront and the provider ranges not on either) redirects to `big`,
  `github-web` and `GOOGLE` to `small`, and a `0.0.0.0/0` rule sends traffic
  without any mark to `small`.

The router's own traffic is split by the same rules: its `/etc/resolv.conf`
points at `127.0.0.1`, with a public resolver as glibc's fallback.

Two helpers exist because of Landscape behaviour:

- `landscape-edge-netfilter.service` accepts the LAN interface in netavark's
  `FORWARD` chain. Landscape hands flow traffic to the container netns by
  forwarding it there, which conntrack calls invalid, and netavark drops that.
- `landscape-cache-guard.timer` drops LAN route cache entries whose target
  interface no longer exists; those pin a destination to a dead target until
  evicted.

## Services

| Service      | URL                                     |
| ------------ | --------------------------------------- |
| caddy        | `https://*.router.lan` (80/443)         |
| sub-store    | `https://sub.router.lan/`               |
| throne       | `https://throne.router.lan/`            |
| llama-server | `https://llm.router.lan`                |
| dsh          | `https://dsh.router.lan`                |
| forgejo      | `https://git.router.lan` (web, git, OCI)|

TLS uses Caddy's internal CA; `.lan` is not a public suffix, so clients must
trust `.../caddy/pki/authorities/local/root.crt` once.

WiFi is `iwd` (`iwctl station wlan0 connect <ssid>`).

## Flow edges

`Containerfile.edge` builds `ghcr.io/star0x00/landscape-edge:latest` (upstream's
`landscape-edge` + sing-box + an entrypoint that rewrites the inbounds to tproxy
`:12345` and SOCKS `:2080`). The CI `edge` job pushes it; `just edge` builds it
locally.

`landscape-edge-pull.service` is the only unit that talks to the registry. The
quadlets run with `Pull=never`, start at boot, and do not wait for the pull:

```sh
systemctl start landscape-edge-pull.service      # pull, then restart both
systemctl restart landscape-edge-pull.service    # re-pull and restart
```

`singbox-fetch@<profile>.service` renders `/var/lib/singbox/<profile>/config.json`
from Sub-Store (`127.0.0.1:3001`) with `update.py --profile`; the container mounts
that file read-only. Each profile also publishes SOCKS on the podman gateway
(`10.88.0.1:2080` big, `10.88.0.1:2081` small) for the host, and its Clash API on
loopback (`:9091`, `:9092`, behind Caddy at `big.`/`small.router.lan`).

## Build

```sh
just build            # router image
just edge             # flow-edge image
just dsh              # dsh image
```

CI builds the same recipes, lints the image and pushes to GHCR.

## daemon

`dsh` mints a new launch token per process and refuses `--host 0.0.0.0`, so it
shares the host network and listens on loopback:

```sh
TOKEN=$(journalctl -u dsh-web | grep -o 'token=[A-Za-z0-9_-]*' | tail -1 | cut -d= -f2)
echo "https://dsh.router.lan/?token=$TOKEN"
```

## Forgejo

First visit: `https://git.router.lan/install` (sqlite3, app URL, admin account);
it writes `INSTALL_LOCK = true` into `/var/lib/forgejo/gitea/conf/app.ini`. Git
over SSH is the built-in server on port 2222, independent of the host sshd.

Push mirrors go in *Settings > Repository > Mirror Settings*; they force-push, so
the remote repos must already exist and share history.
