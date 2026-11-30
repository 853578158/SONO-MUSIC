#!/usr/bin/env python3
"""Launch the production app normally; optionally isolate only its artwork cache."""
import argparse
import os
from pathlib import Path
import subprocess
import json
import sys
import time
import hashlib
import plistlib

project = Path(__file__).resolve().parent.parent
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--app', type=Path, default=project / 'build/SONO MUSIC.app')
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--seconds', type=int, default=60)
parser.add_argument('--range', choices=['expanded', 'previous'], default='expanded')
parser.add_argument('--background-limit', choices=['1', '2'], default='1')
parser.add_argument('--require-navigation', action='store_true')
parser.add_argument('--target-center', type=int, help='Finish after a confirmed target has remained visible')
parser.add_argument('--hold-seconds', type=float, default=30)
parser.add_argument('--cold-artwork', action='store_true')
parser.add_argument('--exit-after-capture', action='store_true', help='Stop only this launched child after its diagnostic report is saved')
parser.add_argument('--series', type=Path, help='Sequential real-main-app capture manifest; UI remains manual')
args = parser.parse_args()
if args.series:
    completed = []
    for item in json.loads(args.series.read_text()):
        command = [sys.executable, str(Path(__file__).resolve()), '--app', item['app'], '--output', item['output'], '--seconds', str(item.get('seconds', 40)), '--exit-after-capture']
        if item.get('cold_artwork'): command.append('--cold-artwork')
        print('SERIES START: ' + item['output'], flush=True)
        result = subprocess.run(command)
        completed.append(dict(item, exit_code=result.returncode))
        args.output.write_text(json.dumps(completed, indent=2))
        if result.returncode: sys.exit(result.returncode)
    sys.exit(0)
output = args.output.resolve()
output.parent.mkdir(parents=True, exist_ok=True)
if args.exit_after_capture and output.exists():
    raise FileExistsError('Use a fresh output path for a bounded capture: ' + str(output))
env = dict(os.environ, SONO_BROWSE_DIAGNOSTICS=str(output), SONO_BROWSE_DIAGNOSTICS_SECONDS=str(args.seconds))
if args.cold_artwork:
    root = output.parent / (output.stem + '-artwork-cache')
    root.mkdir(exist_ok=False)
    env['SONO_ARTWORK_CACHE_ROOT'] = str(root)
finish_signal = output.with_suffix('.finish')
if args.target_center is not None:
    env['SONO_BROWSE_DIAGNOSTICS_FINISH'] = str(finish_signal)
    env['SONO_BROWSE_DIAGNOSTICS_SECONDS'] = '180'
env['SONO_CAROUSEL_PREFETCH_RANGE'] = args.range
env['SONO_CAROUSEL_BACKGROUND_LIMIT'] = args.background_limit
app = args.app.resolve()
binary = app / 'Contents/MacOS/SonoPlayer'
existing = [line for line in subprocess.check_output(['ps', '-axo', 'pid=,comm='], text=True).splitlines() if line.rstrip().endswith('/SonoPlayer')]
if existing:
    raise RuntimeError('Close the existing player normally before starting a main-app comparison: ' + repr(existing))
identity = {'app': str(app), 'binarySHA256': hashlib.sha256(binary.read_bytes()).hexdigest(),
            'range': args.range, 'backgroundLimit': int(args.background_limit), 'coldArtwork': args.cold_artwork,
            'preexistingPlayerProcesses': existing, 'targetCenter': args.target_center, 'holdSeconds': args.hold_seconds,
            'requireNavigation': args.require_navigation, 'launchedAtUnix': time.time()}
with (app/'Contents/Info.plist').open('rb') as plist:
    info = plistlib.load(plist)
    identity['bundleIdentifier'] = info.get('CFBundleIdentifier'); identity['version'] = info.get('CFBundleShortVersionString')
print(f'Production app: {app}', flush=True)
print('Normal account/session restoration and UI; no injected metadata or cover responses.', flush=True)
with output.with_suffix('.log').open('w') as log:
    process = subprocess.Popen([str(binary)], env=env, stdout=log, stderr=subprocess.STDOUT)
    identity['pid'] = process.pid
    output.with_suffix('.identity.json').write_text(json.dumps(identity, indent=2))
    output.with_suffix('.pid').write_text(str(process.pid) + '\n')
    print(f'Production PID: {process.pid}', flush=True)
    if args.exit_after_capture:
        deadline = time.monotonic() + (240 if args.target_center is not None else args.seconds + 90)
        target_since = None
        target_verified = False
        while process.poll() is None and not output.exists() and time.monotonic() < deadline:
            if args.target_center is not None:
                try:
                    state = json.loads(output.with_suffix('.state.json').read_text())
                    matched = state.get('layout') == 'carousel' and int(state.get('center', -1)) == args.target_center and int(state.get('tracks', 0)) == 1376 and (not args.require_navigation or int(state.get('navigationIntent', -1)) == args.target_center)
                except (OSError, ValueError):
                    matched = False
                if matched:
                    target_since = target_since or time.monotonic()
                    if time.monotonic() - target_since >= args.hold_seconds and not target_verified:
                        finish_signal.write_text('Target confirmed for %.1f seconds\n' % args.hold_seconds)
                        target_verified = True
                        print('TARGET HOLD COMPLETE', flush=True)
                else:
                    target_since = None
            time.sleep(0.25)
        captured = output.exists()
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
        if args.target_center is not None and not target_verified:
            raise RuntimeError('Capture lacks the required continuous target hold; retain as invalid')
        if not captured:
            raise RuntimeError('Main-app capture did not finish; retain this run for diagnosis')
    else:
        result = process.wait()
        if result:
            raise subprocess.CalledProcessError(result, [str(binary)])
