"""Replay system stimuli through the real arbiter, FIFO and BRAM sink."""
import argparse
import csv
from itertools import groupby, zip_longest
from pathlib import Path
import shutil

from scripts.verify.multicore import run
from scripts.verify.run import ROOT
from scripts.verify.sim_runner import inspect_sources, parse_summary


def capture(source, out):
    out.mkdir(parents=True, exist_ok=False)
    shutil.copytree(source / "vectors", out / "vectors")
    files, _ = inspect_sources(ROOT, "system")
    run(out, "rtl", "xvlog", *(p for p in files if p.suffix == ".v"))
    run(out, "bench", "xvlog", "--sv", *(p for p in files if p.suffix == ".sv"),
        ROOT / "sim/testbench/c/collection_trace.sv")
    for n in (1, 2, 4):
        for depth in (2, 64):
            tag = f"n{n}_d{depth}"
            run(out, tag + "_build", "xelab", "collection_trace",
                "-generic_top", f"N={n}", "-generic_top", f"D={depth}", "-s", tag)
            cases = [(tag, ["-testplusarg", "MATRIX", "-testplusarg", "SEED=7"])]
            if (n, depth) == (4, 2):
                cases.extend((f"long_{s}", ["-testplusarg", f"LONG_SEED={s}"])
                             for s in (7, 42, 2026))
            for name, args in cases:
                log = run(out, name, "xsim", tag, "-runall", *args)
                print(name, parse_summary(log, "system"), flush=True)
                (out / "collection.csv").rename(out / (name + ".csv"))


def replay(rows, tasks, results, n, conflicts):
    size = len(results)
    if len(tasks) != size or not size:
        raise ValueError('bad reference length')
    sent = 0
    returned = set()
    writes = []
    pointer = 0
    waiting = [0] * n
    longest = [0] * n
    held = {}
    head = None
    last_cycle = 0
    collisions = simultaneous = inversions = peak = 0
    first_issue = first_push = first_write = max_write = None

    def check(ok, reason):
        if not ok:
            raise ValueError(f"{reason}, expected ptr={pointer} head={head} "
                             f"issued={sent} writes={len(writes)} row={r}")

    for r in rows:
        cycle = int(r["cycle"])
        check(last_cycle < cycle and len(writes) < size, "unexpected event")
        if head is not None or held:
            check(cycle == last_cycle + 1, "missing transfer")
        last_cycle = cycle
        issued_before = sent
        if int(r["issue"]):
            check(sent < size and int(r["task"], 16) == tasks[sent], "task")
            first_issue = first_issue or cycle
            last_issue = cycle
            sent += 1

        # Inspect only valid slices. Lane zero occupies the lowest 48 bits.
        valid = int(r["valid"], 2)
        data = r["data"]
        offered = {}
        for i in range(n):
            if valid & (1 << i):
                start = 12 * (n - 1 - i)
                offered[i] = int(data[start:start+12], 16)
        check(held.items() <= offered.items(), "withdrawn or changed result")
        check(int(r["ptr"]) == pointer and r["locked"] == "0", "arbiter state")
        winner = min(offered, key=lambda i: (i - pointer) % n, default=None)
        grant = 0 if winner is None else 1 << winner
        check(int(r["ready"], 2) == grant and int(r["push"]) == bool(offered), "grant")

        # With the BRAM sink always ready, the previous push must leave now.
        check(int(r["pop"]) == int(r["write"]) == (head is not None), "pop/write")
        if head is not None:
            pixel = head >> 16
            check(int(r["head"], 16) == head, "FIFO order")
            check(int(r["addr"], 16) == pixel and int(r["value"], 16) == (head & 0xffff), "BRAM")
            if writes and pixel < writes[-1]:
                inversions += 1
            writes.append(pixel)
            if pixel == size - 1:
                max_write = len(writes)
            first_write = first_write or cycle
            simultaneous += bool(offered)
            head = None

        if offered:
            head = offered[winner]
            pixel = head >> 16
            check(pixel < issued_before and pixel not in returned, "duplicate or unissued result")
            check(head == results[pixel] == int(r["arb"], 16), "lane/arbiter payload")
            returned.add(pixel)
            first_push = first_push or cycle
            if len(offered) > 1:
                collisions += 1
                conflicts.writerow([r["frame"],cycle,r["valid"],data,pointer,winner,pixel,r["q"]])
            # Count other successful grants while this request remains pending.
            held = {i: word for i, word in offered.items() if i != winner}
            for i in range(n):
                waiting[i] = waiting[i] + 1 if i in held else 0
                longest[i] = max(longest[i], waiting[i])
                check(waiting[i] < n, f"starved lane {i}")
            pointer = (winner + 1) % n

        q = int(r["q"])
        peak = max(peak, q)
        check(q == len(returned) - len(writes) == (head is not None), "occupancy")
        check(int(r["done"]) == (len(writes) == size), "early or missing done")

    if not (sent == len(returned) == len(writes) == size and not held and head is None):
        raise ValueError(f"incomplete frame: {sent=} returned={len(returned)} writes={len(writes)}")
    return dict(pixels=size, cycles=last_cycle, peak=peak, first_latency=first_write-first_issue,
                fifo_latency=first_write-first_push, drain=last_cycle-last_issue,
                conflicts=collisions, simultaneous=simultaneous, descents=inversions,
                max_id_position=max_write, final_id=writes[-1], max_bypasses=" ".join(map(str, longest)))


def analyze(source, out):
    summary = []

    def events(folder, tag):
        log = (folder / (tag + ".log")).read_text(encoding="utf8")
        parse_summary(log, "system")
        return [line for line in log.splitlines() if line.startswith(
            ("START ", "ISSUE ", "CONFLICT ", "PUSH ", "WRITE ", "LANE ", "DONE ", "PASS suite="))]

    for tag in [f"n{n}_d{d}" for n in (1, 2, 4) for d in (2, 64)] + [
            "long_7", "long_42", "long_2026"]:
        long = tag.startswith("long")
        n = 4 if long else int(tag[1])
        # Require exactly the same ordered events and summaries as the original run.
        for line, (expected, actual) in enumerate(zip_longest(events(source, tag), events(out, tag)), 1):
            if expected != actual:
                raise ValueError(f"{tag} event {line}: expected {expected}, got {actual}")
        with (out / (tag + ".csv")).open() as f, (out / (tag + "_conflicts.csv")).open("w", newline="") as c:
            writer = csv.writer(c)
            writer.writerow("frame cycle valid data ptr winner id q_after".split())
            count = 0
            for frame, rows in groupby(csv.DictReader(f), key=lambda r: int(r["frame"])):
                count += 1
                if frame != count:
                    raise ValueError(f"{tag}: missing or repeated frame {count}")
                i = frame - 1
                name = f"s{tag[5:]}_{i}" if long else ("grid12", "17x13")[i % 2]
                mode = i % 2 if long else i // 2
                folder = source / "vectors" / name
                tasks = [int(x, 16) for x in (folder / "task.hex").read_text().splitlines()]
                results = [int(x, 16) for x in (folder / "result.hex").read_text().splitlines()]
                try:
                    stats = replay(rows, tasks, results, n, writer)
                except ValueError as e:
                    raise ValueError(f"{tag} frame={frame} {name}: {e}") from e
                if stats["pixels"] != (12 if name == "grid12" else 221):
                    raise ValueError(f"{tag} frame={frame}: size")
                summary.append(dict(run=tag, frame=frame, case=name, dynamic=mode, **stats))
            if count != (100 if long else 4):
                raise ValueError(f"{tag}: {count} frames")
        if not long and tag.endswith("_d64"):
            if (out / (tag + ".csv")).read_bytes() != (out / f"n{n}_d2.csv").read_bytes():
                raise ValueError(f"N={n}: depth traces differ")

    with (out / "summary.csv").open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=summary[0].keys(), lineterminator="\n")
        writer.writeheader()
        writer.writerows(summary)
    if not any(row["conflicts"] for row in summary) or not any(row["max_id_position"] < row["pixels"] for row in summary):
        raise ValueError("missing contention or early maximum ID")
    for test, rows, expected in (("T5", summary[:24], 2796), ("T6", summary[24:], 66300)):
        total = sum(row["pixels"] for row in rows)
        if total != expected:
            raise ValueError(f"{test}: {total} pixels")
        seed = "N/A" if test == "T5" else "7,42,2026"
        print(f"PASS suite=c case={test} seed={seed} expected={expected} observed={total} errors=0")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path, help="Completed system regression directory")
    parser.add_argument("output", type=Path, help="New local replay directory")
    parser.add_argument("--analyze-only", action="store_true")
    args = parser.parse_args()
    if not args.analyze_only:
        capture(args.source.resolve(), args.output.resolve())
    analyze(args.source, args.output)
