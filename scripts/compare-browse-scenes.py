"""Compare paired production-scene captures; this does not compare pixels or timing."""

import argparse
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("reference", type=Path)
parser.add_argument("native", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
reference = json.loads(args.reference.read_text())
native = json.loads(args.native.read_text())
assert reference["commit"] == native["commit"] == "a0ebccce1a5e5cc2ad6ecb40d1628975e4a6377d"
assert [s["name"] for s in reference["states"]] == [s["name"] for s in native["states"]]
results = []
for expected, actual in zip(reference["states"], native["states"]):
    width, height = expected["viewport"]

    def visible(frames):
        return {key: rect for key, rect in frames.items()
                if rect[0] < width and rect[1] < height
                and rect[0] + rect[2] > 0 and rect[1] + rect[3] > 0}

    a, b = visible(expected["frames"]), visible(actual["frames"])
    assert a.keys() == b.keys(), (expected["name"], a.keys() ^ b.keys())
    error = max((abs(x - y) for key in a for x, y in zip(a[key], b[key])), default=0)
    selection = actual["expanded"].removeprefix("netease/") or None
    assert selection == expected["expanded"], (expected["name"], selection, expected["expanded"])
    assert error <= 1, (expected["name"], error)
    results.append({"name": expected["name"], "visibleCompared": len(a), "maxRectError": error,
                    "referenceSelection": expected["expanded"], "nativeSelection": actual["expanded"]})
args.output.write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
print(f"PASS: {len(results)} paired scene states; maximum rectangle error {max(r['maxRectError'] for r in results):.9f}pt")
