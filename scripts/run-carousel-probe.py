#!/usr/bin/env python3
"""Compare current or saved production sources with the same carousel workload."""
import argparse
import subprocess
from pathlib import Path

project = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--source-root', type=Path, default=project / 'Sources/SonoPlayer')
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--skip-build', action='store_true')
parser.add_argument('--build-only', action='store_true')
args = parser.parse_args()
output = args.output.resolve()
output.parent.mkdir(parents=True, exist_ok=True)
cache = output.parent / 'carousel-module-cache'
cache.mkdir(exist_ok=True)
binary = output.parent / 'SonoCarouselProbe'
sources = sorted(p for p in args.source_root.resolve().glob('*.swift') if p.name not in ('SonoPlayer.swift', 'Browser.swift'))
if not args.skip_build:
    sdk = subprocess.check_output(['xcrun', '--sdk', 'macosx26.5', '--show-sdk-path'], text=True).strip()
    subprocess.run(['xcrun', '--sdk', 'macosx26.5', 'swiftc', '-O', '-sdk', sdk, '-D', 'DEBUG', '-parse-as-library', '-swift-version', '6', '-target', 'arm64-apple-macos26.0',
                    '-module-cache-path', str(cache), *map(str, sources), str(project / 'Tests/SonoPlayerTests/CarouselPerformanceProbe.swift'), '-o', str(binary)], check=True)
if not args.build_only:
    subprocess.run([str(binary), str(output)], check=True)
