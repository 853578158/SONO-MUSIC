#!/usr/bin/env python3
"""Summarize full-quality settling after actual main-app mouse drags.

250 ms viewport observations bound the measurement precision. This report does
not certify visual smoothness, GPU presentation, or a performance target.
"""
import argparse
import json
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--input', type=Path, required=True)
parser.add_argument('--output', type=Path, required=True)
args = parser.parse_args()
data = json.loads(args.input.read_text())
events = data.get('events', [])
rows = []
for index, event in enumerate(events):
    if event['event'] != 'input.wallDragEnded':
        continue
    samples = [event]
    interrupted = False
    for following in events[index + 1:]:
        if following['event'] == 'input.wallDragStarted':
            interrupted = True
            break
        if following['event'] == 'viewport.sample':
            if following.get('layout') != 'wall' or any(following.get(k) != event.get(k) for k in ('cameraX', 'cameraY', 'sceneGeneration')):
                interrupted = True
                break
            samples.append(following)
    def complete(sample):
        return (int(sample.get('visible', 0)) > 0
                and sample.get('complete') == sample.get('visible')
                and int(sample.get('failed', 0)) == 0
                and float(sample.get('opaqueAreaFraction', 0)) >= 0.999999)
    ready = next((sample for sample in samples if complete(sample)), None)
    x, y = float(event['cameraX']), float(event['cameraY'])
    left, right = abs(x - float(event['maxX'])) < 1, abs(x - float(event['minX'])) < 1
    top, bottom = abs(y - float(event['maxY'])) < 1, abs(y - float(event['minY'])) < 1
    corner = (('left' if left else 'right') + ('Top' if top else 'Bottom')) if (left or right) and (top or bottom) else None
    rows.append({'endedMs': float(event['elapsedMs']), 'camera': [x, y], 'corner': corner,
                 'fullQualityAndOpaqueMsAfterRelease': float(ready['elapsedMs']) - float(event['elapsedMs']) if ready else None,
                 'status': 'ready' if ready else 'interrupted' if interrupted else 'incomplete-at-capture-end',
                 'visible': event['visible'], 'completeAtRelease': event['complete'],
                 'failedAtRelease': event['failed']})
result = {'input': str(args.input), 'drags': rows,
          'boundary': 'Main-app normal input only. Settling resolution about 250 ms; zero means ready at release. No automatic pass threshold; no GPU or visual acceptance claim.'}
args.output.parent.mkdir(parents=True, exist_ok=True)
args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
print(json.dumps(result, ensure_ascii=False))
