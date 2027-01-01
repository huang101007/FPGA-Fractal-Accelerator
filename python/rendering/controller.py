"""D-06: PS controller for I6 / I8.3, BRAM (U=0), injected MMIO.

No PYNQ dependency. The caller supplies separate control and BRAM objects
with read(byte_offset) / write(byte_offset, value). D-09 owns real mapping.
"""
import math
import time
from dataclasses import dataclass, asdict
from collections.abc import Mapping
from python.baseline.fixed_ref import GridConfig, ALLOWED_WIDTHS

SPEC = "S1.0 RC1 collaboration rev3"
CMD, STATUS, ERROR, INFO = 0x00, 0x04, 0x08, 0x0C
WIDTH, HEIGHT, X_MIN, Y_MIN, X_STEP, Y_STEP, MAX_ITER, MODE = range(0x10, 0x30, 4)
ISSUED, COMPLETED, CYCLES, SCHED_STALLS, FIFO_FULL, OUT_STALLS, ABI = (
    0x30, 0x34, 0x38, 0x40, 0x48, 0x50, 0x58)
ABI_VALUE = 0x4D420100
START, SOFT_RESET, CLEAR_ERROR = 1, 2, 4
BUSY, DONE, ALL_ISSUED, HAS_ERROR = 1, 2, 4, 8
CONFIG_FIELDS = ((WIDTH,"width"),(HEIGHT,"height"),(X_MIN,"x_min"),(Y_MIN,"y_min"),
                 (X_STEP,"x_step"),(Y_STEP,"y_step"),(MAX_ITER,"max_iter"))

class ControllerError(RuntimeError):
    def __init__(self, code, phase, snapshot, recovery, detail=""):
        self.code, self.phase = code, phase
        self.snapshot, self.recovery, self.detail = dict(snapshot), recovery, detail
        super().__init__(f"{code} [{phase}]: {detail}; {recovery}")

@dataclass(frozen=True)
class DeviceInfo:
    N: int = 1
    W: int = 24
    D: int = 64
    U: int = 0

    def __post_init__(self):
        if (self.N not in (1,2,4) or self.W not in ALLOWED_WIDTHS or
            self.U != 0 or not 2 <= self.D <= 1024 or self.D & (self.D-1)):
            raise ValueError("unsupported device configuration (D-06 BRAM only)")

    @property
    def word(self):
        return self.N | self.W<<8 | self.U<<16 | self.D<<17

@dataclass(frozen=True)
class FrameResult:
    counts: tuple
    snapshot: dict
    device: DeviceInfo
    previous: dict
    timing_ns: dict

class Controller:
    """One synchronous transaction at a time; never retries START or resets on failure."""
    def __init__(self, control, bram, *, expected_info=DeviceInfo(),
                 clock_ns=time.monotonic_ns, sleep=time.sleep):
        self.control, self.bram = control, bram
        self.info = expected_info
        self.clock_ns, self.sleep = clock_ns, sleep
        self.snapshot = {}
        self.phase = "init"

    def _fail(self, code, detail=""):
        recovery = ("Preserve snapshot and transaction log. If busy, wait for idle "
                    "or coordinate full-chain reset with A; if idle, inspect cause, "
                    "clear error and explicitly retry. Do not use stale BRAM.")
        raise ControllerError(code, self.phase, self.snapshot, recovery, detail)

    def _read(self, offset, *, bram=False):
        try:
            value = (self.bram if bram else self.control).read(offset)
        except (OSError, RuntimeError) as exc:
            self._fail("IO_ERROR", f"{'BRAM' if bram else 'CTRL'} read 0x{offset:02X}: {exc}")
        if not isinstance(value,int) or not 0 <= value <= 0xFFFFFFFF:
            self._fail("IO_WORD", f"invalid word at 0x{offset:02X}: {value!r}")
        return value

    def _write(self, offset, value):
        try:
            self.control.write(offset,value)
        except (OSError, RuntimeError) as exc:
            self._fail("IO_ERROR", f"CTRL write 0x{offset:02X}: {exc}")

    def _progress(self):
        # Retain each successfully read field even if a later read fails.
        for key, offset in (("status",STATUS),("error",ERROR),
                            ("issued",ISSUED),("completed",COMPLETED)):
            self.snapshot[key] = self._read(offset)
        self.snapshot["at_ns"] = self.clock_ns()
        return self.snapshot

    def _counter64(self, offset, *, idle):
        if idle:
            lo, hi = self._read(offset), self._read(offset+4)
            return (hi<<32)|lo
        # Stable high word, bounded retries during busy.
        for _ in range(3):
            hi = self._read(offset+4)
            lo = self._read(offset)
            if hi == self._read(offset+4):
                return (hi<<32)|lo
        return None  # unavailable, never invent zero

    def _counters(self, *, idle):
        for key,offset in (("cycles",CYCLES),("sched_stalls",SCHED_STALLS),
                           ("fifo_full_cycles",FIFO_FULL),("out_stalls",OUT_STALLS)):
            self.snapshot[key] = self._counter64(offset,idle=idle)
        if idle:
            lanes=[]
            for i in range(self.info.N):
                base=0x100+0x20*i
                lanes.append({"jobs":self._read(base),
                              "work":self._counter64(base+4,idle=True),
                              "wait":self._counter64(base+12,idle=True)})
            self.snapshot["lanes"]=lanes

    def _check_error(self):
        if self.snapshot["error"] or self.snapshot["status"] & HAS_ERROR:
            self._fail("DEVICE_ERROR", f"ERROR={self.snapshot['error']}")

    def run(self, config, *, mode=0, reset=False, timeout_s=5.0, poll_s=0.001,
            read_timeout_s=5.0):
        """Validate, prepare, START once, poll until done, read P BRAM words.

        config is GridConfig or its raw field mapping. reset=True requests the
        initial idle soft reset in I8.3; subsequent runs need no reset.
        timeout_s applies to polling, read_timeout_s to the readback loop.
        MMIO calls themselves must return or raise (backend responsibility).
        """
        self.snapshot = {}
        self.phase = "validate"
        try:
            if isinstance(config,Mapping):
                config=GridConfig(**dict(config))
            if not isinstance(config,GridConfig):
                raise ValueError("expected GridConfig or raw mapping")
            # Revalidate even a supplied GridConfig subclass.
            config=GridConfig(**asdict(config))
            if config.core_w != self.info.W or type(mode) is not int or mode not in (0,1):
                raise ValueError("W or mode mismatch")
            if not all(math.isfinite(v) and v>0 for v in (timeout_s,poll_s,read_timeout_s)):
                raise ValueError("timeouts and poll interval must be finite and positive")
            if poll_s<1e-6 or timeout_s>86400 or read_timeout_s>86400:
                raise ValueError("unsupported polling interval or timeout")
        except (ValueError,TypeError) as exc:
            self._fail("INVALID_CONFIG",str(exc))
        start_setup=self.clock_ns()
        self.phase="identity"
        self.snapshot["abi"]=self._read(ABI)
        self.snapshot["info"]=self._read(INFO)
        if self.snapshot["abi"]!=ABI_VALUE:
            self._fail("ABI_MISMATCH",f"actual=0x{self.snapshot['abi']:08X}")
        if self.snapshot["info"]!=self.info.word:
            self._fail("INFO_MISMATCH",f"actual=0x{self.snapshot['info']:08X}, expected=0x{self.info.word:08X}")
        self.phase="prepare"
        self._progress()
        previous=dict(self.snapshot)
        if self.snapshot["status"] & BUSY:
            self._fail("DEVICE_BUSY","refusing to write while busy")
        if reset:
            self._write(CMD,SOFT_RESET)
            self._progress()
            if self.snapshot["status"] or self.snapshot["error"] or self.snapshot["issued"] or self.snapshot["completed"]:
                self._fail("RESET_FAILED")
        elif self.snapshot["error"] or self.snapshot["status"] & HAS_ERROR:
            self._write(CMD,CLEAR_ERROR)
            self._progress()
            self._check_error()
        if self.snapshot["status"] & BUSY:
            self._fail("DEVICE_BUSY")
        self.phase="configure"
        words={offset:getattr(config,name)&(0xFFFFFF if offset in
                (X_MIN,Y_MIN,X_STEP,Y_STEP) else 0xFFFF)
               for offset,name in CONFIG_FIELDS}
        words[MODE]=mode
        for offset,value in words.items():
            self._write(offset,value)
        for offset,value in words.items():
            actual=self._read(offset)
            if actual!=value:
                self.snapshot["readback"]={"offset":offset,"expected":value,"actual":actual}
                self._fail("READBACK_MISMATCH")
        self._progress()
        self._check_error()
        if self.snapshot["status"] & BUSY:
            self._fail("DEVICE_BUSY")

        self.phase="wait"
        # Start exactly once. Never require observing BUSY=1.
        self._write(CMD,START)
        start_wait=self.clock_ns()
        deadline=start_wait+int(timeout_s*1e9)
        # Bounded poll count even if a supplied fake clock does not advance.
        max_polls=math.ceil(timeout_s/poll_s)+2
        stalled_polls=0
        for _ in range(max_polls):
            self._progress()
            self._check_error()  # ERROR must precede interpretation of old DONE.
            status=self.snapshot["status"]
            now=self.clock_ns()
            if now>deadline:
                self._counters(idle=not bool(status&BUSY))
                self._fail("TIMEOUT")
            if status&DONE and not status&BUSY:
                if not status&ALL_ISSUED or self.snapshot["issued"]!=config.pixels or self.snapshot["completed"]!=config.pixels:
                    self._fail("COUNT_MISMATCH",f"expected P={config.pixels}")
                break
            if now>=deadline:
                self._counters(idle=not bool(status&BUSY))
                self._fail("TIMEOUT")
            self.sleep(min(poll_s,(deadline-now)/1e9))
            if self.clock_ns() <= now:
                stalled_polls+=1
                if stalled_polls>=3:
                    self._fail("TIMEOUT","clock did not advance after three waits")
            else:
                stalled_polls=0
        else:
            self._counters(idle=False)
            self._fail("TIMEOUT","poll limit reached")
        end_wait=self.clock_ns()
        self.phase="readback"
        self._counters(idle=True)
        start_read=self.clock_ns()
        read_deadline=start_read+int(read_timeout_s*1e9)
        counts=[]
        for pixel in range(config.pixels):
            if self.clock_ns()>=read_deadline:
                self.snapshot["read_words"]=len(counts)
                self._fail("READ_TIMEOUT")
            word=self._read(4*pixel,bram=True)
            if word>>16 or not 1<=word<=config.max_iter:
                self.snapshot["bad_word"]={"id":pixel,"offset":4*pixel,"word":word}
                self._fail("BAD_BRAM_WORD")
            counts.append(word)
        if self.clock_ns()>read_deadline:
            self.snapshot["read_words"]=len(counts)
            self._fail("READ_TIMEOUT")
        end_read=self.clock_ns()
        self.snapshot["read_words"]=len(counts)
        self.phase="complete"
        return FrameResult(tuple(counts),dict(self.snapshot),self.info,previous,
            {"t_setup_ns":start_wait-start_setup,"t_wait_ns":end_wait-start_wait,
             "t_read_ns":end_read-start_read})
