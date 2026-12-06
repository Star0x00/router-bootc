#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.14"
# dependencies = []
# ///
"""Build a sing-box config from a Sub-Store collection.

Restored from the NixOS setup (sing-box.nix + gen-singbox-base.mjs):

    🚀 节点选择    selector  [🚀 Cloudflare, ♻️ 自动选择, <every node>]  default 🚀 Cloudflare
    🚀 Cloudflare  urltest   all nodes, tested against cp.cloudflare.com
    ♻️ 自动选择    urltest   all nodes, tested against gstatic
    direct / block

dae decides direct vs proxy; these groups only pick a node. The config is
staged in a temp dir and validated with `sing-box check` before it replaces the
live one, so a Sub-Store that is not up yet can never truncate a working config.

    uv run --no-project update.py [--no-restart]
    uv run --no-project update.py --profile big --out /var/lib/singbox/big/config.json

Without --profile the `singbox` collection feeds /etc/sing-box/config.json (the
host instance dae uses). With --profile <p> the `singbox_<p>` collection feeds
the given path, which is what the flow containers mount.
"""

import argparse
import grp
import json
import logging
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.request
from pathlib import Path
from typing import Any

BASE_URL = "http://127.0.0.1:3001/qwerhyy123"
HEALTH_URL = f"{BASE_URL}/api/utils/env"
CONFIG_FILE = Path("/etc/sing-box/config.json")
TEMPLATE = Path(__file__).resolve().parent / "base.json"
SING_BOX, SYSTEMCTL, GROUP = "/usr/bin/sing-box", "/usr/bin/systemctl", "sing-box"

PROXY_TAG, CF_TAG, AUTO_TAG = "🚀 节点选择", "🚀 Cloudflare", "♻️ 自动选择"
GROUP_TYPES = {"selector", "urltest", "direct", "block", "dns"}
# Non-node lines some subscriptions carry ("剩余流量: ...", "套餐到期: ...").
JUNK = ("剩余", "到期")

# Region detection: a node whose name matches a keyword is renamed to
# "<region><NN>" in subscription order. Unmatched nodes keep their name.
REGIONS: tuple[tuple[str, str], ...] = (
    ("香港", r"香港|🇭🇰|(?<![A-Za-z])(?:HK|HKG|Hong\s*Kong)(?![A-Za-z])"),
    ("台湾", r"台湾|台灣|🇹🇼|(?<![A-Za-z])(?:TW|TWN|Taiwan)(?![A-Za-z])"),
    ("日本", r"日本|东京|大阪|🇯🇵|(?<![A-Za-z])(?:JP|JPN|Japan|Tokyo|Osaka)(?![A-Za-z])"),
    ("韩国", r"韩国|韓國|首尔|🇰🇷|(?<![A-Za-z])(?:KR|KOR|Korea|Seoul)(?![A-Za-z])"),
    ("新加坡", r"新加坡|狮城|獅城|🇸🇬|(?<![A-Za-z])(?:SG|SGP|Singapore)(?![A-Za-z])"),
    ("美国", r"美国|美國|🇺🇸|(?<![A-Za-z])(?:US|USA|United\s*States|America)(?![A-Za-z])"),
    ("英国", r"英国|英國|伦敦|🇬🇧|(?<![A-Za-z])(?:UK|GBR|Britain|London)(?![A-Za-z])"),
    ("德国", r"德国|德國|法兰克福|🇩🇪|(?<![A-Za-z])(?:DE|DEU|Germany|Frankfurt)(?![A-Za-z])"),
    ("法国", r"法国|法國|巴黎|🇫🇷|(?<![A-Za-z])(?:FR|FRA|France|Paris)(?![A-Za-z])"),
    ("土耳其", r"土耳其|🇹🇷|(?<![A-Za-z])(?:TR|TUR|Turkey)(?![A-Za-z])"),
    ("泰国", r"泰国|泰國|🇹🇭|(?<![A-Za-z])(?:TH|THA|Thailand)(?![A-Za-z])"),
    ("越南", r"越南|🇻🇳|(?<![A-Za-z])(?:VN|VNM|Vietnam)(?![A-Za-z])"),
)

log = logging.getLogger("sing-box-update")


class RefreshError(Exception):
    """Refresh failed; the message is short and printed as-is."""


def get(url: str, timeout: float, attempts: int = 1) -> bytes:
    """GET url, retrying a few times before giving up."""
    for attempt in range(attempts):
        try:
            with urllib.request.urlopen(url, timeout=timeout) as response:  # noqa: S310
                body: bytes = response.read()
                return body
        except OSError as error:
            if attempt == attempts - 1:
                msg = "request failed"
                raise RefreshError(msg) from error
            time.sleep(5)
    raise AssertionError


def sub_url(collection: str) -> str:
    """Download URL of one Sub-Store collection, rendered for sing-box."""
    return f"{BASE_URL}/download/collection/{collection}?target=sing-box"


def wait_for_substore() -> None:
    """Wait up to 2 min for the Sub-Store container to answer."""
    for _ in range(60):
        try:
            get(HEALTH_URL, timeout=2)
        except RefreshError:
            time.sleep(2)
        else:
            return
    msg = "Sub-Store not ready"
    raise RefreshError(msg)


def rename_by_region(nodes: list[dict[str, Any]]) -> None:
    """Rename nodes to 香港01 / 日本02 ... in subscription order."""
    counters: dict[str, int] = {}
    for node in nodes:
        name = node["tag"]
        for region, pattern in REGIONS:
            if re.search(pattern, name, re.IGNORECASE):
                counters[region] = counters.get(region, 0) + 1
                node["tag"] = f"{region}{counters[region]:02d}"
                break


def urltest(tag: str, nodes: list[str], url: str) -> dict[str, Any]:
    """Return a latency-tested group over the given nodes."""
    return {
        "type": "urltest",
        "tag": tag,
        "interrupt_exist_connections": True,
        "outbounds": nodes,
        "url": url,
        "interval": "1m",
        "tolerance": 50,
    }


def build_config(sub: dict[str, Any], template: dict[str, Any]) -> tuple[dict[str, Any], int]:
    """Return (config, pinned-field count)."""
    found: dict[str, dict[str, Any]] = {}
    for node in sub.get("outbounds") or []:
        tag = node.get("tag", "")
        if tag and node.get("type") not in GROUP_TYPES and not any(j in tag for j in JUNK):
            found.setdefault(tag, node)
    if not found:
        msg = "subscription has no nodes"
        raise RefreshError(msg)

    pinned = 0
    for node in found.values():
        tls = node.get("tls")
        # Sub-Store passes mihomo's pin field through; sing-box rejects the whole
        # config over it, and these nodes also set "insecure": true.
        if isinstance(tls, dict) and tls.pop("certificate_sha256", None) is not None:
            pinned += 1

    rename_by_region(list(found.values()))
    # Renaming can still collide (two unmatched nodes with the same name), so
    # keep only the first of each.
    nodes = {node["tag"]: node for node in found.values()}
    tags = list(nodes)
    outbounds = [
        {
            "type": "selector",
            "tag": PROXY_TAG,
            "default": CF_TAG,
            "interrupt_exist_connections": True,
            "outbounds": [CF_TAG, AUTO_TAG, *tags],
        },
        urltest(CF_TAG, tags, "https://cp.cloudflare.com/generate_204"),
        urltest(AUTO_TAG, tags, "https://www.gstatic.com/generate_204"),
        {"type": "direct", "tag": "direct"},
        {"type": "block", "tag": "block"},
        *nodes.values(),
    ]
    config = json.loads(json.dumps(template))
    config.update(outbounds=outbounds, route={**template.get("route", {}), "final": PROXY_TAG})

    # `sing-box check` does not catch dangling references, so do it here.
    refs = {tag for out in outbounds for tag in out.get("outbounds", [])}
    if missing := refs - {out["tag"] for out in outbounds}:
        msg = f"dangling outbound: {sorted(missing)[0]}"
        raise RefreshError(msg)

    return config, pinned


def check(path: Path) -> None:
    """Validate a staged config with `sing-box check`."""
    result = subprocess.run(  # noqa: S603
        [SING_BOX, "check", "-c", str(path)], capture_output=True, check=False
    )
    if result.returncode:
        msg = "sing-box check failed"
        raise RefreshError(msg)


def install(target: Path, payload: bytes) -> bool:
    """Write config.json atomically. Return False when it was unchanged."""
    config_dir = target.parent
    config_dir.mkdir(mode=0o750, parents=True, exist_ok=True)
    as_root = os.geteuid() == 0
    gid = grp.getgrnam(GROUP).gr_gid if as_root else os.getgid()
    if as_root:
        os.chown(config_dir, 0, gid)
    config_dir.chmod(0o750)

    if target.exists() and target.read_bytes() == payload:
        return False

    staged = config_dir / ".config.json"
    _ = staged.write_bytes(payload)
    if as_root:
        os.chown(staged, 0, gid)
    staged.chmod(0o640)
    _ = staged.replace(target)
    return True


def main() -> int:
    """Refresh one sing-box config and return the process exit code."""
    parser = argparse.ArgumentParser(description="Refresh a sing-box config from Sub-Store")
    parser.add_argument(
        "--profile",
        help="collection suffix: singbox_<profile> instead of the singbox collection",
    )
    parser.add_argument("--out", type=Path, help="config path to write")
    parser.add_argument("--no-restart", action="store_true")
    args = parser.parse_args()

    collection = f"singbox_{args.profile}" if args.profile else "singbox"
    target = args.out or CONFIG_FILE
    unit = f"singbox-{args.profile}.service" if args.profile else "sing-box.service"

    logging.basicConfig(level=logging.INFO, format="%(message)s", stream=sys.stderr)
    try:
        wait_for_substore()
        template: dict[str, Any] = json.loads(TEMPLATE.read_bytes())
        sub: dict[str, Any] = json.loads(get(sub_url(collection), timeout=60, attempts=3))
        config, pinned = build_config(sub, template)
        payload = (json.dumps(config, ensure_ascii=False, indent=2) + "\n").encode()
        with tempfile.TemporaryDirectory(prefix="sing-box-") as workdir:
            staged = Path(workdir) / "config.json"
            _ = staged.write_bytes(payload)
            check(staged)
    except (RefreshError, ValueError, OSError) as error:
        # Never break a working daemon over a failed refresh.
        if target.exists():
            log.error("%s; keeping the existing config", error)  # noqa: TRY400
            return 0
        log.error("%s; no usable config", error)  # noqa: TRY400
        return 1

    if not install(target, payload):
        log.info("config unchanged, not restarting")
        return 0

    log.info("wrote %s", target)
    if pinned:
        log.info("dropped tls.certificate_sha256 from %d nodes", pinned)

    if not args.no_restart:
        # --no-block: as ExecStartPre sing-box is not running yet, and waiting
        # for the restart job would deadlock.
        _ = subprocess.run(  # noqa: S603
            [SYSTEMCTL, "--no-block", "try-restart", unit], check=False
        )

    return 0


if __name__ == "__main__":
    sys.exit(main())
