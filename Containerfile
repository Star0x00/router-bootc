# fedora-bootc-router
#
# Scope so far: installable, bootable, SSH, plus Landscape (eBPF router, enabled:
# it now owns interfaces, DHCP and NAT) with two sing-box flow containers
# (`singbox_big` / `singbox_small` collections) and Sub-Store (quadlet).
# Forgejo (quadlet container). Remaining containers come later.
#
# Rule: static config goes in /usr; only machine-local state belongs in /etc.
FROM quay.io/fedora/fedora-bootc:44

# ── base packages ──
RUN dnf -y install --setopt=install_weak_deps=False \
        nftables \
        openssh-server \
        jq curl wget iproute iputils tcpdump bind-utils bpftool \
        tar rsync vim-enhanced less \
        podman glibc-langpack-en sudo \
        podman-docker \
        iwd iw \
        unzip \
        uv \
    && dnf clean all \
    && rm -rf /var/cache/dnf /var/cache/libdnf5

# ── stage 3a: dae (eBPF transparent proxy) ──
# Upstream RPM repo; the package ships /usr/bin/dae plus a stock systemd unit
# and an example /etc/dae/config.dae (overwritten by rootfs/ below).
RUN curl -fsSL -o /etc/yum.repos.d/daeuniverse.repo https://daeuniverse.pages.dev/daeuniverse.repo \
    && dnf -y install --setopt=install_weak_deps=False dae \
    && dnf clean all \
    && rm -rf /var/cache/dnf /var/cache/libdnf5

# ── sing-box: SOCKS5 outbound for dae ──
# Not packaged in Fedora, so take the upstream static binary. sing-box owns the
# node pool / urltest / failover; dae only decides direct vs proxy.
ARG SINGBOX_VERSION=1.14.4
RUN set -eux; \
    case "$(uname -m)" in \
        x86_64) arch=amd64 ;; \
        aarch64) arch=arm64 ;; \
        *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    name="sing-box-${SINGBOX_VERSION}-linux-${arch}"; \
    curl -fsSL -o /tmp/sing-box.tar.gz \
        "https://github.com/SagerNet/sing-box/releases/download/v${SINGBOX_VERSION}/${name}.tar.gz"; \
    tar -xzf /tmp/sing-box.tar.gz -C /tmp; \
    install -m 0755 "/tmp/${name}/sing-box" /usr/bin/sing-box; \
    rm -rf /tmp/sing-box.tar.gz "/tmp/${name}"; \
    /usr/bin/sing-box version

RUN curl -fsSL -o /etc/yum.repos.d/throne.repo https://throneproj.github.io/Throne/rpm/throne.repo \
    && dnf -y install --setopt=install_weak_deps=False throne \
    && dnf clean all \
    && rm -rf /var/cache/dnf /var/cache/libdnf5 \
    && test -x /opt/Throne/Throne \
    && test -x /opt/Throne/ThroneCore \
    && command -v thronectl

# ── landscape: eBPF router (DNS-driven flows), installed but not enabled ──
# Takes over interfaces, DHCP and NAT once it is configured, so it must be
# started on purpose (see README). Upstream ships a static musl binary plus the
# web assets in a separate zip; the static build keeps the image free of a
# glibc version dependency.
ARG LANDSCAPE_VERSION=0.28.3
# A landscape_init.toml is only importable by the same version, so bump this
# together with any config file shipped for it.
RUN set -eux; \
    case "$(uname -m)" in \
        x86_64) arch=x86_64 ;; \
        aarch64) arch=aarch64 ;; \
        *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;; \
    esac; \
    base="https://github.com/ThisSeanZhang/landscape/releases/download/v${LANDSCAPE_VERSION}"; \
    curl -fsSL --retry 3 --retry-all-errors -o /usr/bin/landscape-webserver \
        "${base}/landscape-webserver-${arch}-static"; \
    chmod 0755 /usr/bin/landscape-webserver; \
    curl -fsSL --retry 3 --retry-all-errors -o /tmp/static.zip "${base}/static.zip"; \
    unzip -q /tmp/static.zip -d /tmp/landscape-static; \
    install -d /usr/lib/landscape-router/static; \
    cp -a /tmp/landscape-static/static/. /usr/lib/landscape-router/static/; \
    rm -rf /tmp/static.zip /tmp/landscape-static; \
    test -f /usr/lib/landscape-router/static/index.html; \
    /usr/bin/landscape-webserver --version

# ── static config ──
COPY rootfs/ /

# dae refuses configs that are group-writable or readable by others (0640 max).
RUN chmod 0640 /etc/dae/config.dae /etc/dae/config.d/*.dae

# The shipped landscape_init.toml is only importable by the binary that wrote it,
# and a mismatch there means a box that boots without an address. Fail the build
# instead of finding out on first boot.
RUN set -eux; \
    want=$(sed -n 's/^version = "\(.*\)"$/\1/p' /usr/share/network-services/landscape/landscape_init.toml); \
    got=$(/usr/bin/landscape-webserver --version | awk '{print $NF}'); \
    test "$want" = "$got"

# ── enable / mask (bootc cannot start units at build time) ──
# Landscape needs :53, so systemd-resolved goes away entirely. Its socket units
# are masked too: on a box where the resolver had been started, they keep
# socket-activating it back and Landscape's DNS listener dies with "address
# already in use".
RUN systemctl mask \
        NetworkManager.service \
        NetworkManager-wait-online.service \
        firewalld.service \
        systemd-resolved.service \
        systemd-resolved-varlink.socket \
        systemd-resolved-monitor.socket \
    && systemctl enable \
        sshd.service \
        nftables.service \
        landscape-webserver.service \
        landscape-edge-netfilter.service \
        landscape-cache-guard.timer \
        singbox-fetch@big.service \
        singbox-fetch@small.service \
        podman-network.service \
        podman.socket \
        iwd.service
# Quadlet units under /usr/share/containers/systemd are generated at boot;
# their [Install] section makes them start without an explicit enable.

# ── machine identity ──
# systemd-resolved is masked, so /etc/resolv.conf must be a real file: the base
# image ships it as a symlink to /run/systemd/resolve/stub-resolv.conf, which is
# only created by resolved at runtime (a dangling symlink means no resolver).
# The host resolves through Landscape itself, so its own traffic is split by
# the same rules as the LAN (flow 0: the datapath reads the DNS marks and the
# destination-IP rules for locally generated packets). The public resolver is
# the fallback, which glibc only consults when 127.0.0.1 times out, so a dead
# Landscape delays updates instead of silently letting them bypass the proxy.
RUN echo 'router' > /etc/hostname \
    && ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime \
    && printf 'LANG=en_US.UTF-8\n' > /etc/locale.conf \
    && rm -f /etc/resolv.conf \
    && printf 'nameserver 127.0.0.1\nnameserver 223.5.5.5\n' > /etc/resolv.conf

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
