"""D-02 vector generation and strict readback verification (I2, I8.1-I8.2)."""
import argparse
import csv
import io
import random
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
    EXTERNAL_SCALE, mandelbrot_fixed,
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


def read_hex(path, digits, count=12):
    lines = path.read_text(encoding="ascii").splitlines()
    if len(lines) != count:
        raise ValueError(f"{path.name}: expected={count} observed={len(lines)}")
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


# D-03: I8.1 independent reference summaries, T1/T2/T3 stimuli.
SPEC = "S1.0 RC1 · collaboration rev3"
GENERATOR = "D03-v1 MT19937 getrandbits32 rejection sampling"
SEEDS = (7, 42, 2026)
POINTS_PER_SEED = 1000
S = EXTERNAL_SCALE
WINDOWS = {
    "overview": (GridConfig(256,192,-2097152,-1179648,12288,12288,128,24),
                 (1660485,41030711017,11235)),
    "boundary": (GridConfig(256,192,-838861,52428,512,512,128,24),
                 (5528621,128911037698,40387)),
    "exterior": (GridConfig(256,192,2359296,-262144,2048,2048,128,24),
                 (49152,1207984128,0)),
}
SHAPES = {
    "1x1": GridConfig(1,1,S,0,0,0,8),
    "1x9": GridConfig(1,9,0,2*S,0,-S//2,8),
    "7x1": GridConfig(7,1,-3*S,0,S,0,8),
    "grid12": GRID12,
    "17x13": GridConfig(17,13,2*S,-3*S//2,-S//4,S//4,16),
    "256x256": GridConfig(256,256,2*S,2*S,0,0,8),
}
DIRECTED = (
    ("zero",0,0,8,8), ("limit",0,0,65535,65535),
    ("equal",-2097152,0,8,8), ("plus2",2097152,0,8,2),
    ("plus1",1048576,0,8,3), ("imag",0,2097152,8,2),
    ("first",3145728,3145728,8,1), ("cap",3145728,0,1,1),
    ("mix",-786432,104857,64,33), ("round",-1457521,20971,64,46),
)


def json_text(value):
    return json.dumps(value, indent=2, ensure_ascii=True) + "\n"


def write_or_check(path, content, check=False):
    """Compare every byte on readback (stable LF, no silent regeneration in check)."""
    path = Path(path)
    expected = content.encode("ascii")
    if not check:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(expected)
    actual = path.read_bytes()
    if actual != expected:
        raise ValueError(f"{path}: byte mismatch")
    return hashlib.sha256(actual).hexdigest()


def frame_vectors(path, config, check=False):
    """Each case is a legal frame; verify IDs, signed coordinates and counts."""
    path = Path(path)
    rows = list(iter_grid(config))
    hashes = {}
    hashes["config.json"] = write_or_check(path/"config.json", json_text(asdict(config)), check)
    hashes["task.hex"] = write_or_check(path/"task.hex",
        "".join(f"{pack_task(i,x,y):020X}\n" for i,x,y,n in rows), check)
    hashes["result.hex"] = write_or_check(path/"result.hex",
        "".join(f"{pack_result(i,n):012X}\n" for i,x,y,n in rows), check)
    decoded_config = json.loads((path/"config.json").read_text(encoding="ascii"))
    if decoded_config != asdict(config) or any(type(v) is not int for v in decoded_config.values()):
        raise ValueError(f"{path}: config readback mismatch")
    tasks = read_hex(path/"task.hex",20,config.pixels)
    results = read_hex(path/"result.hex",12,config.pixels)
    total = weighted = caps = 0
    for i,(task,result,row) in enumerate(zip(tasks,results,rows)):
        # Independent coordinate calculation from I2, not GridConfig.coordinate.
        x = config.x_min + (i % config.width)*config.x_step
        y = config.y_min + (i // config.width)*config.y_step
        if unpack_task(task) != (i,x,y):
            raise ValueError(f"{path}: id={i} Task mismatch")
        rid,n = unpack_result(result)
        if (rid,n) != (i,row[3]) or not 1 <= n <= config.max_iter:
            raise ValueError(f"{path}: id={i} Result mismatch")
        total += n
        weighted += (i+1)*n
        caps += n == config.max_iter
    return {"P":config.pixels,"T":total,"H":weighted,"caps":caps,"sha256":hashes}


def bounded(rng, low, high):
    """A fixed 32-bit rejection sampler (no Python randrange version dependency)."""
    span = high-low+1
    limit = (1<<32) - ((1<<32) % span)
    while True:
        x = rng.getrandbits(32)
        if x < limit:
            return low + x % span


def random_points(seed, count=POINTS_PER_SEED):
    rng = random.Random(seed)
    for index in range(count):
        # Raw signed Q4.20 coordinates in the full legal interval; M varies per frame.
        yield index, bounded(rng,-3*S,3*S), bounded(rng,-3*S,3*S), bounded(rng,1,256)


def csv_text(fields, rows):
    stream = io.StringIO(newline="")
    writer = csv.DictWriter(stream, fieldnames=fields, lineterminator="\n")
    writer.writeheader()
    writer.writerows(rows)
    return stream.getvalue()


def trace_text(x,y,M,pixel_id=0):
    trace = []
    n = mandelbrot_fixed(x,y,M,pixel_id=pixel_id,trace=trace)
    fields = ("id","n","X","Y","A","B","C","Xnext","Ynext","reason")
    return n, csv_text(fields, [asdict(r) for r in trace])


def random_suite(output, seed, check=False, count=POINTS_PER_SEED):
    output = Path(output)
    records = []
    for index,x,y,M in random_points(seed,count):
        case = f"point_{index:04d}"
        config = GridConfig(1,1,x,y,0,0,M,24)
        stats = frame_vectors(output/case,config,check)
        n = stats["T"]
        records.append({"seed":seed,"index":index,"case":case,"pixel_id":0,
                        "cx_raw":x,"cy_raw":y,"M":M,"W":24,"n":n,
                        "task_hex":f"{pack_task(0,x,y):020X}",
                        "result_hex":f"{pack_result(0,n):012X}"})
    fields = ("seed","index","case","pixel_id","cx_raw","cy_raw","M","W","n",
              "task_hex","result_hex")
    sha = write_or_check(output/"points.csv",csv_text(fields,records),check)
    # Reopen a selected actual packet, decode it, then independently rerun with trace.
    sample = next((r for r in records if r["n"] >= 5), records[0])
    path = output/sample["case"]
    pid,x,y = unpack_task(read_hex(path/"task.hex",20,1)[0])
    rid,n = unpack_result(read_hex(path/"result.hex",12,1)[0])
    config = json.loads((path/"config.json").read_text(encoding="ascii"))
    traced_n, trace = trace_text(x,y,config["max_iter"],pid)
    if (rid,n) != (pid,traced_n):
        raise ValueError(f"seed={seed} sample={sample['index']} trace mismatch")
    trace_sha = write_or_check(output/"sample_trace.csv",trace,check)
    return {"seed":seed,"points":count,"points_sha256":sha,
            "sample":sample,"trace_sha256":trace_sha}


def rejection_cases():
    base = asdict(GRID12)
    out = []
    for name,changes,code,field in (
        ("width_zero",{"width":0},3,"width"),
        ("height_zero",{"height":0},3,"height"),
        ("width_4097",{"width":4097},3,"width"),
        ("height_4097",{"height":4097},3,"height"),
        ("pixels_65792",{"width":257,"height":256},3,"pixel count"),
        ("M_zero",{"max_iter":0},4,"max_iter"),
        ("x_endpoint_above",{"width":2,"x_min":3*S,"x_step":1},5,"x endpoint"),
        ("y_endpoint_below",{"height":2,"y_min":-3*S,"y_step":-1},5,"y endpoint"),
    ):
        config = dict(base,**changes)
        try:
            GridConfig(**config)
        except ValueError as exc:
            if not str(exc).startswith(field+" "):
                raise ValueError(f"{name}: wrong rejection: {exc}") from exc
            out.append({"case":name,"config":config,"expected_error":code,
                        "software_result":"REJECT","detail":str(exc)})
        else:
            raise ValueError(f"{name}: illegal config accepted")
    # These are expected protocol responses, NOT executed RTL transactions.
    protocol = [
        {"case":"busy_write","expected_error":1,"expected_bresp":"OKAY","status":"NOT_RUN"},
        {"case":"wrong_command","cmd":3,"expected_error":2,"expected_bresp":"OKAY","status":"NOT_RUN"},
        {"case":"wrong_address","offset":92,"expected_bresp":"SLVERR",
         "expected_error":"unchanged","status":"NOT_RUN"},
    ]
    return {"configuration":out,"protocol":protocol}


def d03_suite(output,check=False):
    output = Path(output)
    manifest = {"spec":SPEC,"generator":GENERATOR,
                "random_replay":"python scripts/verify/run.py vectors --case d03",
                "seeds":list(SEEDS),"points_per_seed":POINTS_PER_SEED,
                "random":[],"directed":{},"shapes":{},"windows":{}}
    for seed in SEEDS:
        result = random_suite(output/"t1"/f"seed_{seed}",seed,check)
        manifest["random"].append(result)
        print(f"PASS T1 seed={seed} points={result['points']} sample={result['sample']['index']}",flush=True)
    for case,x,y,M,expected in DIRECTED:
        stats = frame_vectors(output/"directed"/case,GridConfig(1,1,x,y,0,0,M),check)
        if stats["T"] != expected:
            raise ValueError(f"directed {case}: expected={expected} observed={stats['T']}")
        manifest["directed"][case] = stats
    n,trace = trace_text(-1457521,20971,64,5)
    if n != 46 or f"{pack_task(5,-1457521,20971):020X}" != "00000005E9C28F0051EB":
        raise ValueError("round ID5 example mismatch")
    manifest["round_packet_example"] = {
        "not_a_frame":True,"task_hex":"00000005E9C28F0051EB",
        "result_hex":f"{pack_result(5,n):012X}",
        "trace_sha256":write_or_check(output/"round_id5_trace.csv",trace,check),
    }
    for case,config in SHAPES.items():
        stats = frame_vectors(output/"t2"/case,config,check)
        if case == "grid12" and (stats["T"],stats["H"]) != (55,358):
            raise ValueError("grid12 regression")
        manifest["shapes"][case] = {"config":asdict(config),**stats,
            "last_id":config.pixels-1,"last_bram_byte_offset":4*(config.pixels-1)}
        print(f"PASS T2 case={case} P={stats['P']}",flush=True)
    rejection = rejection_cases()
    manifest["t3"] = rejection
    write_or_check(output/"t3_rejections.json",json_text(rejection),check)
    print("PASS T3 software configuration rejections=8; protocol NOT_RUN=3",flush=True)
    for case,(config,expected) in WINDOWS.items():
        stats = frame_vectors(output/"windows"/case,config,check)
        actual = (stats["T"],stats["H"],stats["caps"])
        if actual != expected:
            raise ValueError(f"{case}: expected={expected} observed={actual}")
        manifest["windows"][case] = {"config":asdict(config),**stats}
        print(f"PASS window={case} P={stats['P']} T={stats['T']} H={stats['H']} caps={stats['caps']}",flush=True)
    write_or_check(output/"manifest.json",json_text(manifest),check)
    print("PASS suite=vectors case=d03 seed=7,42,2026 expected=3000 observed=3000 errors=0",flush=True)
    print(f"Output: {output.resolve()}",flush=True)
    return manifest


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="command", required=True)
    v = sub.add_parser("vectors", help="Generate and verify grid12 vectors")
    v.add_argument("--case", choices=("grid12","d03",*WINDOWS), required=True)
    v.add_argument("--output", type=Path, default=None)
    v.add_argument("--check", action="store_true", help="Verify existing files without rewriting")
    sim = sub.add_parser("sim", help="Compile and run XSim suites")
    sim.add_argument("--suite", choices=("a","b","c","system"), required=True)
    sim.add_argument("--seed", type=int, choices=(7,42,2026), required=True)
    sim.add_argument("--long", action="store_true")
    sim.add_argument("--output", type=Path, default=None)
    sim.add_argument("--timeout", type=int, default=120)
    args = p.parse_args()
    if args.command == "sim":
        from scripts.verify.sim_runner import cli
        if args.timeout <= 0:
            p.error("--timeout must be positive")
        return cli(args,ROOT)
    try:
        if args.case != "grid12":
            base = ROOT.parent / (ROOT.name + "-D03-vectors")
            output = args.output or (base if args.case == "d03" else base/"windows"/args.case)
            if args.case == "d03":
                d03_suite(output,args.check)
            else:
                config,expected = WINDOWS[args.case]
                stats = frame_vectors(output,config,args.check)
                actual = (stats["T"],stats["H"],stats["caps"])
                if actual != expected:
                    raise ValueError(f"expected={expected} observed={actual}")
                print(f"PASS window={args.case} P={stats['P']} T={stats['T']} H={stats['H']} caps={stats['caps']}")
            return 0
        args.output = args.output or ROOT / "sim/vectors/grid12"
        total, weighted = (verify_grid12(args.output) if args.check
                           else generate_grid12(args.output))
        print(f"T={total} H={weighted}")
        for name in FILES:
            print(f"SHA256 {name} {hashlib.sha256((args.output/name).read_bytes()).hexdigest()}")
        print("PASS suite=vectors case=grid12 seed=N/A expected=12 observed=12 errors=0")
        return 0
    except (OSError, ValueError, OverflowError) as exc:
        print(f"FAIL spec=S1.0-RC1-rev3 suite=vectors case={args.case} seed=N/A {exc}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
