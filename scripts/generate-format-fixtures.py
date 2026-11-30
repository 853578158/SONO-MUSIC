#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Generate original, low-volume codec fixtures. FFmpeg is a test-only tool."""
import argparse
import hashlib
import json
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('ffmpeg', type=Path)
parser.add_argument('output', type=Path)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
formats = [
    ('01-pcm.wav', 'pcm_s16le', []),
    ('02-mp3.mp3', 'libmp3lame', ['-b:a', '128k']),
    ('03-aac.m4a', 'aac', ['-b:a', '128k']),
    ('04-adts.aac', 'aac', ['-f', 'adts']),
    ('05-pcm.aiff', 'pcm_s16be', []),
    ('06-lossless.flac', 'flac', []),
    ('07-vorbis.ogg', 'libvorbis', []),
    ('08-opus.opus', 'libopus', []),
    ('09-opus.webm', 'libopus', []),
]
manifest = {'generator': 'imageio-ffmpeg 0.6.0 / original sine wave, 440 Hz, 3 seconds, volume 0.002',
            'ffmpeg_version': subprocess.check_output([str(args.ffmpeg), '-version'], text=True).splitlines()[0], 'samples': []}
for name, codec, extra in formats:
    target = args.output / name
    if not target.exists():
        subprocess.run([str(args.ffmpeg), '-hide_banner', '-loglevel', 'error', '-n',
                        '-f', 'lavfi', '-i', 'sine=frequency=440:duration=3:sample_rate=48000',
                        '-af', 'volume=0.002', '-c:a', codec] + extra + [str(target)], check=True)
    probe = subprocess.run([str(args.ffmpeg), '-hide_banner', '-v', 'error', '-i', str(target), '-f', 'null', '-'], capture_output=True, text=True, check=True)
    manifest['samples'].append({'file': name, 'codec': codec, 'ffmpeg_decode': 'pass', 'sha256': hashlib.sha256(target.read_bytes()).hexdigest()})
(args.output / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
print(json.dumps(manifest, indent=2))
