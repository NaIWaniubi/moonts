#!/usr/bin/env python3
"""Cross-check MoonTS PromQL against promtool-validated expectations."""
from __future__ import annotations

import argparse
import json
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def run(command: list[str]) -> str:
    try:
        result = subprocess.run(command, check=True, text=True, capture_output=True)
    except subprocess.CalledProcessError as error:
        raise SystemExit(
            "command failed: " + " ".join(command)
            + "\nstdout:\n" + (error.stdout or "")
            + "\nstderr:\n" + (error.stderr or "")
        )
    return result.stdout


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--bin", default=str(ROOT / "_build/native/release/build/cmd/main/main.exe"))
    parser.add_argument("--promtool", default="")
    parser.add_argument("--out", default=str(ROOT / "submission/evidence/promql-crosscheck.json"))
    args = parser.parse_args()

    binary = Path(args.bin)
    if not binary.exists():
        raise SystemExit(f"missing MoonTS binary: {binary}")

    promtool_result = "not run"
    if args.promtool:
        promtool = Path(args.promtool)
        if not promtool.exists():
            raise SystemExit(f"missing promtool: {promtool}")
        output = run([str(promtool), "test", "rules", str(ROOT / "fixtures/promql_rules.test.yml")])
        promtool_result = output.strip()

    with tempfile.TemporaryDirectory(prefix="moonts-crosscheck-") as temporary:
        db = str(Path(temporary) / "db")
        for host in ("a", "b"):
            for second in range(11):
                run([
                    str(binary), "insert", "--db", db, "cpu", str(second * 1000),
                    str(second * 10), f"host={host}", "job=api",
                ])

        cases = [
            ("rate(cpu[5s])", 10000, [({"job": "api", "host": "a"}, 10.0), ({"job": "api", "host": "b"}, 10.0)]),
            ("sum by (job) (rate(cpu[5s]))", 10000, [({"job": "api"}, 20.0)]),
            ("topk(1, cpu)", 10000, [({"job": "api", "host": "a"}, 100.0)]),
            ("avg_over_time(cpu[5s])", 10000, [({"job": "api", "host": "a"}, 80.0), ({"job": "api", "host": "b"}, 80.0)]),
        ]
        evidence = []
        for expression, eval_ms, expected in cases:
            actual = json.loads(run([str(binary), "promql", "--db", db, expression, "--eval", str(eval_ms)]))
            actual_points = []
            for series in actual["series"]:
                labels = series["labels"]
                value = series["samples"][0]["value"]
                actual_points.append((labels, float(value)))
            expected_sorted = sorted(expected, key=lambda item: json.dumps(item[0], sort_keys=True))
            actual_sorted = sorted(actual_points, key=lambda item: json.dumps(item[0], sort_keys=True))
            if len(actual_sorted) != len(expected_sorted):
                raise SystemExit(f"{expression}: expected {len(expected_sorted)} series, got {len(actual_sorted)}")
            for (actual_labels, actual_value), (expected_labels, expected_value) in zip(actual_sorted, expected_sorted):
                if actual_labels != expected_labels:
                    raise SystemExit(f"{expression}: labels {actual_labels} != {expected_labels}")
                if abs(actual_value - expected_value) > 1e-9:
                    raise SystemExit(f"{expression}: value {actual_value} != {expected_value}")
            evidence.append({"expr": expression, "eval_ms": eval_ms, "expected": expected_sorted, "actual": actual_sorted, "passed": True})

    report = {"promtool": promtool_result, "cases": evidence, "passed": True}
    output = Path(args.out)
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2), encoding="utf-8")
    print(json.dumps(report, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
