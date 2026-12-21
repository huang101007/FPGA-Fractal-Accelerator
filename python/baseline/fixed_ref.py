"""D-01: independent integer reference for I3 (S1.0 RC1, revision 3).

Inputs cx_raw, cy_raw are signed decimal Q4.20 integers, NOT floats
or unsigned 24-bit words. No RTL, PYNQ or third-party dependencies.
"""
from dataclasses import dataclass
from typing import Optional

EXTERNAL_SCALE = 1 << 20
ALLOWED_WIDTHS = (16, 18, 20, 24, 32)


@dataclass(frozen=True)
class TraceRow:
    id: int
    n: int
    X: int
    Y: int
    A: Optional[int]
    B: Optional[int]
    C: Optional[int]
    Xnext: Optional[int]
    Ynext: Optional[int]
    reason: str  # update, escape, cap


def _require_int(name: str, value: int, low: int, high: int) -> None:
    if type(value) is not int or not low <= value <= high:
        raise ValueError(f"{name} must be an integer in [{low}, {high}]")


def _signed_check(name: str, value: int, width: int, context: str) -> None:
    if not -(1 << (width - 1)) <= value < (1 << (width - 1)):
        raise OverflowError(f"{name}={value} exceeds signed {width} bits; {context}")


def mandelbrot_fixed(
    cx_raw: int, cy_raw: int, max_iter: int, *,
    pixel_id: int = 0, core_w: int = 24,
    trace: Optional[list[TraceRow]] = None,
) -> int:
    """Return the number of completed updates (u16) for one pixel.

    An optional caller-owned list receives the state BEFORE each logical
    update and its computed next values. At cap/escape, next values are None.
    ID is a trace label only; it cannot affect the arithmetic.
    """
    _require_int("cx_raw", cx_raw, -3 * EXTERNAL_SCALE, 3 * EXTERNAL_SCALE)
    _require_int("cy_raw", cy_raw, -3 * EXTERNAL_SCALE, 3 * EXTERNAL_SCALE)
    _require_int("max_iter", max_iter, 1, 65535)
    _require_int("pixel_id", pixel_id, 0, (1 << 32) - 1)
    if type(core_w) is not int or core_w not in ALLOWED_WIDTHS:
        raise ValueError(f"core_w must be one of {ALLOWED_WIDTHS}")

    # Convert external Q4.20 exactly once, preserving the sign.
    cx = cx_raw >> (24 - core_w) if core_w < 24 else cx_raw << (core_w - 24)
    cy = cy_raw >> (24 - core_w) if core_w < 24 else cy_raw << (core_w - 24)
    frac = core_w - 4
    scale = 1 << frac
    threshold = 4 * scale * scale

    X = Y = n = 0
    while True:
        # The upper bound takes priority over escape, including n=65535.
        if n == max_iter:
            if trace is not None:
                trace.append(TraceRow(pixel_id, n, X, Y, None, None, None,
                                      None, None, "cap"))
            return n

        # All three products use the SAME old state; no early truncation.
        A, B, C = X * X, Y * Y, X * Y
        context = f"id={pixel_id}, n={n}, X={X}, Y={Y}, A={A}, B={B}, C={C}"
        for name, value in (("A", A), ("B", B), ("C", C)):
            _signed_check(name, value, 2 * core_w, context)
        _signed_check("A+B", A + B, 2 * core_w + 1, context)
        if A + B > threshold:  # strict >, never >=
            if trace is not None:
                trace.append(TraceRow(pixel_id, n, X, Y, A, B, C,
                                      None, None, "escape"))
            return n

        # Combine the full products FIRST; // floors even negative values.
        real_term, imag_term = A - B, 2 * C
        _signed_check("A-B", real_term, 2 * core_w + 2, context)
        _signed_check("2*C", imag_term, 2 * core_w + 2, context)
        Xnext = real_term // scale + cx
        Ynext = imag_term // scale + cy
        _signed_check("Xnext", Xnext, core_w, context)
        _signed_check("Ynext", Ynext, core_w, context)

        if trace is not None:
            trace.append(TraceRow(pixel_id, n, X, Y, A, B, C,
                                  Xnext, Ynext, "update"))
        X, Y, n = Xnext, Ynext, n + 1


def main() -> None:
    """Command-line entry point for reproducing one point and its trace."""
    import argparse
    import csv
    import sys

    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cx_raw", type=int)
    parser.add_argument("cy_raw", type=int)
    parser.add_argument("max_iter", type=int)
    parser.add_argument("--id", type=int, default=0)
    parser.add_argument("--core-w", type=int, default=24)
    parser.add_argument("--trace", action="store_true")
    args = parser.parse_args()
    trace = [] if args.trace else None
    count = mandelbrot_fixed(args.cx_raw, args.cy_raw, args.max_iter,
                             pixel_id=args.id, core_w=args.core_w, trace=trace)
    if trace is not None:
        from dataclasses import asdict, fields
        writer = csv.DictWriter(sys.stdout, fieldnames=[f.name for f in fields(TraceRow)],
                                lineterminator="\n")
        writer.writeheader()
        writer.writerows(asdict(row) for row in trace)
    print(f"pixel_id={args.id} iteration_count={count}")


if __name__ == "__main__":
    main()
