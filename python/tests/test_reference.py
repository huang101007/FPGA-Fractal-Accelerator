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


if __name__ == "__main__":
    unittest.main()
