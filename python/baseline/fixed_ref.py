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



# D-02: coordinate generation and I2 packet formats.
@dataclass(frozen=True)
class GridConfig:
    width: int
    height: int
    x_min: int
    y_min: int
    x_step: int
    y_step: int
    max_iter: int
    core_w: int = 24

    def __post_init__(self):
        _require_int("width", self.width, 1, 4096)
        _require_int("height", self.height, 1, 4096)
        _require_int("pixel count", self.width * self.height, 1, 65536)
        _require_int("max_iter", self.max_iter, 1, 65535)
        if type(self.core_w) is not int or self.core_w not in ALLOWED_WIDTHS:
            raise ValueError("invalid core_w")
        for name in ("x_min", "y_min", "x_step", "y_step"):
            _require_int(name, getattr(self, name), -(1 << 23), (1 << 23) - 1)
        for name, start, step, length in (
            ("x", self.x_min, self.x_step, self.width),
            ("y", self.y_min, self.y_step, self.height),
        ):
            for point in (start, start + (length - 1) * step):
                _require_int(name + " endpoint", point, -3 * EXTERNAL_SCALE,
                             3 * EXTERNAL_SCALE)

    @property
    def pixels(self):
        return self.width * self.height

    def coordinate(self, pixel_id):
        _require_int("pixel_id", pixel_id, 0, self.pixels - 1)
        row, col = divmod(pixel_id, self.width)
        return self.x_min + col * self.x_step, self.y_min + row * self.y_step


def pack_task(pixel_id, cx, cy):
    """80-bit packet: u32 ID, s24 cx, s24 cy; two's complement."""
    _require_int("pixel_id", pixel_id, 0, (1 << 32) - 1)
    for name, value in (("cx", cx), ("cy", cy)):
        _require_int(name, value, -(1 << 23), (1 << 23) - 1)
    return (pixel_id << 48) | ((cx & 0xFFFFFF) << 24) | (cy & 0xFFFFFF)


def unpack_task(word):
    _require_int("task word", word, 0, (1 << 80) - 1)
    def signed24(value):
        return value - (1 << 24) if value & (1 << 23) else value
    return word >> 48, signed24((word >> 24) & 0xFFFFFF), signed24(word & 0xFFFFFF)


def pack_result(pixel_id, count):
    """48-bit packet: u32 ID, u16 iteration_count."""
    _require_int("pixel_id", pixel_id, 0, (1 << 32) - 1)
    _require_int("iteration_count", count, 0, 65535)
    return (pixel_id << 16) | count


def unpack_result(word):
    _require_int("result word", word, 0, (1 << 48) - 1)
    return word >> 16, word & 0xFFFF


def iter_grid(config):
    """Yield (ID, cx_raw, cy_raw, count) in memory order (row-major)."""
    for pixel_id in range(config.pixels):
        cx, cy = config.coordinate(pixel_id)
        count = mandelbrot_fixed(cx, cy, config.max_iter, pixel_id=pixel_id,
                                 core_w=config.core_w)
        yield pixel_id, cx, cy, count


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
