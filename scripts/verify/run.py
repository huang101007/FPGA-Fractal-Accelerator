"""D-02 vector generation and strict readback verification (I2, I8.1-I8.2)."""
import argparse
from dataclasses import asdict
import hashlib
import json
from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from python.baseline.fixed_ref import (
    GridConfig, iter_grid, pack_task, pack_result, unpack_task, unpack_result,
)

GRID12 = GridConfig(4, 3, -2097152, -1048576, 1048576, 1048576, 8, 24)
# External, frozen I8.1 answers: used ONLY to verify independently generated data.
EXPECTED = (1, 3, 8, 2, 8, 8, 8, 3, 1, 3, 8, 2)
FILES = ("config.json", "task.hex", "result.hex")


def generate_grid12(output):
    output = Path(output)
    output.mkdir(parents=True, exist_ok=True)
    rows = list(iter_grid(GRID12))
    data = {
        "config.json": json.dumps(asdict(GRID12), indent=2) + "\n",
        "task.hex": "".join(f"{pack_task(i, x, y):020X}\n" for i, x, y, n in rows),
        "result.hex": "".join(f"{pack_result(i, n):012X}\n" for i, x, y, n in rows),
    }
    # Binary writes deliberately keep LF and exact bytes on Windows/Linux.
    for name, content in data.items():
        (output / name).write_bytes(content.encode("ascii"))
    return verify_grid12(output)


def read_hex(path, digits):
    lines = path.read_text(encoding="ascii").splitlines()
    if len(lines) != GRID12.pixels:
        raise ValueError(f"{path.name}: expected=12 observed={len(lines)}")
    for i, line in enumerate(lines):
        if not re.fullmatch(rf"[0-9A-Fa-f]{{{digits}}}", line):
            raise ValueError(f"{path.name}: id={i} expected={digits} hex digits actual={line!r}")
    return [int(line, 16) for line in lines]


def verify_grid12(output):
    output = Path(output)
    actual_config = json.loads((output / "config.json").read_text(encoding="ascii"))
    if (not isinstance(actual_config, dict) or
        any(type(v) is not int for v in actual_config.values()) or
        actual_config != asdict(GRID12)):
        raise ValueError(f"config mismatch: expected={asdict(GRID12)} actual={actual_config}")
    tasks = read_hex(output / "task.hex", 20)
    results = read_hex(output / "result.hex", 12)
    counts = []
    # Check each coordinate independently, without calling the generating coordinate function.
    xs = (-2097152, -1048576, 0, 1048576)
    ys = (-1048576, 0, 1048576)
    for i, (task, result) in enumerate(zip(tasks, results)):
        expected_task = (i, xs[i % 4], ys[i // 4])
        actual_task = unpack_task(task)
        if actual_task != expected_task:
            raise ValueError(f"id={i} Task expected={expected_task} actual={actual_task}")
        expected_result = (i, EXPECTED[i])
        actual_result = unpack_result(result)
        if actual_result != expected_result:
            raise ValueError(f"id={i} Result expected={expected_result} actual={actual_result}")
        counts.append(actual_result[1])
    total = sum(counts)
    weighted = sum((i + 1) * n for i, n in enumerate(counts))
    if (total, weighted) != (55, 358):
        raise ValueError(f"summary expected=(55,358) actual=({total},{weighted})")
    return total, weighted


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="command", required=True)
    v = sub.add_parser("vectors", help="Generate and verify grid12 vectors")
    v.add_argument("--case", choices=("grid12",), required=True)
    v.add_argument("--output", type=Path, default=ROOT / "sim/vectors/grid12")
    v.add_argument("--check", action="store_true", help="Verify existing files without rewriting")
    args = p.parse_args()
    try:
        total, weighted = (verify_grid12(args.output) if args.check
                           else generate_grid12(args.output))
        print(f"T={total} H={weighted}")
        for name in FILES:
            print(f"SHA256 {name} {hashlib.sha256((args.output/name).read_bytes()).hexdigest()}")
        print("PASS suite=vectors case=grid12 seed=N/A expected=12 observed=12 errors=0")
        return 0
    except (OSError, ValueError, OverflowError) as exc:
        print(f"FAIL spec=S1.0-RC1-rev3 suite=vectors case=grid12 seed=N/A {exc}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
