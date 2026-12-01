#!/usr/bin/env python3
"""Create install and update artifacts from one signed Sono candidate."""
import argparse
import base64
import json
from hashlib import sha256
from pathlib import Path
import plistlib
import subprocess
from tempfile import mkdtemp
from urllib.parse import quote, urlsplit
import xml.etree.ElementTree as ET

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("app", type=Path)
parser.add_argument("output", type=Path, help="new artifact directory")
parser.add_argument("asset_base_url", help="URL of the directory serving the update ZIP")
parser.add_argument("sparkle_tools", type=Path)
parser.add_argument("key_account")
parser.add_argument("--notes", type=Path)
parser.add_argument(
    "--scratch-directory", type=Path,
    default=Path(__file__).resolve().parents[2] / "Sono-Player-macOS-Files/temporary",
)
parser.add_argument("--draft-tag", help="validate and upload a production draft after packaging")
parser.add_argument("--release-notes", type=Path, help="reviewed public GitHub release notes")
args = parser.parse_args()
if bool(args.draft_tag) != bool(args.release_notes):
    parser.error("--draft-tag and --release-notes must be supplied together.")
app = args.app.resolve(strict=True)
with (app / "Contents/Info.plist").open("rb") as stream:
    info = plistlib.load(stream)
version = str(info["CFBundleShortVersionString"])
build = str(info["CFBundleVersion"])
if not build.isdecimal() or int(build) <= 9 or any(not part.isdecimal() for part in version.split(".")):
    parser.error("The candidate must have a numeric release version and an update build greater than 9.")
asset = urlsplit(args.asset_base_url)
if asset.query or asset.fragment or not (
    asset.scheme == "https" and asset.hostname
    or asset.scheme == "http" and asset.hostname == "localhost"
    and info["CFBundleIdentifier"] == "app.sono.native.update-test"
):
    parser.error("Use an HTTPS asset directory, or localhost for an isolated test build.")

def run(*command, capture=False):
    return subprocess.run(command, check=True, text=True, capture_output=capture).stdout

key = run(args.sparkle_tools / "generate_keys", "--account", args.key_account, "-p", capture=True).strip()
if key != info["SUPublicEDKey"]:
    parser.error("The signing account does not match the candidate's embedded public key.")
run("codesign", "--verify", "--deep", "--strict", app)
run("python3", Path(__file__).with_name("check-candidate.py"), app)
args.output.mkdir(parents=True)
base = f"SONO-MUSIC-{version}-build{build}-preview-arm64"
archive = args.output / f"{base}.zip"
image = args.output / f"{base}.dmg"
run("ditto", "-c", "-k", "--keepParent", app, archive)
signature = run(args.sparkle_tools / "sign_update", "--account", args.key_account, "-p", archive, capture=True).strip()
if len(base64.b64decode(signature, validate=True)) != 64:
    raise ValueError("Unexpected EdDSA signature")
scratch = args.scratch_directory
scratch.mkdir(parents=True, exist_ok=True)
stage = Path(mkdtemp(prefix="sono-dmg-", dir=scratch))
staged_app = stage / app.name
run("ditto", app, staged_app)
if list(stage.iterdir()) != [staged_app]:
    raise ValueError("Unexpected disk image contents")
run("python3", Path(__file__).with_name("check-candidate.py"), staged_app)
run("hdiutil", "create", "-volname", "SONO MUSIC", "-srcfolder", stage, "-format", "UDZO", image)
run("hdiutil", "verify", image)
mount = Path(mkdtemp(prefix="sono-dmg-mount-", dir=scratch))
run("hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, image)
try:
    mounted_app = mount / app.name
    run("codesign", "--verify", "--deep", "--strict", mounted_app)
    run("python3", Path(__file__).with_name("check-candidate.py"), mounted_app)
    with (mounted_app / "Contents/Info.plist").open("rb") as stream:
        mounted_info = plistlib.load(stream)
    if any(mounted_info.get(key) != info.get(key) for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleShortVersionString")):
        raise ValueError("Mounted disk image application identity differs from candidate")
finally:
    run("hdiutil", "detach", mount)

sparkle = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", sparkle)
rss = ET.Element("rss", version="2.0")
channel = ET.SubElement(rss, "channel")
ET.SubElement(channel, "title").text = "SONO MUSIC"
item = ET.SubElement(channel, "item")
ET.SubElement(item, "title").text = f"{version} ({build})"
ET.SubElement(item, f"{{{sparkle}}}version").text = build
ET.SubElement(item, f"{{{sparkle}}}shortVersionString").text = version
ET.SubElement(item, f"{{{sparkle}}}minimumSystemVersion").text = info["LSMinimumSystemVersion"]
history = json.loads((app / "Contents/Resources/ReleaseHistory.json").read_text())
entry = next((entry for entry in history if entry["build"] == int(build) and entry["version"] == version), None)
if entry:
    sections = [
        heading + "\n" + "\n".join("• " + line for line in entry[heading])
        for heading in ("新增", "优化", "修复") if entry.get(heading)
    ]
    if sections:
        ET.SubElement(item, "description").text = "\n\n".join(sections)
elif args.notes:
    ET.SubElement(item, "description").text = args.notes.read_text().strip()
ET.SubElement(item, "enclosure", {
    "url": args.asset_base_url.rstrip("/") + "/" + quote(archive.name),
    "type": "application/octet-stream",
    "length": str(archive.stat().st_size),
    f"{{{sparkle}}}edSignature": signature,
})
ET.indent(rss)
ET.ElementTree(rss).write(args.output / "appcast.xml", encoding="utf-8", xml_declaration=True)
(args.output / "SHA256SUMS.txt").write_text("".join(
    f"{sha256(path.read_bytes()).hexdigest()}  {path.name}\n" for path in (archive, image)
))
if args.draft_tag:
    run("python3", Path(__file__).with_name("draft-release.py"), args.output,
        args.draft_tag, args.sparkle_tools / "sign_update", args.key_account,
        "--release-notes", args.release_notes)
