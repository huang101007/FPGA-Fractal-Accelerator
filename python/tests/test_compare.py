"""D-05 independent outer assertions: reject the six T7 fault classes."""
import unittest
from pathlib import Path

from python.benchmark.compare import FrameScoreboard, compare_counts, demo_case

EXPECTED = (1, 3, 8, 2)


class CompareTests(unittest.TestCase):
    def assert_fault(self, case, codes, first_id, position, missing, observed):
        report = demo_case(case)
        self.assertEqual(report["status"], "FAIL")
        self.assertEqual([e["code"] for e in report["errors"]], codes)
        self.assertEqual(report["first_error"]["id"], first_id)
        self.assertEqual(report["first_error"]["position"], position)
        self.assertEqual(report["missing_ids"], missing)
        self.assertEqual(report["observed"], observed)
        self.assertIsNone(report["reconstructed"])
        return report

    def test_clean_out_of_order(self):
        r = demo_case("clean")
        self.assertEqual(r["status"], "PASS")
        self.assertEqual(r["reconstructed"], list(EXPECTED))
        self.assertEqual(r["observed"], 4)
        self.assertEqual(r["unique_received"], 4)
        self.assertEqual(r["errors"], [])
        self.assertEqual([e["id"] for e in r["events"] if e["kind"]=="receive"],
                         [2,0,3,1])

    def test_t7_duplicate_replaces_missing(self):
        r = self.assert_fault("duplicate", ["DUPLICATE_ID","MISSING_ID"], 1, 2, [2], 4)
        self.assertEqual(r["unique_received"], 3)

    def test_t7_missing_tail(self):
        # Clean arrival order was 2,0,3,1, so the last missing ID is 1, not 3.
        self.assert_fault("missing_tail", ["MISSING_ID"], 1, None, [1], 3)

    def test_t7_wrong_value(self):
        r = self.assert_fault("wrong_value", ["VALUE_MISMATCH"], 0, 1, [], 4)
        self.assertEqual((r["first_error"]["expected"],r["first_error"]["actual"]), (1,2))

    def test_t7_out_of_range(self):
        self.assert_fault("out_of_range", ["ID_RANGE","MISSING_ID"], 4, 1, [0], 4)

    def test_t7_wrong_tlast(self):
        r = self.assert_fault("wrong_tlast", ["TLAST"], 3, 2, [], 4)
        self.assertEqual((r["first_error"]["expected"],r["first_error"]["actual"]), (False,True))

    def test_t7_never_done(self):
        r = self.assert_fault("timeout", ["TIMEOUT"], None, None, [], 4)
        self.assertTrue(r["timed_out"])
        self.assertFalse(r["done"])
        self.assertEqual(r["first_error"]["cycle"],10)

    def test_negative_faults_do_not_mutate_clean(self):
        original = demo_case("clean")
        for case in ("duplicate","missing_tail","wrong_value","out_of_range","wrong_tlast","timeout"):
            demo_case(case)
        self.assertEqual(demo_case("clean"), original)

    def test_frame_isolation(self):
        a = FrameScoreboard(10, EXPECTED, 8, deadline=100)
        b = FrameScoreboard(11, EXPECTED, 8, deadline=100)
        for i,n in enumerate(EXPECTED):
            a.issue(10,i)
            a.receive(10,i,n)
            b.issue(11,i)
        a.observe_done(True, 5)
        b.receive(10,0,1)  # stale frame cannot mark frame 11 as seen
        self.assertEqual(b.report()["unique_received"],0)
        for i,n in enumerate(EXPECTED):
            b.receive(11,i,n)
        b.observe_done(True, 6)
        self.assertEqual(a.report()["status"],"PASS")
        self.assertEqual(b.report()["status"],"FAIL")
        self.assertEqual([e["code"] for e in b.report()["errors"]],["WRONG_FRAME"])
        self.assertEqual(b.report()["missing_ids"],[])
        c = FrameScoreboard(12, EXPECTED, 8, deadline=100)
        for i,n in enumerate(EXPECTED):
            c.issue(12,i)
            c.receive(12,i,n)
        c.observe_done(True, 7)
        self.assertEqual(c.report()["reconstructed"],list(EXPECTED))

    def test_validate_range_issued_and_first_arrival(self):
        s = FrameScoreboard(1, EXPECTED, 8, deadline=5)
        s.issue(1,0)
        s.issue(1,0)
        s.receive(1,-1,2)
        s.receive(1,1,3)  # not issued
        s.receive(1,0,2)  # first wrong count
        s.receive(1,0,1)  # duplicate correct count must not overwrite/report pass
        self.assertEqual([e["code"] for e in s.errors],
                         ["DUPLICATE_ISSUE","ID_RANGE","NOT_ISSUED","VALUE_MISMATCH","DUPLICATE_ID"])
        self.assertEqual(s._values[0],2)
        self.assertEqual(s.seen,{(1,0)})
        s.observe_done(True,5)
        self.assertEqual(s.report()["missing_ids"],[1,2,3])

    def test_count_range_and_late_result(self):
        s = FrameScoreboard(1,[8],8,deadline=5)
        s.issue(1,0)
        s.receive(1,0,9)
        s.observe_done(True,2)
        s.receive(1,0,8)
        self.assertEqual([e["code"] for e in s.errors],["COUNT_RANGE","RESULT_AFTER_CLOSE"])
        self.assertEqual(s.report()["status"],"FAIL")

    def test_deadline_pending_and_late_done(self):
        s = FrameScoreboard(1,[8],8,deadline=5)
        s.issue(1,0)
        s.receive(1,0,8)
        self.assertFalse(s.observe_done(False,4))
        self.assertEqual(s.report()["status"],"PENDING")
        self.assertTrue(s.observe_done(True,6))
        self.assertTrue(s.report()["timed_out"])
        self.assertFalse(s.report()["done"])

    def test_grid12_golden_and_array_compare(self):
        root = Path(__file__).resolve().parents[2]
        path = root/"sim/vectors/grid12/result.hex"
        expected = [1,3,8,2,8,8,8,3,1,3,8,2]  # independent I8.1
        words = [int(line,16) for line in path.read_text().splitlines()]
        self.assertEqual([word>>16 for word in words],list(range(12)))
        self.assertEqual([word&65535 for word in words],expected)
        s = FrameScoreboard(7,expected,8,deadline=20)
        for i in range(12):
            s.issue(7,i)
        for i in reversed(range(12)):
            s.receive(7,i,words[i]&65535)
        s.observe_done(True,10)
        self.assertEqual(s.report()["reconstructed"],expected)
        self.assertEqual(compare_counts(expected,expected,max_iter=8)["status"],"PASS")
        self.assertEqual(compare_counts(expected,expected[:-1],max_iter=8)["missing_ids"],[11])
        self.assertEqual(compare_counts(expected,expected+[1],max_iter=8)["status"],"FAIL")


if __name__ == "__main__":
    unittest.main()
