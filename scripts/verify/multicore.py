"""Run from the repository root with python -m scripts.verify.multicore static."""
import argparse
from pathlib import Path
import random
import shutil
import subprocess

from scripts.verify.run import ROOT, SHAPES, GridConfig, frame_vectors
from scripts.verify.sim_runner import execute, inspect_sources, parse_summary, tool_command


def run(directory, name, tool, *args):
    argv = tool_command(shutil.which(tool) or tool) + list(map(str, args))
    # Quote generic assignments too, since cmd splits unquoted '=' in batch files.
    if argv[0] == "cmd.exe":
        argv = " ".join(f'"{a}"' if "=" in a else subprocess.list2cmdline([a]) for a in argv)
    code, log, timeout = execute(argv, directory, 600)
    path = directory / (name + ".log")
    path.write_text(f"{argv}\n{log}", encoding="utf8")
    if code or timeout or "ERROR:" in log:
        raise RuntimeError(f"{path}\n{log[-1500:]}")
    return log


def long_vectors(vectors, schedule_dir):
    for seed in (7, 42, 2026):
        rng = random.Random(seed)
        limits = list(range(1, 65)) + [rng.randint(1, 64) for _ in range(36)]
        rng.shuffle(limits)
        with (schedule_dir / f"{seed}.hex").open("w", encoding="ascii") as f:
            for i, limit in enumerate(limits):
                x = rng.randint(-2097152, 1048576)
                y = rng.randint(-1572864, 524288)
                print(f"{x & 0xffffff:06x}{y & 0xffffff:06x}{limit:04x}", file=f)
                config = GridConfig(17, 13, x, y, 65536, 65536, limit)
                frame_vectors(vectors / f"s{seed}_{i}", config)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("stage", choices=["static", "matrix", "system"])
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    out = (args.output or ROOT / "evidence.sim" / args.stage).resolve()
    out.mkdir(parents=True, exist_ok=False)
    system = args.stage == "system"
    vectors = out / "vectors"
    if not system:
        vectors /= "t2"
    frame_vectors(vectors / "grid12", SHAPES["grid12"])
    if args.stage == "static":
        # Other lanes finish before ID N can issue.
        frame_vectors(vectors / "hold", GridConfig(5, 1, 0, 0, 786432, 0, 64))

    if args.stage == "matrix":
        for name, config in SHAPES.items():
            if name != "grid12":
                frame_vectors(vectors / name, config)
        long_vectors(vectors, vectors.parent)

    if system:
        frame_vectors(vectors / "17x13", SHAPES["17x13"])
        long_vectors(vectors, vectors)

    suite = "system" if system else "a"
    sources, _ = inspect_sources(ROOT, suite)
    top = "tb_mb_system" if system else "tb_mb_top"
    rtl = [p for p in sources if p.suffix == ".v"]
    tb = [p for p in sources if p.stem in (top, "scoreboard")]
    run(out, "rtl", "xvlog", *rtl)
    run(out, "bench", "xvlog", "--sv", *tb)
    depths = (64,) if args.stage == "static" else (2, 64)
    for n in (1, 2, 4):
        for depth in depths:
            tag = f"n{n}_d{depth}"
            run(out, tag + "_build", "xelab", top, "-generic_top", f"N={n}",
                "-generic_top", f"D={depth}", "-s", tag)
            cases = [(tag, "MATRIX" if system else args.stage.upper())]
            if n == 4 and depth == 2:
                cases.extend((f"long_{s}", f"LONG_SEED={s}") for s in (7, 42, 2026))
            for name, case in cases:
                options = ["-testplusarg", case]
                if not system:
                    options.extend(["-testplusarg", "VECTORS=vectors"])
                elif case == "MATRIX":
                    options.extend(["-testplusarg", "SEED=7"])
                log = run(out, name, "xsim", tag, "-runall", *options)
                if not system:
                    (out / "events.csv").rename(out / (name + ".csv"))
                print(name, parse_summary(log, suite), flush=True)


if __name__ == "__main__":
    main()
