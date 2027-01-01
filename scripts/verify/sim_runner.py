"""D-07 XSim runner. All source paths are relative to repository root."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time

SUITES = ("a","b","c","system")
SEEDS = (7,42,2026)
DUT = {"mb_top","axi_lite_regs","render_ctrl","coord_gen","task_scheduler",
       "mandelbrot_core","result_arbiter","result_fifo","result_sink"}
MODULE = re.compile(r"\bmodule\s+(?:automatic\s+|static\s+)?([A-Za-z_]\w*)\b")
SUMMARY = re.compile(r"^PASS suite=(\S+) case=(\S+) seed=(\S+) expected=(\d+) observed=(\d+) errors=(\d+)(?:\s+.*)?$")
FAIL = re.compile(r"^\s*(?:FAIL\b|(?:ERROR|FATAL)\s*[:\[]|Fatal:|Error:)",re.I)

class SimulationError(Exception):
    def __init__(self,stage,message,status="FAIL"):
        self.stage,self.status=stage,status
        super().__init__(message)

def strip_comments(text):
    # Preserve newlines and strings while removing comments.
    return re.sub(r'"(?:\\.|[^"\\])*"|/\*.*?\*/|//[^\n]*',
                  lambda m:m[0] if m[0].startswith('"') else "\n"*m[0].count("\n")+" ",
                  text,flags=re.S)

def inspect_sources(root,suite):
    root=Path(root).resolve()
    if suite not in SUITES: raise SimulationError("preflight","unknown suite")
    manifest=root/"sim"/"testbench"/suite/"files.f"
    if not manifest.is_file():
        raise SimulationError("preflight",f"missing {manifest.relative_to(root)}","NOT_RUN")
    sources=[]; modules={}; tops=[]
    for lineno,line in enumerate(manifest.read_text(encoding="utf-8-sig").splitlines(),1):
        line=line.strip()
        if not line or line.startswith(("#","//")): continue
        file=Path(line)
        if file.is_absolute() or ".." in file.parts or file.suffix.lower() not in (".v",".sv"):
            raise SimulationError("preflight",f"invalid source line {lineno}: {line}")
        path=(root/file).resolve()
        if not path.is_relative_to(root) or not path.is_file():
            raise SimulationError("preflight",f"missing or external source: {line}","NOT_RUN")
        if path in sources: raise SimulationError("preflight",f"duplicate source: {line}")
        src=strip_comments(path.read_text(encoding="utf-8-sig"))
        # Remove strings before scanning module declarations.
        names=MODULE.findall(re.sub(r'"(?:\\.|[^"\\])*"'," ",src))
        if not names: raise SimulationError("preflight",f"no module in {line}")
        for name in names:
            if name in modules: raise SimulationError("preflight",f"duplicate module {name}")
            modules[name]=path
            if suite=="system":
                rel=path.relative_to(root)
                if name in DUT and rel.parts[0]!="rtl":
                    raise SimulationError("preflight",f"substitute DUT {name} in {rel}")
                if "stub" in rel.parts or name.startswith("stub_"):
                    # Only explicit D-side AXI BFM or memory model helpers.
                    allowed=(rel.parts[:3]==("sim","stub","d") and
                             any(s in name.lower() for s in ("axi","bfm","memory","bram")))
                    if not allowed: raise SimulationError("preflight",f"illegal system stub {name}")
        if path.stem.startswith("tb_") and path.stem in names:
            tops.append(path.stem)
        sources.append(path)
    if not tops: raise SimulationError("preflight","no testbench top")
    if suite=="system" and (DUT-set(modules) or "tb_mb_system" not in tops):
        raise SimulationError("preflight","system requires all real DUT modules and tb_mb_system","NOT_RUN")
    return sources,tops

def parse_summary(log,suite):
    summaries=[]
    for line in log.splitlines():
        line=line.strip()
        if FAIL.match(line) or re.search(r"\bFAIL suite=",line):
            raise SimulationError("run",f"failure marker: {line}")
        if line.startswith("PASS suite="):
            m=SUMMARY.fullmatch(line)
            if not m: raise SimulationError("summary",f"malformed summary: {line}")
            s,case,seed,e,o,err=m.groups()
            if s!=suite or int(e)<=0 or int(e)!=int(o) or int(err)!=0:
                raise SimulationError("summary",f"invalid counts/suite: {line}")
            summaries.append(dict(case=case,seed=seed,expected=int(e),observed=int(o),errors=int(err)))
    if not summaries: raise SimulationError("summary","missing PASS summary")
    return summaries

def execute(command,cwd,timeout):
    # Windows 的批次檔會把未加引號的等號拆開，讓 XSim 收不到完整參數。
    if os.name == "nt" and command[0] == "cmd.exe" and "-testplusarg" in command:
        command = " ".join(
            f'"{arg}"' if "=" in arg else subprocess.list2cmdline([arg])
            for arg in command
        )
    try:
        p=subprocess.run(command,cwd=cwd,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,
                         text=True,errors="replace",timeout=timeout)
        return p.returncode,p.stdout,False
    except subprocess.TimeoutExpired as exc:
        out=exc.stdout or ""
        if isinstance(out,bytes): out=out.decode("utf-8",errors="replace")
        return None,out,True

def tool_command(path):
    # Vivado Windows launchers are .bat files; direct command invocation is
    # handled by CreateProcess/cmd. Use an explicit cmd wrapper for batch.
    if os.name=="nt" and str(path).lower().endswith((".bat",".cmd")):
        return ["cmd.exe","/d","/c",str(path)]
    return [str(path)]

def run_sim(root,suite,seed,long=False,output=None,timeout=120,*,runner=execute,lookup=shutil.which):
    root=Path(root).resolve()
    out=Path(output).resolve() if output else root.parent/(root.name+"-sim")/suite/str(seed)/str(time.time_ns())
    if out.exists() and any(out.iterdir()):
        raise SimulationError("preflight",f"output not empty: {out}")
    out.mkdir(parents=True,exist_ok=True)
    record={"source":"real RTL simulation","suite":suite,"seed":seed,"long":long,
            "commands":[],"tops":[],"status":"NOT_RUN","output":str(out)}
    def save(): (out/"report.json").write_text(json.dumps(record,indent=2)+"\n",encoding="utf-8")
    def command(stage,argv,cwd,expected_failure=None):
        item={"stage":stage,"argv":argv,"cwd":str(cwd)}
        record["commands"].append(item)
        try: code,log,timed=runner(argv,cwd,timeout)
        except OSError as exc:
            item["error"]=str(exc); raise SimulationError(stage,str(exc),"NOT_RUN") from exc
        path=out/f"{len(record['commands']):02d}-{stage}.log"
        path.write_text(log,encoding="utf-8")
        item.update(exit_code=code,timed_out=timed,log=path.name)
        if timed: raise SimulationError(stage,"timeout")
        if expected_failure:
            # 只有監測器指出預期的第一個錯誤才算成功，工具崩潰或其他失敗不能抵銷。
            failures = [line for line in log.splitlines() if FAIL.match(line.strip())]
            marker = f"FAIL suite=system reason={expected_failure} "
            if not failures or not failures[0].startswith(marker) or "PASS suite=" in log:
                raise SimulationError(stage, f"expected rejection: {expected_failure}")
            item["rejected_as_expected"] = expected_failure
            return log
        if code!=0: raise SimulationError(stage,f"exit code {code}")
        if any(FAIL.match(line.strip()) for line in log.splitlines()):
            raise SimulationError(stage,"failure marker in output")
        return log
    try:
        sources,tops=inspect_sources(root,suite)
        tools={name:lookup(name) for name in ("xvlog","xelab","xsim")}
        missing=[name for name,path in tools.items() if not path]
        record["sources"]=[str(p.relative_to(root)) for p in sources]
        record["selected_tops"]=tops
        if missing: raise SimulationError("tools","missing "+", ".join(missing),"NOT_RUN")
        if suite == "system":
            import random
            from scripts.verify.run import SHAPES, GridConfig, frame_vectors, generate_grid12
            vectors = out / "vectors"
            generate_grid12(vectors / "grid12")
            cases = dict(SHAPES)
            if long:
                # 只改起點及迭代上限，讓每個種子都有可回放的非方形圖。
                rng = random.Random(seed)
                sample = GridConfig(17, 13, rng.randint(-1500000, 0),
                                    rng.randint(-1000000, 0), 65536, 65536,
                                    rng.randint(16, 64))
                cases["sample"] = sample
                (vectors / "sample.hex").write_text(
                    f"{sample.x_min & 0xffffff:06x} {sample.y_min & 0xffffff:06x} {sample.max_iter:06x}\n",
                    encoding="ascii")
            record["vectors"] = {}
            for name, config in cases.items():
                record["vectors"][name] = frame_vectors(vectors / name, config,
                                                        check=name == "grid12")
        # Do not claim seeded/long validation for a fixed directed TB.
        for top in tops:
            src=next(p for p in sources if p.stem==top)
            text=src.read_text(encoding="utf-8-sig")
            supports_seed=bool(re.search(r'\$(?:value|test)\$plusargs\s*\(\s*"SEED(?:=|")',text))
            supports_long=bool(re.search(r'\$(?:value|test)\$plusargs\s*\(\s*"LONG(?:=|")',text))
            if long and (not supports_long or not supports_seed):
                raise SimulationError("preflight",f"{top} has no SEED/LONG plusarg contract","NOT_RUN")
        for path in sources:
            argv=tool_command(tools["xvlog"])+(["--sv"] if path.suffix.lower()==".sv" else [])+[str(path)]
            command("compile",argv,out)
        for top in tops:
            command("elaborate",tool_command(tools["xelab"])+[top,"-s",top+"_snapshot"],out)
            # Forward seed only if the TB consumes it. Existing fixed tests stay N/A.
            src=next(p for p in sources if p.stem==top)
            content=src.read_text(encoding="utf-8-sig")
            seeded=bool(re.search(r'\$value\$plusargs\s*\(\s*"SEED=',content))
            argv=tool_command(tools["xsim"])+[top+"_snapshot","-runall"]
            # 真核預設只跑定向案例，隨機點另開一次模擬，避免把固定案例當成種子覆蓋。
            if suite == "b" and top == "tb_mandelbrot_core":
                from scripts.verify.run import random_suite
                directed = command("directed", argv.copy(), out)
                record["directed"] = parse_summary(directed, suite)
                record["points"] = random_suite(out / "points", seed)
                argv += ["-testplusarg", "POINTS=points/points.csv"]
            if seeded: argv+=["-testplusarg",f"SEED={seed}"]
            if long: argv+=["-testplusarg","LONG"]
            log=command("run",argv,out)
            summaries=parse_summary(log,suite)
            if seeded and not any(str(seed) in s["seed"].split(",") for s in summaries):
                raise SimulationError("summary",f"{top}: requested seed missing in summary")
            record["tops"].append({"top":top,"seed_applied":seeded,"summaries":summaries})
            if suite == "system" and top == "tb_mb_system":
                for fault in ("DUPLICATE_ID", "MISSING_ID", "VALUE_MISMATCH", "ID_RANGE", "TIMEOUT"):
                    command(f"inject-{fault}", argv + ["-testplusarg", f"INJECT={fault}"],
                            out, expected_failure=fault)
        record["status"]="PASS"
    except SimulationError as exc:
        record.update(status=exc.status,stage=exc.stage,detail=str(exc))
    except (OSError,ValueError) as exc:
        record.update(status="FAIL",stage="preflight",detail=str(exc))
    save()
    return record

def cli(args,root):
    try:
        record=run_sim(root,args.suite,args.seed,args.long,args.output,args.timeout)
    except (SimulationError,OSError) as e:
        print(f"FAIL suite={args.suite} seed={args.seed} {e}")
        return 1
    status=record["status"]
    if status=="PASS":
        n=len(record["tops"])
        print(f"PASS suite={args.suite} case=runner seed={args.seed} expected={n} observed={n} errors=0")
        print("Note: fixed directed tests report seed=N/A; see per-top summaries.")
    else:
        print(f"{status} suite={args.suite} seed={args.seed} stage={record.get('stage')} {record.get('detail')}")
    print(f"Evidence: {record['output']}")
    return {"PASS":0,"FAIL":1,"NOT_RUN":2}[status]
