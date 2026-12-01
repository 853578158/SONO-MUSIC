#!/usr/bin/env python3
"""Verify a served Sono feed and its signed ZIP against the expected build."""
import argparse
from pathlib import Path
import plistlib
import subprocess
from tempfile import mkdtemp
from urllib.parse import urlsplit
from urllib.request import urlopen
import xml.etree.ElementTree as ET
from zipfile import ZipFile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("feed")
parser.add_argument("build", type=int)
parser.add_argument("sign_update", type=Path)
parser.add_argument("key_account")
parser.add_argument("scratch_directory", type=Path)
args = parser.parse_args()
namespace = {"sparkle": "http://www.andymatuschak.org/xml-namespaces/sparkle"}

def fetch(url):
    location = urlsplit(url)
    if location.scheme != "https" and not (location.scheme == "http" and location.hostname == "localhost"):
        raise ValueError("Expected HTTPS or localhost")
    with urlopen(url, timeout=30) as response:
        resolved = urlsplit(response.url)
        if resolved.scheme != "https" and not (location.hostname == resolved.hostname == "localhost"):
            raise ValueError("Unexpected download redirect")
        return response.read()

feed = ET.fromstring(fetch(args.feed))
items = [
    item for item in feed.findall("channel/item")
    if item.findtext("sparkle:version", namespaces=namespace) == str(args.build)
]
if len(items) != 1:
    raise ValueError("Expected one feed item for the requested build")
enclosure = items[0].find("enclosure")
archive = fetch(enclosure.attrib["url"])
if len(archive) != int(enclosure.attrib["length"]):
    raise ValueError("Published archive length differs from appcast")
saved = Path(mkdtemp(prefix="served-update-", dir=args.scratch_directory)) / "update.zip"
saved.write_bytes(archive)
subprocess.run([
    args.sign_update, "--verify", "--account", args.key_account,
    saved, enclosure.attrib["{" + namespace["sparkle"] + "}edSignature"],
], check=True)
with ZipFile(saved) as bundled:
    info = plistlib.loads(bundled.read("SONO MUSIC.app/Contents/Info.plist"))
if str(info["CFBundleVersion"]) != str(args.build) or info["CFBundleShortVersionString"] != items[0].findtext("sparkle:shortVersionString", namespaces=namespace):
    raise ValueError("Published archive version differs from appcast")
print(f"Verified published build {args.build}")
