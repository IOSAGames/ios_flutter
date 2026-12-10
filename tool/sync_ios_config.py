"""Apply tool/config.json to Runner's source Info.plist."""

import copy
import json
import os
import plistlib
import re
import stat
import sys
import tempfile
from pathlib import Path
from urllib.parse import urlsplit
from xml.parsers.expat import ExpatError


def update_url_scheme(plist, app_id):
    new_scheme = "fb" + app_id
    managed = {new_scheme}
    if plist.get("FacebookAppID"):
        managed.add("fb" + str(plist["FacebookAppID"]))

    url_types = plist.setdefault("CFBundleURLTypes", [])
    registered = False
    for entry in url_types[:]:
        schemes = entry.get("CFBundleURLSchemes", [])
        if managed.isdisjoint(schemes):
            continue
        updated = []
        for scheme in schemes:
            if scheme not in managed:
                updated.append(scheme)
            elif not registered:
                updated.append(new_scheme)
                registered = True
        if updated:
            entry["CFBundleURLSchemes"] = updated
        else:
            url_types.remove(entry)
    if not registered:
        url_types.append({"CFBundleURLSchemes": [new_scheme]})


def sync(config_path, plist_path):
    config = json.loads(config_path.read_text(encoding="utf-8-sig"))
    if not isinstance(config, dict):
        raise ValueError("tool/config.json 需要是 JSON 对象")

    def field(key, optional=False):
        value = config.get(key, "" if optional else None)
        if not isinstance(value, str):
            raise ValueError(f"tool/config.json 的 {key} 需要是字符串")
        return value.strip()

    app_id = field("FACEBOOK_APP_ID", optional=True)
    token = field("FACEBOOK_CLIENT_TOKEN", optional=True)
    patch_url = field("PLATFORM_PATCH_URL")
    display_name = field("FACEBOOK_DISPLAY_NAME", optional=True)
    if app_id and not re.fullmatch("[0-9]+", app_id):
        raise ValueError("FACEBOOK_APP_ID 请填写 Meta 应用的数字 ID")
    if patch_url:
        url = urlsplit(patch_url)
        if url.scheme not in ("https", "http") or not url.hostname or re.search(r"\s", patch_url):
            raise ValueError("PLATFORM_PATCH_URL 需要是完整的 HTTP 或 HTTPS 地址")
        # Accessing port validates both its syntax and its range.
        _ = url.port

    original = plist_path.read_bytes()
    previous = plistlib.loads(original)
    plist = copy.deepcopy(previous)
    if app_id:
        update_url_scheme(plist, app_id)
        plist["FacebookAppID"] = app_id
    if token:
        plist["FacebookClientToken"] = token
    plist["FacebookDisplayName"] = (
        display_name or plist.get("FacebookDisplayName")
        or plist.get("CFBundleDisplayName") or plist["CFBundleName"]
    )
    if patch_url:
        plist["PlatformPatchURL"] = patch_url
    else:
        plist.pop("PlatformPatchURL", None)
    plist.pop("PlatformPatchSHA256", None)

    if plist == previous:
        return False
    fmt = plistlib.FMT_BINARY if original.startswith(b"bplist") else plistlib.FMT_XML
    data = plistlib.dumps(plist, fmt=fmt, sort_keys=False)
    if fmt == plistlib.FMT_XML and b"\r\n" in original:
        data = data.replace(b"\n", b"\r\n")
    tmp = tempfile.NamedTemporaryFile(dir=plist_path.parent, delete=False)
    temporary = Path(tmp.name)
    try:
        with tmp:
            tmp.write(data)
        temporary.chmod(stat.S_IMODE(plist_path.stat().st_mode))
        os.replace(temporary, plist_path)
    finally:
        if temporary.exists():
            temporary.unlink()
    return True


if __name__ == "__main__":
    tool_dir = Path(__file__).resolve().parent
    try:
        changed = sync(tool_dir / "config.json", tool_dir.parent / "ios/Runner/Info.plist")
    except (OSError, ValueError, ExpatError, plistlib.InvalidFileException) as error:
        sys.exit(f"同步失败：{error}")
    print("已更新 ios/Runner/Info.plist" if changed else "ios/Runner/Info.plist 已与配置一致")
