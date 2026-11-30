#!/usr/bin/env python3
"""Summarize real main-app captures without treating callbacks as GPU frames."""
import argparse
import json
import statistics
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--input', type=Path, required=True)
parser.add_argument('--output', type=Path, required=True)
parser.add_argument('--exclude', action='append', default=[])
args = parser.parse_args()
rows = []
for path in sorted(args.input.glob('cold-*.json')):
    if path.name.endswith('.state.json') or path.name in args.exclude:
        continue
    data = json.loads(path.read_text())
    events = data.get('events', [])
    times = {e['event']: float(e['elapsedMs']) for e in events
             if e['event'] in ('account.restored', 'scene.firstViewportOpaque')}
    states = [e for e in events if e['event'] == 'viewport.sample' and 'cameraX' in e]
    visits = []
    for state in states:
        x, y = float(state['cameraX']), float(state['cameraY'])
        left, right = abs(x - float(state['maxX'])) < 1, abs(x - float(state['minX'])) < 1
        top, bottom = abs(y - float(state['maxY'])) < 1, abs(y - float(state['minY'])) < 1
        corner = ('left' if left else 'right') + ('Top' if top else 'Bottom') if (left or right) and (top or bottom) else None
        if corner and (not visits or visits[-1]['corner'] != corner):
            visits.append({'corner': corner, 'elapsedMs': float(state['elapsedMs']),
                           'missingAreaFraction': float(state['missingAreaFraction']),
                           'opaqueAreaFraction': float(state['opaqueAreaFraction'])})
    metrics = data.get('metrics', {})
    frame = metrics.get('input.wallFrame', {})
    complete = all(k in times for k in ('account.restored', 'scene.firstViewportOpaque'))
    rows.append({'file': path.name, 'accountToOpaqueMs': times['scene.firstViewportOpaque'] - times['account.restored'] if complete else None,
                 'firstScreenComplete': complete, 'cornerVisits': visits,
                 'allFourCornersSeen': len({v['corner'] for v in visits}) == 4,
                 'wallFrameP95Ms': frame.get('p95Ms'), 'wallFrameMaxMs': frame.get('maxMs'),
                 'wallFrameSamples': frame.get('samples'),
                 'coverFailures': data.get('counts', {}).get('artwork.failed', 0),
                 'directionalPlanningP95Ms': metrics.get('artwork.directionalPlanning', {}).get('p95Ms')})
result = {'rounds': rows, 'median': {},
          'boundary': 'Normal main application and real CDN. Each run has its own network conditions. CPU spans and observed camera bounds do not prove GPU presentation, physical gesture fluidity, visual quality, or a completed paired acceptance protocol.'}
for key in ('accountToOpaqueMs', 'wallFrameP95Ms'):
    values = [r[key] for r in rows if r[key] is not None]
    if values:
        result['median'][key] = statistics.median(values)
args.output.parent.mkdir(parents=True, exist_ok=True)
args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
print(json.dumps({'rounds': len(rows), 'median': result['median'],
                  'allFourCornersSeen': all(r['allFourCornersSeen'] for r in rows)}, ensure_ascii=False))
