#!/usr/bin/env python3
"""Read-only macOS process-tree sampler; RSS sums include shared pages.

Example: python3 scripts/sample-performance.py --process native=123 \
  --process electron=456 --seconds 30 --output /absolute/path/result.json
No application data, arguments, credentials or unrelated processes are saved.
"""
import argparse
import json
import statistics
import subprocess
import time
from pathlib import Path


def cpu_seconds(value):
    parts = value.split(":")
    return sum(float(part) * 60 ** index for index, part in enumerate(reversed(parts)))


def snapshot():
    output = subprocess.check_output(["ps", "-axo", "pid=,ppid=,rss=,time="], text=True)
    return {int(pid): (int(parent), int(rss), cpu_seconds(cpu))
            for pid, parent, rss, cpu in (line.split() for line in output.splitlines())}


def tree(table, root):
    selected = {root} if root in table else set()
    while True:
        children = {pid for pid, item in table.items() if item[0] in selected}
        updated = selected | children
        if updated == selected:
            return selected
        selected = updated


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--process", action="append", required=True, help="label=PID")
    parser.add_argument("--seconds", type=int, default=30)
    parser.add_argument("--interval", type=float, default=1.0, choices=[0.1, 0.25, 0.5, 1.0], help="Sampling interval in seconds; footprint probes add observer cost")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--memory-probe", type=Path, help="Compiled scripts/process-memory.swift; records physical footprint separately from RSS")
    args = parser.parse_args()
    if args.seconds < 1:
        parser.error("--seconds must be positive")
    processes = {label: int(pid) for label, pid in (value.split("=", 1) for value in args.process)}
    rows = {label: [] for label in processes}
    start = time.monotonic()
    for index in range(round(args.seconds / args.interval) + 1):
        if index:
            time.sleep(max(0, start + index * args.interval - time.monotonic()))
        table = snapshot()
        for label, root in processes.items():
            selected = tree(table, root)
            if not selected:
                raise RuntimeError("Measured process exited: " + label)
            footprints = []
            root_lifetime_peak = None
            root_disk = {}
            if args.memory_probe:
                for pid in sorted(selected):
                    probe = json.loads(subprocess.check_output([str(args.memory_probe.resolve()), str(pid)], text=True))
                    footprints.append(probe["physicalFootprintBytes"])
                    if pid == root:
                        if "diskReadBytes" in probe and "diskWrittenBytes" in probe:
                            root_disk = {"rootDiskReadBytes": probe["diskReadBytes"],
                                         "rootDiskWrittenBytes": probe["diskWrittenBytes"]}
                        root_lifetime_peak = probe.get("lifetimePeakPhysicalFootprintBytes")
            rows[label].append({"rootLifetimePeakPhysicalFootprintMiB": root_lifetime_peak / (1024 * 1024) if root_lifetime_peak is not None else None, "physicalFootprintMiB": sum(footprints) / (1024 * 1024) if footprints else None, "seconds": time.monotonic() - start, "pids": sorted(selected),
                                "rssMiB": sum(table[pid][1] for pid in selected) / 1024,
                                **root_disk, "rootCPUSeconds": table[root][2],
                                "cpuSeconds": sum(table[pid][2] for pid in selected)})
    result = {"metric": "process-tree RSS sum (shared pages counted); CPU from cumulative process time; 100% is one core",
              "samples": rows, "summary": {}}
    for label, samples in rows.items():
        first, last = samples[0], samples[-1]
        result["summary"][label] = {
            "meanRSSMiB": statistics.mean(row["rssMiB"] for row in samples),
            "peakRSSMiB": max(row["rssMiB"] for row in samples),
            "rssChangeMiB": last["rssMiB"] - first["rssMiB"],
            "meanCPUPercent": 100 * (last["cpuSeconds"] - first["cpuSeconds"]) / (last["seconds"] - first["seconds"])}
        root_cpu = [
            100 * (current["rootCPUSeconds"] - previous["rootCPUSeconds"])
            / (current["seconds"] - previous["seconds"])
            for previous, current in zip(samples, samples[1:])
        ]
        result["summary"][label]["peakRootCPUPercent"] = max(root_cpu)
        result["summary"][label]["rootCPUIntervalsAtOrAbove25"] = sum(value >= 25 for value in root_cpu)
        footprints = [row["physicalFootprintMiB"] for row in samples if row["physicalFootprintMiB"] is not None]
        if footprints:
            result["summary"][label]["meanPhysicalFootprintMiB"] = statistics.mean(footprints)
            result["summary"][label]["peakPhysicalFootprintMiB"] = max(footprints)
        lifetime_peaks = [row["rootLifetimePeakPhysicalFootprintMiB"] for row in samples if row["rootLifetimePeakPhysicalFootprintMiB"] is not None]
        if lifetime_peaks:
            result["summary"][label]["rootLifetimePeakPhysicalFootprintMiB"] = max(lifetime_peaks)
    result["memoryBoundary"] = "Physical footprint and RSS overlap; process sums may count shared resources. Discrete samples do not establish transient allocation peaks; frequent footprint subprocess probes add observer cost. Root lifetime high-water mark includes activity before the capture and is not an interval peak."
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result["summary"], indent=2))


if __name__ == "__main__":
    main()
