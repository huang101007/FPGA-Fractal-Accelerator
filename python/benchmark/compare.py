"""D-05 frame-aware result scoreboard and reproducible T7 self-test demo.

All input is software event data, not hardware evidence. A frame_seq is a
monitor label, not a field in the wire packet. Call issue/receive only on
actual handshakes. TLAST validation applies to Stream, not BRAM.
"""
import argparse
import json
from numbers import Integral

SPEC = "S1.0 RC1 collaboration rev3"
REPLAY = "python -m python.benchmark.compare --demo"


def _integer(value):
    return isinstance(value, Integral) and not isinstance(value, bool)


class FrameScoreboard:
    """One independent frame; create a new instance on each accepted START.

    expected is the row-major golden count array. deadline is an absolute
    integer tick supplied by the caller (e.g. cycle or monotonic_ns).
    observe_done must be called on every poll including when done is false.
    No busy-wait or hardware I/O occurs here.
    """
    def __init__(self, frame_seq, expected, max_iter, *, stream=False, deadline):
        if not _integer(frame_seq) or frame_seq < 0:
            raise ValueError("frame_seq must be a nonnegative integer")
        if not _integer(max_iter) or not 1 <= max_iter <= 65535:
            raise ValueError("invalid max_iter")
        if not _integer(deadline) or deadline < 0:
            raise ValueError("deadline must be a nonnegative integer")
        self.expected = tuple(expected)
        if not 1 <= len(self.expected) <= 65536:
            raise ValueError("invalid pixel count")
        if any(not _integer(n) or not 1 <= n <= max_iter for n in self.expected):
            raise ValueError("invalid golden count")
        self.expected = tuple(map(int, self.expected))
        self.frame_seq = int(frame_seq)
        self.max_iter = int(max_iter)
        self.stream = bool(stream)
        self.deadline = int(deadline)
        self.P = len(self.expected)
        self.issued = set()
        self.seen = set()
        self._values = [None] * self.P
        self.errors = []
        self.events = []
        self.observed = 0
        self._tick = None
        self.closed = False
        self.done = False
        self.timed_out = False

    def _event(self, kind, **fields):
        event = {"event": len(self.events), "kind": kind, **fields}
        self.events.append(event)
        return event

    def _error(self, code, event, *, expected=None, actual=None):
        self.errors.append({
            "code": code, "frame": self.frame_seq,
            "event": event["event"], "position": event.get("position"),
            "id": event.get("id"), "cycle": event.get("tick"),
            "expected": expected, "actual": actual,
            "issued": len(self.issued), "unique_received": len(self.seen),
        })

    def _key(self, event):
        frame, pixel = event["frame"], event["id"]
        if not _integer(frame) or frame != self.frame_seq:
            self._error("WRONG_FRAME", event, expected=self.frame_seq, actual=frame)
            return None
        # No indexing before range checks (negative Python indices are legal!).
        if not _integer(pixel) or not 0 <= pixel < self.P:
            self._error("ID_RANGE", event, expected=[0, self.P-1], actual=pixel)
            return None
        return self.frame_seq, int(pixel)

    def issue(self, frame_seq, pixel_id):
        event = self._event("issue", frame=frame_seq, id=pixel_id)
        if self.closed:
            self._error("ISSUE_AFTER_CLOSE", event)
            return
        key = self._key(event)
        if key is None:
            return
        if key in self.issued:
            self._error("DUPLICATE_ISSUE", event, expected="once", actual="again")
            return
        self.issued.add(key)

    def receive(self, frame_seq, pixel_id, count, *, tlast=None):
        """Receive one committed record; position is zero-based arrival index."""
        position = self.observed
        self.observed += 1
        event = self._event("receive", frame=frame_seq, id=pixel_id,
                            position=position, count=count, tlast=tlast)
        if self.closed:
            self._error("RESULT_AFTER_CLOSE", event)
            return
        key = self._key(event)
        if key is not None:
            if key not in self.issued:
                self._error("NOT_ISSUED", event, expected="issued", actual="not issued")
            elif key in self.seen:
                self._error("DUPLICATE_ID", event, expected="once", actual="again")
            else:
                self.seen.add(key)
                if not _integer(count) or not 1 <= count <= self.max_iter:
                    self._error("COUNT_RANGE", event, expected=[1, self.max_iter], actual=count)
                else:
                    # Store only the first arrival; preserve a wrong value as evidence.
                    self._values[key[1]] = int(count)
                    if count != self.expected[key[1]]:
                        self._error("VALUE_MISMATCH", event,
                                    expected=self.expected[key[1]], actual=count)
        # TLAST refers to the Pth physical transfer, NOT to pixel_id == P-1.
        if self.stream:
            last_expected = position == self.P - 1
            if type(tlast) is not bool or tlast != last_expected:
                self._error("TLAST", event, expected=last_expected, actual=tlast)

    def observe_done(self, done, tick):
        """Close at done or deadline. Returns True when closed, even on failure.

        done is a boolean event sampled by the caller. At the exact deadline a
        valid done is accepted; completion after the deadline is a timeout.
        """
        if type(done) is not bool or not _integer(tick) or tick < 0:
            raise ValueError("done must be bool and tick a nonnegative integer")
        if self._tick is not None and tick < self._tick:
            raise ValueError("clock went backwards")
        self._tick = int(tick)
        if self.closed:
            return True
        event = self._event("poll", done=done, tick=int(tick))
        if tick > self.deadline or (tick == self.deadline and not done):
            self.timed_out = True
            self._error("TIMEOUT", event, expected=self.deadline, actual=int(tick))
        elif not done:
            return False
        else:
            self.done = True
        self.closed = True
        for pixel in range(self.P):
            key = (self.frame_seq, pixel)
            if key not in self.issued:
                self._error("MISSING_ISSUE", {**event, "id":pixel},
                            expected="issued", actual="missing")
            if key not in self.seen:
                self._error("MISSING_ID", {**event, "id":pixel},
                            expected="received", actual="missing")
        return True

    def report(self):
        """JSON-compatible snapshot. Reconstructed image only on clean done."""
        missing = [i for i in range(self.P) if (self.frame_seq,i) not in self.seen]
        status = ("FAIL" if self.errors else
                  "PASS" if self.closed and self.done and not missing else "PENDING")
        return {
            "spec": SPEC, "source": "software event scoreboard",
            "frame": self.frame_seq, "status": status, "done": self.done,
            "timed_out": self.timed_out, "expected": self.P,
            "observed": self.observed, "issued": len(self.issued),
            "unique_received": len(self.seen), "missing_ids": missing,
            "error_count": len(self.errors),
            "first_error": dict(self.errors[0]) if self.errors else None,
            "errors": [dict(e) for e in self.errors],
            "reconstructed": list(self._values) if status == "PASS" else None,
        }


def compare_counts(expected, actual, *, max_iter, frame_seq=0):
    """For finished row-major arrays ONLY; cannot prove no duplicate writes."""
    expected, actual = tuple(expected), tuple(actual)
    score = FrameScoreboard(frame_seq, expected, max_iter, deadline=1)
    for i in range(score.P):
        score.issue(frame_seq, i)
    for i, count in enumerate(actual):
        score.receive(frame_seq, i, count)
    score.observe_done(True, 1)
    return score.report()


# Independent four-value software example from grid12's first row (I8.1).
GOLDEN = (1, 3, 8, 2)
DEMO_EXPECTED = {
    "clean": (),
    "duplicate": ("DUPLICATE_ID", "MISSING_ID"),
    "missing_tail": ("MISSING_ID",),
    "wrong_value": ("VALUE_MISMATCH",),
    "out_of_range": ("ID_RANGE", "MISSING_ID"),
    "wrong_tlast": ("TLAST",),
    "timeout": ("TIMEOUT",),
}


def demo_case(name):
    """Reproducible in-memory test; faults never touch the golden file."""
    if name not in DEMO_EXPECTED:
        raise ValueError("unknown demo case")
    clean = [(i, GOLDEN[i], j == 3) for j, i in enumerate((2,0,3,1))]
    events = list(clean)
    if name == "duplicate":
        events = [(i,GOLDEN[i],j==3) for j,i in enumerate((0,1,1,3))]
    elif name == "missing_tail":
        events.pop()
    elif name == "wrong_value":
        events[1] = (0,2,False)
    elif name == "out_of_range":
        events[1] = (4,1,False)
    elif name == "wrong_tlast":
        events[2] = (3,GOLDEN[3],True)
    # Missing tail uses BRAM-like events; other cases validate Stream TLAST.
    score = FrameScoreboard(0, GOLDEN, 8, stream=name!="missing_tail", deadline=10)
    for i in range(len(GOLDEN)):
        score.issue(0,i)
    for pixel,count,last in events:
        score.receive(0,pixel,count,tlast=last)
    if name == "timeout":
        score.observe_done(False, 5)
        score.observe_done(False, 10)
    else:
        score.observe_done(True, 5)
    result = score.report()
    result.update(case=name, seed="N/A", source="software T7 self-test",
                  replay=f"{REPLAY} --case {name}", events=score.events)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--demo", action="store_true", required=True)
    parser.add_argument("--case", choices=tuple(DEMO_EXPECTED), default=None)
    parser.add_argument("--json", action="store_true", help="print full report per case")
    args = parser.parse_args()
    names = [args.case] if args.case else list(DEMO_EXPECTED)
    failures = 0
    for name in names:
        report = demo_case(name)
        codes = tuple(e["code"] for e in report["errors"])
        valid = (codes == DEMO_EXPECTED[name] and
                 report["status"] == ("PASS" if name=="clean" else "FAIL"))
        failures += not valid
        if args.json:
            print(json.dumps(report, ensure_ascii=True))
        print(f"{'PASS' if valid else 'FAIL'} T7 case={name} "
              f"inner={report['status']} observed={report['observed']} "
              f"unique={report['unique_received']} missing={report['missing_ids']} "
              f"errors={','.join(codes) or 'none'}")
    print(f"{'PASS' if not failures else 'FAIL'} suite=compare case=T7 seed=N/A "
          f"expected={len(names)} observed={len(names)} errors={failures}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
