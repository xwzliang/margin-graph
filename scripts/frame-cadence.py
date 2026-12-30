#!/usr/bin/env python3
"""Summarize raw display-link callbacks. This does not measure GPU presents."""

import argparse
import csv
import math
from pathlib import Path
from statistics import median


def summarize(path):
    with path.open(newline="") as stream:
        samples = list(csv.DictReader(stream))
    if len(samples) < 2:
        raise ValueError(f"{path}: need at least two callbacks")
    elapsed = [float(row["elapsed_s"]) for row in samples]
    gaps = [(b - a) * 1000 for a, b in zip(elapsed, elapsed[1:])]
    periods = [(float(row["target_s"]) - float(row["timestamp_s"])) * 1000
               for row in samples]
    work = [float(row["work_s"]) * 1000 for row in samples]
    if any(not math.isfinite(v) or v <= 0 for v in gaps + periods):
        raise ValueError(f"{path}: invalid timing or non-monotonic callback")
    if any(not math.isfinite(v) or v < 0 for v in work):
        raise ValueError(f"{path}: invalid step duration")

    def percentile(values, p):
        return sorted(values)[math.ceil(p * len(values)) - 1]

    # Report absolute gaps too. A variable-refresh display can change its
    # requested cadence during the run. Never assume a fixed 60 Hz budget.
    return [str(path), len(gaps), 1000 * len(gaps) / sum(gaps), median(periods),
            median(gaps), percentile(gaps, .95), percentile(gaps, .99), max(gaps),
            sum(g > 1.5 * p for g, p in zip(gaps, periods)),
            sum(g > 50 for g in gaps), percentile(work, .95)]


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args()
    print("file\tintervals\tcallback_Hz\tbudget_ms\tp50_ms\tp95_ms\tp99_ms\tmax_ms"
          "\t>1.5x_budget\t>50ms\tstep_p95_ms")
    for file in args.files:
        print(*(f"{v:.2f}" if isinstance(v, float) else v for v in summarize(file)), sep="\t")
