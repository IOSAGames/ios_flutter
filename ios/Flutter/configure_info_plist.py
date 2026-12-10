"""Prepare Runner's built Info.plist before Flutter embeds its frameworks."""

import os
import plistlib
from pathlib import Path


def prepare_vm_service(plist):
    mode = os.environ.get("FLUTTER_BUILD_MODE", os.environ.get("CONFIGURATION", "")).lower()
    publish = mode in ("debug", "profile") and os.environ.get("DISABLE_PORT_PUBLICATION") != "YES"
    service = "_dartVmService._tcp"
    description = "允许电脑上的 Flutter 开发工具通过局域网连接此应用以进行调试。"
    services = plist.get("NSBonjourServices", [])

    # Flutter inserts its service at index zero, including on incremental builds.
    if publish or service in services:
        remaining = [item for item in services if item != service]
        if publish or remaining:
            plist["NSBonjourServices"] = remaining
        else:
            del plist["NSBonjourServices"]
    if publish:
        plist.setdefault("NSLocalNetworkUsageDescription", description)
    elif plist.get("NSLocalNetworkUsageDescription") == description:
        del plist["NSLocalNetworkUsageDescription"]


def main():
    plist_path = Path(os.environ["TARGET_BUILD_DIR"]) / os.environ["INFOPLIST_PATH"]
    original = plist_path.read_bytes()
    plist = plistlib.loads(original)
    updated = plist.copy()
    prepare_vm_service(updated)
    if updated != plist:
        fmt = plistlib.FMT_BINARY if original.startswith(b"bplist") else plistlib.FMT_XML
        plist_path.write_bytes(plistlib.dumps(updated, fmt=fmt, sort_keys=False))


if __name__ == "__main__":
    main()
