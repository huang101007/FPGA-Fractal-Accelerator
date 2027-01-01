"""D-07 deterministic runner self-tests. No actual XSim is implied."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from scripts.verify.sim_runner import inspect_sources,parse_summary,run_sim,SimulationError

GOOD="PASS suite=b case=directed seed=N/A expected=14 observed=14 errors=0\n"
class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.tmp=TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name)
        self.write("rtl/core.v","module core; endmodule\n")
        self.write("sim/testbench/b/tb_core.sv","module tb_core; endmodule\n")
        self.write("sim/testbench/b/files.f","rtl/core.v\nsim/testbench/b/tb_core.sv\n")
    def write(self,rel,text):
        p=self.root/rel
        p.parent.mkdir(parents=True,exist_ok=True)
        p.write_text(text,encoding="utf-8")
    def run_fake(self,log=GOOD,exit_code=0,timed=False,missing=False,**kwargs):
        def execute(argv,cwd,timeout):
            self.assertNotEqual(cwd,self.root)
            if "xsim" in argv[0]:
                return exit_code,log,timed
            return 0,"",False
        return run_sim(self.root,"b",7,output=self.root/"out",
                       lookup=lambda n:None if missing else n,runner=execute,**kwargs)
    def test_clean_preflight(self):
        sources,tops=inspect_sources(self.root,"b")
        self.assertEqual(len(sources),2)
        self.assertEqual(tops,["tb_core"])
    def test_good_run_and_commands(self):
        r=self.run_fake()
        self.assertEqual(r["status"],"PASS")
        self.assertEqual([c["stage"] for c in r["commands"]],
                         ["compile","compile","elaborate","run"])
        self.assertIn("--sv",r["commands"][1]["argv"])
        self.assertTrue((self.root/"out/report.json").exists())
    def test_fail_marker(self):
        self.assertEqual(self.run_fake(log="FAIL suite=b case=bad\n"+GOOD)["status"],"FAIL")
    def test_missing_summary(self):
        self.assertEqual(self.run_fake(log="done")["status"],"FAIL")
    def test_wrong_count(self):
        self.assertEqual(self.run_fake(log=GOOD.replace("observed=14","observed=13"))["status"],"FAIL")
    def test_timeout(self):
        r=self.run_fake(timed=True)
        self.assertEqual(r["status"],"FAIL")
        self.assertTrue(r["commands"][-1]["timed_out"])
    def test_fail_exit_even_with_pass(self):
        self.assertEqual(self.run_fake(exit_code=1)["status"],"FAIL")
    def test_missing_tool(self):
        r=self.run_fake(missing=True)
        self.assertEqual(r["status"],"NOT_RUN")
        self.assertFalse(r["commands"])
    def test_missing_source(self):
        (self.root/"rtl/core.v").unlink()
        self.assertEqual(self.run_fake()["status"],"NOT_RUN")
    def test_duplicate_module(self):
        self.write("sim/testbench/b/tb_core.sv","module core; endmodule\nmodule tb_core; endmodule")
        self.assertEqual(self.run_fake()["status"],"FAIL")
    def test_system_reject_stub_dut(self):
        self.write("sim/testbench/system/files.f","sim/stub/d/mb_top.sv")
        self.write("sim/stub/d/mb_top.sv","module mb_top; endmodule")
        with self.assertRaisesRegex(SimulationError,"substitute DUT"):
            inspect_sources(self.root,"system")
    def test_long_without_seed_contract(self):
        self.assertEqual(self.run_fake(long=True)["status"],"NOT_RUN")
    def test_malformed_summary_and_empty(self):
        for log in (GOOD.replace("expected=14","expected=0").replace("observed=14","observed=0"),
                    GOOD.replace("errors=0","errors=1"),"PASS suite=b case=x"):
            with self.subTest(log=log), self.assertRaises(SimulationError):
                parse_summary(log,"b")
    def test_no_overwrite_existing_evidence(self):
        self.write("out/old.log","previous")
        with self.assertRaises(SimulationError):
            self.run_fake()
        self.assertEqual((self.root/"out/old.log").read_text(),"previous")
    def test_seeded_long(self):
        self.write("sim/testbench/b/tb_core.sv",'module tb_core; initial begin if ($value$plusargs("SEED=%d", seed)) begin end if ($test$plusargs("LONG")) begin end end endmodule')
        r=self.run_fake(log=GOOD.replace("seed=N/A","seed=7"),long=True)
        self.assertEqual(r["status"],"PASS")
        self.assertIn("SEED=7",r["commands"][-1]["argv"])
        self.assertIn("LONG",r["commands"][-1]["argv"])
if __name__=="__main__":
    unittest.main()
