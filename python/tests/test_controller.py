"""D-06: fake MMIO / deterministic clock only. No real FPGA or AXI evidence."""
import json
import unittest
from dataclasses import asdict

from python.baseline.fixed_ref import GridConfig, iter_grid
from python.rendering.controller import (
    Controller, ControllerError, DeviceInfo, ABI_VALUE, ABI, INFO, CMD,
    STATUS, ERROR, WIDTH, HEIGHT, X_MIN, Y_MIN, X_STEP, Y_STEP, MAX_ITER, MODE,
    ISSUED, COMPLETED, CYCLES, SCHED_STALLS, FIFO_FULL, OUT_STALLS,
    START, SOFT_RESET, CLEAR_ERROR, BUSY, DONE, ALL_ISSUED, HAS_ERROR,
)

GRID12 = GridConfig(4,3,-2097152,-1048576,1048576,1048576,8)
EXPECTED = (1,3,8,2,8,8,8,3,1,3,8,2)
CONFIG_OFFSETS = (WIDTH,HEIGHT,X_MIN,Y_MIN,X_STEP,Y_STEP,MAX_ITER,MODE)
REJECTIONS = (
    ({"width":0},3), ({"height":0},3), ({"width":4097},3),
    ({"height":4097},3), ({"width":257,"height":256},3),
    ({"max_iter":0},4), ({"width":2,"x_min":3*1048576,"x_step":1},5),
    ({"height":2,"y_min":-3*1048576,"y_step":-1},5),
)


class FakeClock:
    def __init__(self):
        self.now=0
    def clock_ns(self):
        return self.now
    def sleep(self,seconds):
        self.now+=max(1,round(seconds*1e9))


class FakeMMIO:
    """Register-level fake, NOT RTL and not a cycle-accurate AXI BFM.

    Only full-word transactions used by the controller are supported.
    RAM is preserved across reset and rejection. Fake counts come from
    the independent fixed model, so this tests control, not arithmetic.
    """
    def __init__(self,clock,scenario="instant",*,info=DeviceInfo(),abi=ABI_VALUE):
        self.clock=clock
        self.scenario=scenario
        self.info=info
        self.abi=abi
        self.log=[]
        self.ram=[0xDEAD]*65536
        self.starts=0
        self.ready_at=None
        self.pending=None
        self._reset()

    def _reset(self):
        self.reg={offset:0 for offset in CONFIG_OFFSETS}
        self.status=0
        self.error=0
        self.issued=0
        self.completed=0
        self.cycles=0
        self.ready_at=None
        self.pending=None

    def _log(self,window,op,offset,value,resp="OKAY"):
        self.log.append(dict(time_ns=self.clock.clock_ns(),window=window,
                             op=op,offset=offset,value=value,response=resp))

    def _latch(self,code):
        if not self.error:
            self.error=code

    def _update(self):
        if self.status&BUSY and self.ready_at is not None and self.clock.clock_ns()>=self.ready_at:
            self._complete()

    def _complete(self):
        if self.pending is None:
            raise AssertionError("fake completion without pending frame")
        config=self.pending
        self.ram[:config.pixels]=[r[3] for r in iter_grid(config)]
        if self.scenario=="bad_word":
            self.ram[0]|=1<<16
        self.issued=config.pixels
        self.completed=config.pixels-(self.scenario=="count_mismatch")
        self.cycles=123
        self.status=DONE|ALL_ISSUED
        self.ready_at=None
        self.pending=None

    def _config(self):
        r=self.reg
        def signed(v):
            return v-(1<<24) if v&(1<<23) else v
        return GridConfig(r[WIDTH],r[HEIGHT],signed(r[X_MIN]),signed(r[Y_MIN]),
                          signed(r[X_STEP]),signed(r[Y_STEP]),r[MAX_ITER],self.info.W)

    def read(self,offset):
        self._update()
        if self.scenario=="io_error" and self.starts and offset==STATUS:
            self._log("CTRL","read",offset,None,"NO_RESPONSE")
            raise OSError("fake MMIO no response")
        values={ABI:self.abi,INFO:self.info.word,STATUS:self.status|(HAS_ERROR if self.error else 0),
                ERROR:self.error,ISSUED:self.issued,COMPLETED:self.completed,CYCLES:self.cycles,
                CYCLES+4:0,SCHED_STALLS:0,SCHED_STALLS+4:0,FIFO_FULL:0,FIFO_FULL+4:0,
                OUT_STALLS:0,OUT_STALLS+4:0,**self.reg}
        for i in range(self.info.N):
            base=0x100+0x20*i
            for step,val in ((0,self.issued if i==0 else 0),(4,0),(8,0),(12,0),(16,0)):
                values[base+step]=val
        if offset==CMD:
            values[offset]=0
        if offset not in values:
            self._log("CTRL","read",offset,0,"SLVERR")
            raise OSError("SLVERR")
        word=values[offset]
        if self.scenario=="readback_mismatch" and offset==WIDTH and word:
            word^=1
        self._log("CTRL","read",offset,word)
        return word

    def write(self,offset,value):
        self._update()
        if offset!=CMD and offset not in self.reg:
            self._log("CTRL","write",offset,value,"SLVERR")
            raise OSError("SLVERR")
        self._log("CTRL","write",offset,value)
        cmd=value&255
        if offset==CMD and cmd==0:
            return
        if self.status&BUSY:
            self._latch(1)
            return
        if offset in self.reg:
            mask=0xFFFFFF if offset in (X_MIN,Y_MIN,X_STEP,Y_STEP) else 1 if offset==MODE else 0xFFFF
            self.reg[offset]=value&mask
            return
        if cmd==SOFT_RESET:
            self._reset()
        elif cmd==CLEAR_ERROR:
            self.error=0
        elif cmd!=START:
            self._latch(2)
        elif not self.error:
            try:
                cfg=self._config()
            except ValueError as exc:
                msg=str(exc)
                self._latch(3 if msg.startswith(("width ","height ","pixel count ")) else
                            4 if msg.startswith("max_iter ") else 5)
                return
            self.starts+=1
            if self.scenario=="stale_error":
                self._latch(5)
                return
            self.pending=cfg
            self.issued=self.completed=0
            self.cycles=0
            self.status=BUSY
            if self.scenario in ("never_done","io_error"):
                self.ready_at=None
            elif self.scenario=="delayed":
                self.ready_at=self.clock.clock_ns()+3_000_000
            else:
                self._complete()

    def bram_read(self,offset):
        self._update()
        if self.status&BUSY or offset%4 or not 0<=offset<0x40000:
            raise OSError("illegal BRAM read")
        value=self.ram[offset//4]
        self._log("BRAM","read",offset,value)
        return value


class FakeBRAM:
    def __init__(self,dev):
        self.dev=dev
    def read(self,offset):
        return self.dev.bram_read(offset)


def make(scenario="instant",**kwargs):
    clock=FakeClock()
    dev=FakeMMIO(clock,scenario,**kwargs)
    ctrl=Controller(dev,FakeBRAM(dev),clock_ns=clock.clock_ns,sleep=clock.sleep)
    return dev,ctrl,clock


def writes(dev):
    return [(x["offset"],x["value"]) for x in dev.log if x["op"]=="write"]


def bram_reads(dev):
    return [x for x in dev.log if x["window"]=="BRAM"]


def direct_config(dev,cfg):
    for offset,key in zip(CONFIG_OFFSETS,("width","height","x_min","y_min","x_step","y_step","max_iter","mode")):
        dev.write(offset,cfg.get(key,0)&0xFFFFFFFF)


class ControllerTests(unittest.TestCase):
    def assert_rejected(self,dev,ctrl,code,**opts):
        with self.assertRaises(ControllerError) as cm:
            ctrl.run(GRID12,**opts)
        self.assertEqual(cm.exception.code,code)
        self.assertEqual(bram_reads(dev),[])
        self.assertTrue(cm.exception.recovery)
        return cm.exception

    def test_grid12_immediate_done_and_exact_transactions(self):
        dev,ctrl,_=make()
        result=ctrl.run(GRID12,reset=True)
        self.assertEqual(result.counts,EXPECTED)
        self.assertEqual((result.snapshot["status"],result.snapshot["error"],
                          result.snapshot["issued"],result.snapshot["completed"]),(6,0,12,12))
        self.assertEqual([x["offset"] for x in bram_reads(dev)],list(range(0,48,4)))
        self.assertEqual(writes(dev),[(0,2),(0x10,4),(0x14,3),(0x18,0xE00000),
            (0x1C,0xF00000),(0x20,0x100000),(0x24,0x100000),(0x28,8),(0x2C,0),(0,1)])
        self.assertEqual(dev.log[0]["offset"],0x58)
        self.assertEqual(dev.log[1]["value"],0x00801801)
        self.assertEqual(dev.starts,1)

    def test_delayed_done(self):
        dev,ctrl,clock=make("delayed")
        result=ctrl.run(GRID12,timeout_s=.01)
        self.assertEqual(result.counts,EXPECTED)
        self.assertEqual(clock.now,3_000_000)
        self.assertIn(BUSY,[x["value"] for x in dev.log if x["offset"]==STATUS and x["op"]=="read"])
        self.assertEqual(dev.starts,1)

    def test_restart_without_reset(self):
        dev,ctrl,_=make("delayed")
        ctrl.run(GRID12,reset=True)
        start_index=len(dev.log)
        r=ctrl.run(GridConfig(1,1,0,0,0,0,8),timeout_s=.01)
        self.assertEqual(r.counts,(8,))
        self.assertEqual(r.previous["status"],6)
        self.assertEqual(r.snapshot["completed"],1)
        self.assertEqual(dev.starts,2)
        newlog=dev.log[start_index:]
        self.assertEqual([(x["offset"],x["value"]) for x in newlog if x["op"]=="write" and x["offset"]==CMD],[(CMD,START)])
        self.assertEqual([x["offset"] for x in newlog if x["window"]=="BRAM"],[0])

    def test_abi_mismatch_no_write(self):
        dev,ctrl,_=make(abi=0xBAD)
        self.assert_rejected(dev,ctrl,"ABI_MISMATCH")
        self.assertEqual(writes(dev),[])

    def test_info_mismatch_no_write(self):
        dev,ctrl,_=make(info=DeviceInfo(N=2))
        self.assert_rejected(dev,ctrl,"INFO_MISMATCH")
        self.assertEqual(writes(dev),[])

    def test_busy_no_write(self):
        dev,ctrl,_=make()
        dev.status=BUSY
        self.assert_rejected(dev,ctrl,"DEVICE_BUSY",reset=True)
        self.assertEqual(writes(dev),[])

    def test_old_done_new_error_no_old_bram(self):
        dev,ctrl,_=make("stale_error")
        dev.status=DONE|ALL_ISSUED
        dev.issued=dev.completed=12
        err=self.assert_rejected(dev,ctrl,"DEVICE_ERROR")
        self.assertEqual(err.snapshot["error"],5)
        self.assertEqual(err.snapshot["status"],14)
        self.assertEqual(writes(dev).count((CMD,START)),1)
        self.assertEqual(writes(dev).count((CMD,CLEAR_ERROR)),0)

    def test_count_mismatch(self):
        dev,ctrl,_=make("count_mismatch")
        err=self.assert_rejected(dev,ctrl,"COUNT_MISMATCH")
        self.assertEqual(err.snapshot["completed"],11)

    def test_readback_mismatch_no_start(self):
        dev,ctrl,_=make("readback_mismatch")
        self.assert_rejected(dev,ctrl,"READBACK_MISMATCH")
        self.assertNotIn((CMD,START),writes(dev))

    def test_timeout_with_progress_no_retry_or_reset(self):
        dev,ctrl,clock=make("never_done")
        err=self.assert_rejected(dev,ctrl,"TIMEOUT",timeout_s=.005,poll_s=.001)
        self.assertEqual(clock.now,5_000_000)
        self.assertTrue(err.snapshot["status"]&BUSY)
        self.assertIn("out_stalls",err.snapshot)
        self.assertEqual([v for o,v in writes(dev) if o==CMD],[START])

    def test_stalled_clock_is_bounded(self):
        dev,_,clock=make("never_done")
        ctrl=Controller(dev,FakeBRAM(dev),clock_ns=clock.clock_ns,sleep=lambda _:None)
        err=self.assert_rejected(dev,ctrl,"TIMEOUT")
        self.assertIn("clock did not advance",err.detail)
        self.assertEqual([v for o,v in writes(dev) if o==CMD],[START])

    def test_read_timeout_no_partial_success(self):
        dev,_,clock=make()
        class SlowBRAM(FakeBRAM):
            def read(self,offset):
                value=super().read(offset)
                clock.sleep(.002)
                return value
        ctrl=Controller(dev,SlowBRAM(dev),clock_ns=clock.clock_ns,sleep=clock.sleep)
        with self.assertRaises(ControllerError) as cm:
            ctrl.run(GRID12,read_timeout_s=.001)
        self.assertEqual(cm.exception.code,"READ_TIMEOUT")
        self.assertEqual(cm.exception.snapshot["read_words"],1)
        self.assertEqual(len(bram_reads(dev)),1)

    def test_io_error(self):
        dev,ctrl,_=make("io_error")
        self.assert_rejected(dev,ctrl,"IO_ERROR")
        self.assertEqual([v for o,v in writes(dev) if o==CMD],[START])

    def test_bram_reserved_high_bits(self):
        dev,ctrl,_=make("bad_word")
        with self.assertRaises(ControllerError) as cm:
            ctrl.run(GRID12)
        self.assertEqual(cm.exception.code,"BAD_BRAM_WORD")
        self.assertEqual(cm.exception.snapshot["bad_word"]["id"],0)
        self.assertEqual(len(bram_reads(dev)),1)

    def test_t3_software_prevention(self):
        for change,_ in REJECTIONS:
            with self.subTest(change=change):
                dev,ctrl,_=make()
                with self.assertRaises(ControllerError) as cm:
                    ctrl.run(dict(asdict(GRID12),**change))
                self.assertEqual(cm.exception.code,"INVALID_CONFIG")
                self.assertEqual(dev.log,[])

    def test_t3_device_rejection_and_recovery(self):
        for change,code in REJECTIONS:
            with self.subTest(change=change):
                dev,ctrl,_=make()
                dev.status=DONE|ALL_ISSUED
                dev.completed=dev.issued=12
                dev.ram[0]=99
                direct_config(dev,dict(asdict(GRID12),**change))
                dev.write(CMD,START)
                self.assertEqual(dev.read(ERROR),code)
                self.assertEqual(dev.starts,0)
                self.assertEqual((dev.status,dev.completed,dev.ram[0]),(6,12,99))
                dev.write(CMD,START)
                self.assertEqual(dev.starts,0)
                # Controller explicitly saves old error then clears it, and runs new frame.
                r=ctrl.run(GRID12)
                self.assertEqual(r.previous["error"],code)
                self.assertEqual(r.counts,EXPECTED)
                self.assertIn((CMD,CLEAR_ERROR),writes(dev))

    def test_t3_busy_write_wrong_command_wrong_address(self):
        dev,_,_=make("never_done")
        direct_config(dev,asdict(GRID12))
        dev.write(CMD,START)
        dev.write(WIDTH,1)
        self.assertEqual(dev.read(ERROR),1)
        self.assertEqual(dev.read(WIDTH),4)
        dev.write(CMD,SOFT_RESET)
        self.assertEqual(dev.status,BUSY)
        self.assertEqual(dev.read(ERROR),1)
        other,_,_=make()
        other.write(CMD,3)
        self.assertEqual(other.read(ERROR),2)
        with self.assertRaises(OSError):
            other.write(0x5C,0)
        self.assertEqual(other.read(ERROR),2)
        with self.assertRaises(OSError):
            other.read(0x5C)
        self.assertEqual(other.read(ERROR),2)


def report():
    """Report the same deterministic fake transactions for A-07 handoff."""
    cases={"instant":None,"delayed":None,"stale_error":"DEVICE_ERROR",
           "count_mismatch":"COUNT_MISMATCH","readback_mismatch":"READBACK_MISMATCH",
           "never_done":"TIMEOUT","io_error":"IO_ERROR","bad_word":"BAD_BRAM_WORD",
           "abi_mismatch":"ABI_MISMATCH","info_mismatch":"INFO_MISMATCH"}
    errors=0
    for scenario,expected in cases.items():
        kwargs={"abi":0xBAD} if scenario=="abi_mismatch" else {"info":DeviceInfo(N=2)} if scenario=="info_mismatch" else {}
        dev,ctrl,_=make(scenario,**kwargs)
        if scenario=="stale_error":
            dev.status=DONE|ALL_ISSUED
            dev.issued=dev.completed=12
        try:
            r=ctrl.run(GRID12,reset=scenario=="instant",timeout_s=.005)
            actual=None
            valid=expected is None and r.counts==EXPECTED
            evidence={"counts":r.counts,"snapshot":r.snapshot,"previous":r.previous}
        except ControllerError as exc:
            actual=exc.code
            valid=(actual==expected and not bram_reads(dev)) or (
                actual==expected=="BAD_BRAM_WORD" and len(bram_reads(dev))==1)
            evidence={"snapshot":exc.snapshot,"recovery":exc.recovery,"detail":exc.detail}
        errors+=not valid
        print(json.dumps({"source":"FAKE_MMIO","case":scenario,"expected":expected,
                          "actual":actual,"status":"PASS" if valid else "FAIL",
                          "evidence":evidence,"transactions":dev.log}))
        print(f"{'PASS' if valid else 'FAIL'} fake case={scenario} result={actual or '12 words'}")
    print(f"{'PASS' if errors==0 else 'FAIL'} suite=controller case=fake seed=N/A expected={len(cases)} observed={len(cases)} errors={errors}")
    return int(errors!=0)


if __name__=="__main__":
    import sys
    if "--report" in sys.argv:
        raise SystemExit(report())
    unittest.main()
