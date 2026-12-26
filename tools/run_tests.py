#!/usr/bin/env python3
"""Run PoC checks: SD image build, cycle model, Verilog syntax sanity
(module/endmodule, begin/end, case/endcase balance; no tabs).
If iverilog is present, also compile and run tb_poc.v for real."""
import os, re, shutil, subprocess, sys
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(ROOT)
subprocess.run([sys.executable, "tools/make_sd_image.py", "poc_sd.img"], check=True)
subprocess.run([sys.executable, "tools/cycle_model.py"], check=True)
for d in ("rtl", "tb"):
    for f in sorted(os.listdir(d)):
        if not f.endswith(".v"): continue
        src = open(os.path.join(d, f)).read()
        src_nc = re.sub(r"//.*", "", src)
        for a, b in [("module", "endmodule"), ("begin", "end"),
                     ("case", "endcase"), ("function", "endfunction"),
                     ("task", "endtask")]:
            na = len(re.findall(rf"\b{a}\b", src_nc))
            nb = len(re.findall(rf"\b{b}\b", src_nc))
            # 'end' also closes case/function/task via endcase etc handled
            # by word boundary; begin/end must balance on its own
            assert na == nb, f"{f}: {a}={na} {b}={nb}"
        assert "\t" not in src, f"{f}: tabs"
        print(f"syntax {d}/{f}: ok ({len(src.splitlines())} lines)")
if shutil.which("iverilog"):
    # piranha_tile/cluster first (Icarus declaration order), -g2005
    rtl = ["rtl/piranha_tile.v", "rtl/piranha_cluster.v"] + [
        os.path.join("rtl", f) for f in sorted(os.listdir("rtl"))
        if f not in ("piranha_tile.v", "piranha_cluster.v")]
    for tb in ("tb_poc", "tb_chat"):
        subprocess.run(["iverilog", "-g2005", "-o", tb] + rtl +
                       [f"tb/{tb}.v"], check=True)
        subprocess.run(["vvp", tb], check=True)
else:
    print("iverilog not found: Verilog TB not run, cycle model is the evidence")
print("ALL POC CHECKS PASS")
