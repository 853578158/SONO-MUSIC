#!/usr/bin/env python3
"""Compare five-round browse probes without treating callback timing as GPU FPS."""
import argparse
import json
import statistics
from pathlib import Path


def summarize(path):
    report = json.loads(path.read_text())
    result = {}
    for scenario in dict.fromkeys(run["metadata"]["scenario"] for run in report["runs"]):
        runs = [run for run in report["runs"] if run["metadata"]["scenario"] == scenario]
        metrics = {}
        for name in sorted({name for run in runs for name in run["metrics"]}):
            values = [run["metrics"][name] for run in runs if name in run["metrics"]]
            metrics[name] = {
                "runs": len(values),
                "samples": sum(value["samples"] for value in values),
                "p50MedianMs": statistics.median(value["p50Ms"] for value in values),
                "p95MedianMs": statistics.median(value["p95Ms"] for value in values),
                "p95RangeMs": [min(value["p95Ms"] for value in values), max(value["p95Ms"] for value in values)],
                "p99MedianMs": statistics.median(value["p99Ms"] for value in values),
                "maxMs": max(value["maxMs"] for value in values),
                "over1Budget": sum(value["over1Budget"] for value in values),
                "over2Budgets": sum(value["over2Budgets"] for value in values),
                "over3Budgets": sum(value["over3Budgets"] for value in values),
            }
        result[scenario] = {
            "runs": len(runs), "frameBudgetMs": runs[0]["frameBudgetMs"],
            "phaseSeconds": [run["seconds"] for run in runs],
            "metrics": metrics,
            "counts": {name: [run["counts"].get(name, 0) for run in runs]
                       for name in sorted({name for run in runs for name in run["counts"]})},
        }
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    result = {
        "boundary": "Medians of per-run quantiles, not pooled quantiles; CPU spans and display callbacks, not GPU completion/presentation. Exact budget exceedances include scheduling jitter. Each phase includes intentional waits. Historical wall-cold is a layout entry phase, not five independent cold loads; use cold-isolated.json for cold covers.",
        "before": summarize(args.before), "after": summarize(args.after),
    }
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    for scenario, name in [("wall-hot-pan", "input.panAndConfigure"), ("carousel-scroll", "input.carouselEvent"),
                           ("selection", "scene.render"), ("layout-interrupt", "display.callbackInterval"), ("resize", "display.callbackInterval")]:
        a, b = (result[side][scenario]["metrics"][name] for side in ("before", "after"))
        print(f"{scenario} {name}: P95 median {a['p95MedianMs']:.3f} -> {b['p95MedianMs']:.3f} ms; max {a['maxMs']:.3f} -> {b['maxMs']:.3f} ms")


if __name__ == "__main__":
    main()
