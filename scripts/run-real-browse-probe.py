#!/usr/bin/env python3
"""Run production scene/loader on real playlist metadata with isolated real-cover sessions."""
import argparse
import os
import subprocess
from pathlib import Path

project = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--build-only', action='store_true')
parser.add_argument('--skip-build', action='store_true')
parser.add_argument('--source-root', type=Path, default=project / 'Sources/SonoPlayer')
parser.add_argument('--tracks', type=Path, required=True)
parser.add_argument('--corpus', type=Path, required=True)
parser.add_argument('--mode', choices=['record', 'replay', 'live'], default='replay')
parser.add_argument('--output', type=Path, required=True)
args = parser.parse_args()
args.output = args.output.resolve()
args.output.parent.mkdir(parents=True, exist_ok=True)
args.corpus.mkdir(parents=True, exist_ok=True)
scene = args.output.parent / 'ProbeBrowseScene.swift'
# Test dependency injection only. No scene/loader algorithm is changed.
if not args.skip_build:
    source = (args.source_root / 'NativeBrowseScene.swift').read_text()
    marker = '    var validationFoldMaskCount: Int'
    assert source.count(marker) == 1
    # Observational getter only, shared by the saved baseline and current source.
    source = source.replace(marker, '    var validationResolvedArtwork: Set<String> { Set(cards.compactMap { id, card in card.token == nil && card.loadedPixels > 0 ? id : nil }) }\n' + marker)
    scene.write_text(source)
sources = sorted(p for p in args.source_root.resolve().glob('*.swift') if p.name not in ('SonoPlayer.swift', 'Browser.swift', 'NativeBrowseScene.swift'))
cache = args.output.parent / 'real-module-cache'
cache.mkdir(parents=True, exist_ok=True)
binary = args.output.parent / 'SonoRealCoverProbe'
if not args.skip_build:
    sdk = subprocess.check_output(['xcrun', '--sdk', 'macosx26.5', '--show-sdk-path'], text=True).strip()
    subprocess.run(['xcrun', '--sdk', 'macosx26.5', 'swiftc', '-O', '-sdk', sdk, '-D', 'DEBUG', '-parse-as-library', '-swift-version', '6', '-target', 'arm64-apple-macos26.0', '-module-cache-path', str(cache), *map(str, sources), str(scene), str(project / 'Tests/SonoPlayerTests/RealBrowseProbe.swift'), '-o', str(binary)], check=True)
env = dict(os.environ, SONO_REAL_MODE=args.mode, SONO_REAL_CORPUS=str(args.corpus.resolve()))
if not args.build_only:
    subprocess.run([str(binary), str(args.tracks.resolve()), str(args.output)], env=env, check=True)
