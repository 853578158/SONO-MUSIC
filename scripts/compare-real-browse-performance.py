#!/usr/bin/env python3
"""Compare real-cover runs; callback/CPU timings are never reported as GPU FPS."""
import argparse
import json
import statistics
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('before', type=Path)
parser.add_argument('after', type=Path)
parser.add_argument('--output', type=Path, required=True)
args = parser.parse_args()

def summarize(path):
    runs = json.loads(path.read_text())['runs']
    metrics = {}
    for name in sorted({k for run in runs for k in run['metrics']}):
        values = [r['metrics'][name] for r in runs if name in r['metrics']]
        metrics[name] = {k: statistics.median(v[k] for v in values) for k in ['p50Ms', 'p95Ms', 'p99Ms']}
        metrics[name].update(samples=sum(v['samples'] for v in values), maxMs=max(v['maxMs'] for v in values), p95RangeMs=[min(v['p95Ms'] for v in values), max(v['p95Ms'] for v in values)])
    return dict(rounds=len(runs), valid=all(r['metadata']['firstScreenCompleted'] == 'true' and r['metadata'].get('firstScreenOpaque') == 'true' and r['metadata']['pendingAtDeadline'] == '0' and r['counts'].get('artwork.failed', 0) == 0 and r['counts'].get('replay.missing', 0) == 0 and (r['metadata'].get('scenario') != 'real-covers-replay' or r['counts'].get('replay.hit', 0) > 0) for r in runs), frameBudgetMs=runs[0]['frameBudgetMs'], metrics=metrics,
                cpuSeconds=[r['cpuSeconds'] for r in runs], cumulativeProcessPeakRSSMiB=[r['peakRSSMiBProcessSoFar'] for r in runs],
                counts={k: [r['counts'].get(k, 0) for r in runs] for k in sorted({k for r in runs for k in r['counts']})})

result = dict(before=summarize(args.before), after=summarize(args.after), boundary='Medians of five per-run quantiles, not pooled quantiles. Real cover bitmaps with fixed replay latency, fresh per-round stores. CPU spans and callback intervals only; not GPU presentation. Complete metadata is loaded from a saved page, not fetched online. RSS is the cumulative per-process peak.')
raw_runs = {side: json.loads(path.read_text())['runs'] for side, path in [('before', args.before), ('after', args.after)]}
result['comparable'] = (
    all(len(runs) >= 5 for runs in raw_runs.values())
    and max(r['frameBudgetMs'] for runs in raw_runs.values() for r in runs)
        - min(r['frameBudgetMs'] for runs in raw_runs.values() for r in runs) < 0.01
    and all(r['metrics'].get('input.wallFrame', {}).get('samples', 0) >= 30
            for runs in raw_runs.values() for r in runs)
)
args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
for name in ['cold.firstRealCover', 'cold.firstScreenRealCovers', 'cold.firstScreenOpaqueLayers', 'input.realCoverWallEvent', 'input.wallFrame', 'scene.render']:
    print(name, {side: result[side]['metrics'].get(name) for side in ['before', 'after']})
print('valid', {side: result[side]['valid'] for side in ['before', 'after']})
if not all(result[side]['valid'] for side in ['before', 'after']):
    raise SystemExit('Incomplete covers or replay misses: do not use this run as performance acceptance.')
if not result['comparable']:
    raise SystemExit('Require five rounds per side, matching refresh budgets and sustained wall-frame samples before comparing performance.')
