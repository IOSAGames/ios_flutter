"""Prepare Runner's built Info.plist before Flutter embeds its frameworks."""

import base64
import os
import plistlib
from pathlib import Path


def prepare_vm_service(plist):
    mode = os.environ.get("FLUTTER_BUILD_MODE", os.environ.get("CONFIGURATION", "")).lower()
    publish = mode in ("debug", "profile") and os.environ.get("DISABLE_PORT_PUBLICATION") != "YES"
    service = "_dartVmService._tcp"
    description = "允许电脑上的 Flutter 开发工具通过局域网连接此应用以进行调试。"
    services = plist.get("NSBonjourServices", [])

    # Flutter 3.29 inserts its service at index zero, including on incremental builds.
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
    settings = {
        "FACEBOOK_APP_ID": "FacebookAppID",
        "FACEBOOK_CLIENT_TOKEN": "FacebookClientToken",
    }
    values = {}
    for encoded in os.environ.get("DART_DEFINES", "").split(","):
        if encoded:
            key, _, value = base64.b64decode(encoded).decode("utf-8").partition("=")
            if key in settings:
                values[key] = value
    updated = plist.copy()
    prepare_vm_service(updated)
    for key, plist_key in settings.items():
        if values.get(key):
            updated[plist_key] = values[key]
        else:
            updated.pop(plist_key, None)
    if updated != plist:
        fmt = plistlib.FMT_BINARY if original.startswith(b"bplist") else plistlib.FMT_XML
        plist_path.write_bytes(plistlib.dumps(updated, fmt=fmt, sort_keys=False))


if __name__ == "__main__":
    main()
