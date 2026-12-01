#!/usr/bin/env python3
"""Validate the production package and optionally create a GitHub draft."""
import argparse
import hashlib
from pathlib import Path
import plistlib
import subprocess
import xml.etree.ElementTree as ET
from zipfile import ZipFile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("directory", type=Path)
parser.add_argument("tag")
parser.add_argument("sign_update", type=Path)
parser.add_argument("account")
mode = parser.add_mutually_exclusive_group(required=True)
mode.add_argument("--check-only", action="store_true")
mode.add_argument("--release-notes", type=Path, help="reviewed public release notes")
args = parser.parse_args()
repo = "853578158/SONO-MUSIC"
ns = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
items = ET.parse(args.directory / "appcast.xml").findall("channel/item")
item, = items
build = item.findtext(ns + "version", "")
version = item.findtext(ns + "shortVersionString", "")
if not build.isdecimal() or not all(p.isdecimal() for p in version.split(".")):
    parser.error("Invalid appcast version.")
if args.tag != f"v{version}-({build})":
    parser.error("Tag must match the appcast version and build.")
base = f"SONO-MUSIC-{version}-build{build}-preview-arm64"
archive = args.directory / (base + ".zip")
image = args.directory / (base + ".dmg")
manifest = args.directory / "SHA256SUMS.txt"
expected = {f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}" for p in (archive, image)}
if sorted(manifest.read_text().splitlines()) != sorted(expected):
    parser.error("Package hashes differ from SHA256SUMS.txt.")
enclosure, = item.findall("enclosure")
url = f"https://github.com/{repo}/releases/download/{args.tag}/{archive.name}"
if enclosure.get("url") != url or enclosure.get("length") != str(archive.stat().st_size):
    parser.error("Unexpected production asset URL or length.")
with ZipFile(archive) as bundle:
    info = plistlib.loads(bundle.read("SONO MUSIC.app/Contents/Info.plist"))
if (str(info["CFBundleVersion"]), info["CFBundleShortVersionString"]) != (build, version):
    parser.error("The appcast and archive versions differ.")
subprocess.run([args.sign_update, "--verify", "--account", args.account,
                archive, enclosure.attrib[ns + "edSignature"]], check=True)
if args.release_notes:
    root = Path(__file__).resolve().parents[1]
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=root, text=True).strip()
    commit = git("rev-parse", "refs/tags/" + args.tag + "^{commit}")
    if git("status", "--porcelain") or commit != git("rev-parse", "HEAD"):
        parser.error("A clean checkout of the approved release tag is required.")
    ref = "refs/tags/" + args.tag
    remote = git("ls-remote", "https://github.com/" + repo + ".git", ref)
    if remote.split() != [git("rev-parse", ref), ref]:
        parser.error("Remote release tag must match the approved local tag.")
    subprocess.run(["gh", "release", "create", args.tag, archive, image, manifest,
                    "--repo", repo, "--draft", "--verify-tag", "--title", item.findtext("title"),
                    "--notes-file", args.release_notes], check=True, cwd=Path.cwd())
print("Production package verified.")
