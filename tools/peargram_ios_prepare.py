#!/usr/bin/env python3
"""Use the exact original Android artwork; preserve upstream source license notices."""
import base64, hashlib, json, re, subprocess, plistlib
from pathlib import Path

root = Path(__file__).resolve().parents[1]
assets = root / "tools" / "peargram-ios-assets"
data = base64.b64decode((assets / "app-icon.png.b64").read_text(), validate=False)
assert hashlib.sha256(data).hexdigest() == "f5702f3191f7c284b17c775fea9a5968062a25ca005c813521b090e38c0b243c"
source = assets / "app-icon.png"
source.write_bytes(data)
ios = root / "Telegram" / "Telegram-iOS"
# Brand human-facing permission prompts and document descriptions; keep identifiers intact.
app_info = ios / "Info.plist"
info = plistlib.loads(app_info.read_bytes())
info["CFBundleName"] = "PearGram"
info["CFBundleDisplayName"] = "PearGram"
for key, value in list(info.items()):
    if key.endswith("UsageDescription") and isinstance(value, str):
        info[key] = re.sub(r"\\b(?:OwpenGram|Telegram)\\b", "PearGram", value, flags=re.I)
for document_type in info.get("CFBundleDocumentTypes", []):
    if isinstance(document_type.get("CFBundleTypeName"), str):
        document_type["CFBundleTypeName"] = re.sub(r"\\b(?:OwpenGram|Telegram)\\b", "PearGram", document_type["CFBundleTypeName"], flags=re.I)
app_info.write_bytes(plistlib.dumps(info, sort_keys=False))
# Composer icon is the actual primary target of the current Bazel build.
composer = ios / "Telegram.icon"
meta = composer / "icon.json"
config = json.loads(meta.read_text())
layer = config["groups"][0]["layers"][0]
dest = composer / "Assets" / layer["image-name"]
dest.write_bytes(data)
layer["glass"] = False
config["groups"][0]["shadow"]["opacity"] = 0.0
config["groups"][0]["translucency"]["enabled"] = False
meta.write_text(json.dumps(config, indent=2) + "\n")

# Use the same icon for legacy app icon slots, where available.
for folder in [ios / "DefaultAppIcon.xcassets", ios / "AppIcons.xcassets" / "BlueIcon.appiconset"]:
    for meta in folder.rglob("Contents.json"):
        if not meta.parent.name.endswith(".appiconset"):
            continue
        config = json.loads(meta.read_text())
        for item in config.get("images", []):
            if "filename" not in item or "size" not in item:
                continue
            size = round(float(item["size"].split("x")[0]) * float(item.get("scale", "1x")[:-1]))
            dest = meta.parent / item["filename"]
            subprocess.run(["sips", "-z", str(size), str(size), str(source), "--out", str(dest)], check=True, stdout=subprocess.DEVNULL)

# Change the values of localizable UI strings only; keys and protocol names
# remain the same. Keep legal/copyright/upstream attribution entries intact.
values = re.compile(r'("(?:(?:\\.)|[^"\\])*"\s*=\s*")((?:\\.|[^"\\])*)(";)')
def brand(m):
    key, value, suffix = m.groups()
    if re.search(r"license|copyright|attribution|opensource|open.source|legal", key, re.I):
        return m.group(0)
    value = re.sub(r"https?://(?:www\.)?telegram\.org/(?:faq|support)(?:\?[^\s\"\\]*)?", "https://pear-me.duckdns.org/", value, flags=re.I)
    parts = re.split(r'(https?://[^\s\"\\]+|(?:tg|owpg)://[^\s\"\\]+|[\w.+-]+@[\w.-]+\.[A-Za-z]+)', value)
    for i in range(0, len(parts), 2):
        parts[i] = re.sub(r"\b(?:OwpenGram|Telegram)\b", "PearGram", parts[i], flags=re.I)
    return key + "".join(parts) + suffix
changed = 0
for path in root.rglob("*.strings"):
    if ".git" in path.parts or "third-party" in path.parts:
        continue
    raw = path.read_bytes()
    encoding = "utf-16" if raw.startswith((b"\xff\xfe", b"\xfe\xff")) else "utf-8"
    try:
        old = raw.decode(encoding)
    except UnicodeError:
        continue
    new = values.sub(brand, old)
    if new != old:
        path.write_bytes(new.encode(encoding))
        changed += 1
print(f"PearGram branding applied: {changed} localization files; original icon SHA-256 verified")
