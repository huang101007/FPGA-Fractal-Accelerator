"""D-01 tests: I8.1 expected answers are independent specification values."""
import unittest

from python.baseline.fixed_ref import EXTERNAL_SCALE, mandelbrot_fixed

# name, cx_raw, cy_raw, max_iter, expected iteration count -- I8.1
CASES = (
    ("zero", 0, 0, 8, 8),
    ("limit", 0, 0, 65535, 65535),
    ("equal", -2097152, 0, 8, 8),
    ("plus2", 2097152, 0, 8, 2),
    ("plus1", 1048576, 0, 8, 3),
    ("imag", 0, 2097152, 8, 2),
    ("first", 3145728, 3145728, 8, 1),
    ("cap", 3145728, 0, 1, 1),
    ("mix", -786432, 104857, 64, 33),
    ("round", -1457521, 20971, 64, 46),
)


class FixedReferenceTests(unittest.TestCase):
    def test_i8_1_ten_points(self):
        for name, cx, cy, M, expected in CASES:
            with self.subTest(case=name):
                self.assertEqual(mandelbrot_fixed(cx, cy, M), expected)

    def test_plus1_trace(self):
        S = EXTERNAL_SCALE
        rows = []
        self.assertEqual(mandelbrot_fixed(S, 0, 8, trace=rows), 3)
        self.assertEqual([(r.n, r.X, r.Y, r.reason) for r in rows],
                         [(0, 0, 0, "update"), (1, S, 0, "update"),
                          (2, 2*S, 0, "update"), (3, 5*S, 0, "escape")])
        self.assertEqual((rows[2].A, rows[2].B, rows[2].C), (4*S*S, 0, 0))
        self.assertEqual((rows[2].Xnext, rows[2].Ynext), (5*S, 0))
        self.assertIsNone(rows[-1].Xnext)

    def test_round_negative_floor_trace(self):
        rows = []
        self.assertEqual(mandelbrot_fixed(-1457521, 20971, 64,
                                          pixel_id=5, trace=rows), 46)
        # Manually derived products from old n=1 state; negative floor matters.
        self.assertEqual((rows[1].X, rows[1].Y), (-1457521, 20971))
        self.assertEqual((rows[1].A, rows[1].B, rows[1].C),
                         (2124367465441, 439782841, -30565672891))
        self.assertEqual((rows[1].Xnext, rows[1].Ynext), (568014, -37329))
        self.assertEqual((rows[2].X, rows[2].Y), (568014, -37329))
        self.assertEqual(2 * rows[1].C // EXTERNAL_SCALE, -58300)
        self.assertEqual((rows[-1].n, rows[-1].reason), (46, "escape"))

    def test_equal_is_not_escape(self):
        rows = []
        S = EXTERNAL_SCALE
        self.assertEqual(mandelbrot_fixed(-2*S, 0, 8, trace=rows), 8)
        self.assertEqual(rows[1].A + rows[1].B, 4*S*S)
        self.assertEqual(rows[1].reason, "update")
        self.assertEqual(rows[-1].reason, "cap")

    def test_cap_before_escape_and_no_wrap(self):
        rows = []
        self.assertEqual(mandelbrot_fixed(3*EXTERNAL_SCALE, 0, 1, trace=rows), 1)
        self.assertEqual(rows[-1].reason, "cap")
        self.assertIsNone(rows[-1].A)
        limit_rows = []
        self.assertEqual(mandelbrot_fixed(0, 0, 65535, trace=limit_rows), 65535)
        self.assertEqual(len(limit_rows), 65536)
        self.assertEqual((limit_rows[-1].n, limit_rows[-1].reason), (65535, "cap"))

    def test_id_and_trace_independence(self):
        for name, cx, cy, M, expected in CASES:
            with self.subTest(case=name):
                # Avoid storing a second 65,536-row trace for the limit case.
                if name == "limit":
                    self.assertEqual(mandelbrot_fixed(cx, cy, M, pixel_id=5), expected)
                    continue
                trace0, trace5 = [], []
                self.assertEqual(mandelbrot_fixed(cx, cy, M, trace=trace0), expected)
                self.assertEqual(mandelbrot_fixed(cx, cy, M, pixel_id=5, trace=trace5), expected)
                self.assertEqual(mandelbrot_fixed(cx, cy, M, pixel_id=5), expected)
                self.assertEqual(len(trace0), len(trace5))
                self.assertTrue(all(a.id == 0 and b.id == 5 and
                                    a.n == b.n and a.X == b.X and a.Y == b.Y and
                                    (a.A, a.B, a.C, a.Xnext, a.Ynext, a.reason) ==
                                    (b.A, b.B, b.C, b.Xnext, b.Ynext, b.reason)
                                    for a, b in zip(trace0, trace5)))

    def test_reject_invalid_point_inputs(self):
        S = EXTERNAL_SCALE
        for cx, cy, M in ((3*S+1, 0, 8), (0, -3*S-1, 8), (0, 0, 0),
                          (0, 0, 65536), (0.5, 0, 8)):
            with self.subTest(cx=cx, cy=cy, M=M):
                with self.assertRaises(ValueError):
                    mandelbrot_fixed(cx, cy, M)
        with self.assertRaises(ValueError):
            mandelbrot_fixed(0, 0, 8, pixel_id=-1)
        with self.assertRaises(ValueError):
            mandelbrot_fixed(0, 0, 8, core_w=25)



# D-02 regression: preserve D-01 tests above.
class Grid12Tests(unittest.TestCase):
    def test_coordinates_and_counts(self):
        from scripts.verify.run import GRID12, EXPECTED
        from python.baseline.fixed_ref import iter_grid
        rows = list(iter_grid(GRID12))
        self.assertEqual([r[0] for r in rows], list(range(12)))
        self.assertEqual([r[1:3] for r in rows],
                         [(x,y) for y in (-1048576,0,1048576)
                          for x in (-2097152,-1048576,0,1048576)])
        self.assertEqual(tuple(r[3] for r in rows), EXPECTED)
        self.assertEqual(sum(r[3] for r in rows), 55)
        self.assertEqual(sum((r[0]+1)*r[3] for r in rows), 358)

    def test_known_packet_hex(self):
        from python.baseline.fixed_ref import pack_task, pack_result, unpack_task, unpack_result
        for i,x,y,task in (
            (0,-2097152,-1048576,"00000000E00000F00000"),
            (3,1048576,-1048576,"00000003100000F00000"),
            (4,-2097152,0,"00000004E00000000000"),
            (11,1048576,1048576,"0000000B100000100000"),
            (5,-1457521,20971,"00000005E9C28F0051EB"),
        ):
            self.assertEqual(f"{pack_task(i,x,y):020X}", task)
            self.assertEqual(unpack_task(int(task,16)), (i,x,y))
        self.assertEqual(f"{pack_result(0,1):012X}", "000000000001")
        self.assertEqual(f"{pack_result(11,2):012X}", "0000000B0002")
        self.assertEqual(unpack_result(0x00000005002E), (5,46))

    def test_roundtrip_files_and_reproducibility(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from scripts.verify.run import FILES, generate_grid12, verify_grid12
        with TemporaryDirectory() as tmp:
            a, b = Path(tmp)/"a", Path(tmp)/"b"
            self.assertEqual(generate_grid12(a), (55,358))
            self.assertEqual(generate_grid12(b), (55,358))
            self.assertEqual(verify_grid12(a), (55,358))
            for name in FILES:
                self.assertEqual((a/name).read_bytes(), (b/name).read_bytes())
            for name, width in (("task.hex",20),("result.hex",12)):
                lines = (a/name).read_text().splitlines()
                self.assertEqual(len(lines),12)
                self.assertTrue(all(len(line)==width for line in lines))

    def test_readback_rejects_wrong_value_and_id(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from scripts.verify.run import generate_grid12, verify_grid12
        with TemporaryDirectory() as tmp:
            p=Path(tmp)
            generate_grid12(p)
            file=p/"result.hex"
            original=file.read_bytes()
            for bad in (b"000000000002", b"000000010001"):
                file.write_bytes(bad+original[12:])
                with self.assertRaisesRegex(ValueError,"id=0 Result"):
                    verify_grid12(p)
            file.write_bytes(original)



# D-03: verify stimuli and decoder without requiring the large local dataset.
class D03Tests(unittest.TestCase):
    def test_random_seed_reproducible(self):
        from scripts.verify.run import random_points, SEEDS, POINTS_PER_SEED
        S = EXTERNAL_SCALE
        streams = []
        for seed in SEEDS:
            a = list(random_points(seed))
            self.assertEqual(a, list(random_points(seed)))
            self.assertEqual(len(a), POINTS_PER_SEED)
            self.assertEqual([r[0] for r in a], list(range(POINTS_PER_SEED)))
            self.assertTrue(all(-3*S <= x <= 3*S and -3*S <= y <= 3*S and
                                1 <= M <= 256 for _,x,y,M in a))
            self.assertGreater(len({r[3] for r in a}), 1)
            streams.append(a)
        self.assertEqual(len({tuple(a) for a in streams}), 3)

    def test_random_single_point_files_and_trace(self):
        from scripts.verify.run import random_suite
        from tempfile import TemporaryDirectory
        from pathlib import Path
        import csv, json
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            for seed in (7,42,2026):
                a, b = root/f"a{seed}",root/f"b{seed}"
                m = random_suite(a,seed,count=12)
                self.assertEqual(m,random_suite(b,seed,count=12))
                self.assertEqual(m,random_suite(a,seed,check=True,count=12))
                with (a/"points.csv").open(newline="") as f:
                    rows = list(csv.DictReader(f))
                self.assertEqual(len(rows),12)
                for row in rows:
                    config = json.loads((a/row["case"]/"config.json").read_text())
                    self.assertEqual((config["width"],config["height"]), (1,1))
                    self.assertEqual(config["max_iter"],int(row["M"]))
                    self.assertEqual(config["core_w"],24)
                    self.assertEqual(config["x_min"],int(row["cx_raw"]))
                    self.assertEqual(config["y_min"],int(row["cy_raw"]))
                    self.assertEqual(row["pixel_id"],"0")
                bad = a/"point_0000"/"result.hex"
                old = bad.read_bytes()
                bad.write_bytes(b"000000000000\n")
                with self.assertRaisesRegex(ValueError,"byte mismatch"):
                    random_suite(a,seed,check=True,count=12)
                bad.write_bytes(old)

    def test_shape_addresses_and_steps(self):
        from scripts.verify.run import SHAPES
        from python.baseline.fixed_ref import iter_grid
        for name,cfg in SHAPES.items():
            with self.subTest(case=name):
                self.assertEqual(cfg.coordinate(0),(cfg.x_min,cfg.y_min))
                self.assertEqual(cfg.coordinate(cfg.pixels-1),
                  (cfg.x_min+(cfg.width-1)*cfg.x_step,cfg.y_min+(cfg.height-1)*cfg.y_step))
        self.assertEqual(SHAPES["256x256"].pixels,65536)
        self.assertEqual(4*(SHAPES["256x256"].pixels-1),262140)
        same = SHAPES["256x256"]
        self.assertEqual(same.coordinate(0),same.coordinate(65535))
        self.assertLess(SHAPES["17x13"].x_step,0)
        self.assertGreater(SHAPES["17x13"].y_step,0)
        self.assertLess(SHAPES["1x9"].y_step,0)

    def test_invalid_configuration_classification(self):
        from scripts.verify.run import rejection_cases
        r = rejection_cases()
        self.assertEqual([x["expected_error"] for x in r["configuration"]],
                         [3,3,3,3,3,4,5,5])
        self.assertTrue(all(x["software_result"]=="REJECT" for x in r["configuration"]))
        self.assertTrue(all(x["status"]=="NOT_RUN" for x in r["protocol"]))

    def test_window_configs_and_known_first_coordinates(self):
        from scripts.verify.run import WINDOWS
        expected = {"overview":(-2097152,-1179648,12288),
                    "boundary":(-838861,52428,512),
                    "exterior":(2359296,-262144,2048)}
        for name,(cfg,summary) in WINDOWS.items():
            x,y,step = expected[name]
            self.assertEqual((cfg.width,cfg.height,cfg.max_iter,cfg.core_w),(256,192,128,24))
            self.assertEqual((cfg.x_min,cfg.y_min,cfg.x_step,cfg.y_step),(x,y,step,step))
            self.assertEqual(cfg.pixels,49152)
            self.assertEqual(cfg.coordinate(256),(x,y+step))


class D04Tests(unittest.TestCase):
    def test_float_directed_and_invalid(self):
        from python.baseline.float_ref import mandelbrot_float
        for name, x, y, M, expected in CASES[:8]:
            with self.subTest(case=name):
                self.assertEqual(mandelbrot_float(x, y, M), expected)
        for x, y, M in [(3*EXTERNAL_SCALE+1, 0, 8), (0, 0, 0), (0, 0, 65536)]:
            with self.assertRaises(ValueError):
                mandelbrot_float(x, y, M)

    def test_float_grid12(self):
        from python.baseline.float_ref import float_grid
        from scripts.verify.run import GRID12
        counts = float_grid(GRID12)
        self.assertEqual(len(counts), 12)
        self.assertEqual(sum(counts), 55)
        self.assertEqual(sum((i+1)*n for i,n in enumerate(counts)), 358)

    def test_signed_metrics(self):
        from python.baseline.float_ref import metrics
        m = metrics([8,1,6], [2,8,6], 8)
        self.assertEqual(m["mismatch"], 2)
        self.assertEqual(m["exact_rate"], 1/3)
        self.assertAlmostEqual(m["mae"], 13/3)
        self.assertEqual(m["max_abs"], 7)
        self.assertEqual(m["classification_match"], 1)
        self.assertEqual(m["classification_rate"], 1/3)
        with self.assertRaises(ValueError):
            metrics([8], [], 8)

    def test_u16le_readback(self):
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from python.baseline.float_ref import save_u16, read_u16
        with TemporaryDirectory() as tmp:
            path = Path(tmp)/"array.u16le"
            save_u16(path,[1,65535])
            self.assertEqual(path.read_bytes(),bytes([1,0,255,255]))
            self.assertEqual(read_u16(path,2),[1,65535])
            with self.assertRaises(ValueError):
                read_u16(path,3)

    def test_c_grid12_and_directed(self):
        import os
        import shutil
        import subprocess
        from pathlib import Path
        from tempfile import TemporaryDirectory
        from python.baseline.float_ref import compile_c, run_c, float_grid
        from python.baseline.fixed_ref import GridConfig
        from scripts.verify.run import GRID12
        if not shutil.which("gcc"):
            self.skipTest("NOT_RUN: GCC not found")
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            exe, env = compile_c(root/("cpu.exe" if os.name=="nt" else "cpu"))
            self.assertIn("-ffp-contract=off", env["flags"])
            for cfg in [GRID12] + [GridConfig(1,1,x,y,0,0,M) for _,x,y,M,_ in CASES]:
                c, summary = run_c(exe,cfg,root/"array.u16le")
                self.assertEqual(c,float_grid(cfg))
                self.assertGreaterEqual(summary["host_compute_seconds"],0)
            bad = subprocess.run([str(exe),"0","1","0","0","0","0","8",
                                  str(root/"bad.u16le")],capture_output=True)
            self.assertNotEqual(bad.returncode,0)


if __name__ == "__main__":
    unittest.main()
