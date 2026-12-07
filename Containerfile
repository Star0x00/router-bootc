# fedora-bootc-router
#
# Scope so far: installable, bootable, DHCP, SSH, forwarding,
# plus dae (eBPF transparent proxy) with mihomo as its SOCKS5 outbound pool,
# Sub-Store (quadlet container) and the LAN DHCP server (systemd-networkd).
# Forgejo (quadlet container). Remaining containers come later.
#
# Rule: static config goes in /usr; only machine-local state belongs in /etc.
FROM quay.io/fedora/fedora-bootc:44

# ── base packages ──
RUN dnf -y install --setopt=install_weak_deps=False \
        systemd-networkd \
        nftables \
        openssh-server \
        jq curl wget unzip iproute iputils tcpdump bind-utils \
        tar rsync vim-enhanced less \
        podman glibc-langpack-en sudo \
        dnsmasq \
    && dnf clean all \
    && rm -rf /var/cache/dnf /var/cache/libdnf5

# ── stage 3a: dae (eBPF transparent proxy) ──
# Upstream RPM repo; the package ships /usr/bin/dae plus a stock systemd unit
# and an example /etc/dae/config.dae (overwritten by rootfs/ below).
RUN curl -fsSL -o /etc/yum.repos.d/daeuniverse.repo https://daeuniverse.pages.dev/daeuniverse.repo \
    && dnf -y install --setopt=install_weak_deps=False dae \
    && dnf clean all \
    && rm -rf /var/cache/dnf /var/cache/libdnf5

# ── mihomo: the node pools behind dae's two exits ──
# Not packaged in Fedora, but upstream builds an RPM per release and ships it as
# a release asset, so take that instead of unpacking a tarball into /usr: the
# binary, the packaged unit and the license then belong to rpm. The package has
# no repository, so the version is pinned here. amd64 uses the GOAMD64=v1 build
# (the one that also runs on older router CPUs; the release does not ship a
# separate "compatible" RPM); arm64 has no v1 variant.
# The RPM is unsigned: local package checks are off for this install only.
ARG MIHOMO_VERSION=1.19.34
RUN set -eux; \
    case "$(uname -m)" in \
        x86_64) arch=amd64; variant=-v1 ;; \
        aarch64) arch=arm64; variant= ;; \
        *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    rpm="mihomo-linux-${arch}${variant}-v${MIHOMO_VERSION}.rpm"; \
    dnf -y install --setopt=install_weak_deps=False --setopt=localpkg_gpgcheck=0 \
        "https://github.com/MetaCubeX/mihomo/releases/download/v${MIHOMO_VERSION}/${rpm}" \
    && dnf clean all \
    && rm -rf /var/cache/dnf /var/cache/libdnf5; \
    /usr/bin/mihomo -v

# ── Yacd dashboard, served by mihomo's clash API at /ui/ ──
# Pinned to a gh-pages commit, not the branch: the image must not change because
# someone pushed to the dashboard repo. mihomo refuses to serve a UI from outside
# its work directory unless the path is listed in SAFE_PATHS (fatal at startup),
# which is why the unit drop-in sets it.
ARG YACD_COMMIT=2d67ebfab3a8cd6cda6bd938366565d457f34768
RUN set -eux; \
    curl -fsSL --retry 5 --retry-all-errors --connect-timeout 20 \
        --speed-limit 10000 --speed-time 60 -o /tmp/yacd.zip \
        "https://github.com/MetaCubeX/Yacd-meta/archive/${YACD_COMMIT}.zip"; \
    mkdir -p /usr/share/mihomo/ui; \
    unzip -q /tmp/yacd.zip -d /tmp/yacd; \
    cp -a /tmp/yacd/*/. /usr/share/mihomo/ui/; \
    rm -rf /tmp/yacd.zip /tmp/yacd; \
    test -f /usr/share/mihomo/ui/index.html

# ── static config ──
COPY rootfs/ /

# dae refuses configs that are group-writable or readable by others (0640 max).
RUN chmod 0640 /etc/dae/config.dae /etc/dae/config.d/*.dae

# ── enable / mask (bootc cannot start units at build time) ──
RUN systemctl mask \
        NetworkManager.service \
        NetworkManager-wait-online.service \
        firewalld.service \
        systemd-resolved.service \
    && systemctl enable \
        systemd-networkd.service \
        systemd-networkd-wait-online.service \
        sshd.service \
        nftables.service \
        local-dns.service
# Quadlet units under /usr/share/containers/systemd are generated at boot;
# their [Install] section makes them start without an explicit enable.

# ── machine identity ──
# systemd-resolved is masked, so /etc/resolv.conf must be a real file: the base
# image ships it as a symlink to /run/systemd/resolve/stub-resolv.conf, which is
# only created by resolved at runtime (a dangling symlink means no resolver).
# Host queries go through dae's eBPF DNS interception, same as the old NixOS
# setup; LAN clients get 10.10.10.1 from the DHCP server and dae answers them.
RUN echo 'router' > /etc/hostname \
    && ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime \
    && printf 'LANG=en_US.UTF-8\n' > /etc/locale.conf \
    && rm -f /etc/resolv.conf \
    && printf 'nameserver 223.5.5.5\nnameserver 223.6.6.6\n' > /etc/resolv.conf

# No accounts are created here on purpose: the only login is root via the key in
# /etc/ssh/authorized_keys/root. Extra accounts are created manually on the
# running system (they land in /etc + /var/home, which survive upgrades).

# ── initramfs (r8152 must be present in the initrd) ──
# Rerun this step after touching /usr/lib/dracut/dracut.conf.d.
RUN set -eux; \
    kver=$(ls /usr/lib/modules); \
    DRACUT_NO_XATTR=1 dracut -vf "/usr/lib/modules/${kver}/initramfs.img" "${kver}"

# ── structural validation ──
RUN bootc container lint
