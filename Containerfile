# fedora-bootc-router: Landscape owns the network, sing-box containers do the
# proxying. Static config lives in /usr; only machine-local state in /etc.
FROM quay.io/fedora/fedora-bootc:44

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

# sing-box is not packaged in Fedora; the flow containers and the host service
# share this binary.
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

# Static musl build, so the image does not depend on a glibc version. The web
# assets ship as a separate zip.
ARG LANDSCAPE_VERSION=0.28.3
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

COPY rootfs/ /

# landscape_init.toml is only importable by the binary that wrote it; a mismatch
# means a box that boots without an address.
RUN set -eux; \
    want=$(sed -n 's/^version = "\(.*\)"$/\1/p' /usr/share/network-services/landscape/landscape_init.toml); \
    got=$(/usr/bin/landscape-webserver --version | awk '{print $NF}'); \
    test "$want" = "$got"

# Landscape needs :53, so resolved and its socket units go away: a socket unit
# would socket-activate the resolver back and the DNS listener would fail.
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
# Quadlet units self-enable through their [Install] section.

# resolved is masked, so resolv.conf must be a real file. The host resolves
# through Landscape, which puts its traffic under the same rules as the LAN;
# the public resolver is glibc's fallback.
RUN echo 'router' > /etc/hostname \
    && ln -sf /usr/share/zoneinfo/Asia/Shanghai /etc/localtime \
    && printf 'LANG=en_US.UTF-8\n' > /etc/locale.conf \
    && rm -f /etc/resolv.conf \
    && printf 'nameserver 127.0.0.1\nnameserver 223.5.5.5\n' > /etc/resolv.conf

# Rerun the dracut step after touching /usr/lib/dracut/dracut.conf.d.
RUN set -eux; \
    kver=$(ls /usr/lib/modules); \
    DRACUT_NO_XATTR=1 dracut -vf "/usr/lib/modules/${kver}/initramfs.img" "${kver}"

RUN bootc container lint
