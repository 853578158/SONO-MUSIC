#!/usr/bin/env python3
"""Compile the same standalone cold-window probe against current or saved sources."""
import argparse
import subprocess
from pathlib import Path

project = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--source-root", type=Path, default=project / "Sources/SonoPlayer")
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
args.output = args.output.resolve()
args.output.parent.mkdir(parents=True, exist_ok=True)
cache = args.output.parent / "cold-module-cache"
cache.mkdir(parents=True, exist_ok=True)
sources = sorted(p for p in args.source_root.resolve().glob("*.swift") if p.name not in ("SonoPlayer.swift", "Browser.swift"))
binary = args.output.parent / "SonoColdProbe"
sdk = subprocess.check_output(["xcrun", "--sdk", "macosx26.5", "--show-sdk-path"], text=True).strip()
subprocess.run(["xcrun", "--sdk", "macosx26.5", "swiftc", "-O", "-sdk", sdk, "-D", "DEBUG", "-parse-as-library", "-swift-version", "6", "-target", "arm64-apple-macos26.0", "-module-cache-path", str(cache),
                *map(str, sources), str(project / "Tests/SonoPlayerTests/ColdBrowseProbe.swift"), "-o", str(binary)], check=True)
subprocess.run([str(binary), str(args.output)], check=True)
