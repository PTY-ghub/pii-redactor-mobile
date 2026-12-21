#!/usr/bin/env python3
"""Enforce minimum line coverage threshold on LCOV report for specified prefix."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path


def parse_lcov(path: Path, include_prefix: str) -> tuple[int, int]:
    norm_prefix = include_prefix.replace("\\", "/")
    in_scope = False
    lines_found = 0
    lines_hit = 0

    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line.startswith("SF:"):
            sf = line[3:].replace("\\", "/")
            in_scope = (norm_prefix in sf)
        elif line == "end_of_record":
            in_scope = False
        elif in_scope and line.startswith("DA:"):
            parts = line[3:].split(",")
            if len(parts) >= 2:
                lines_found += 1
                if int(parts[1]) > 0:
                    lines_hit += 1

    return lines_hit, lines_found


def main() -> int:
    parser = argparse.ArgumentParser(description="Check LCOV line coverage threshold.")
    parser.add_argument("lcov_file", type=Path)
    parser.add_argument("--include", default="lib/core/", help="Path prefix to include")
    parser.add_argument("--min-line-rate", type=float, default=0.85)
    args = parser.parse_args()

    if not args.lcov_file.is_file():
        print(f"ERROR: LCOV file not found: {args.lcov_file}", file=sys.stderr)
        return 2

    hit, total = parse_lcov(args.lcov_file, args.include)
    rate = (hit / total) if total > 0 else 0.0
    print(
        f"Coverage [{args.include}]: {hit}/{total} lines = {rate * 100:.2f}% "
        f"(threshold >= {args.min_line_rate * 100:.1f}%)"
    )
    if rate < args.min_line_rate:
        print("FAIL: Coverage below threshold.", file=sys.stderr)
        return 1
    print("PASS: Coverage threshold satisfied.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
