"""Copy Flutter build defines into the built Info.plist before Runner is signed."""

import base64
import os
import plistlib
from pathlib import Path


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
