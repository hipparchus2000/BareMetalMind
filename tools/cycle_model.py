#!/usr/bin/env python3
"""Python mirror of the PoC: SD boot header parse, PS/2 frame decode,
line editor, and exact-arithmetic tiny-model generation (the same
FP4xFP8 tile arithmetic the Verilog Piranha cluster performs; see
tools/tiny_model.py). The Verilog testbenches check the same
expectations in real simulation; keep the two in step."""
import struct, sys
sys.path.insert(0, __file__.rsplit("/", 1)[0])
from make_sd_image import build, SECTOR
from tiny_model import generate_exact, load_blob

SCAN = {"h": 0x33, "i": 0x43, "enter": 0x5A, "backspace": 0x66}
DECODE = {v: k for k, v in SCAN.items() if len(k) == 1}

def ps2_frame(code):
    bits = [0] + [(code >> i) & 1 for i in range(8)]
    bits.append(1 - (bin(code).count("1") % 2))       # odd parity
    bits.append(1)
    return bits

def ps2_decode(frames):
    out = []
    for f in frames:
        assert f[0] == 0 and f[10] == 1
        code = sum(f[1 + i] << i for i in range(8))
        assert (bin(code).count("1") + f[9]) % 2 == 1, "parity"
        if code == 0x5A: out.append("\n")
        elif code == 0x66: out.append("\b")
        elif code in DECODE: out.append(DECODE[code])
    return "".join(out)

def boot(img):
    assert img[0:4] == b"PIR1"
    w_sec, w_n, f_sec, t_sec = struct.unpack("<IIII", img[4:20])
    model_id, eos = img[20], img[21]
    weights = img[w_sec*SECTOR:(w_sec+w_n)*SECTOR]
    font = img[f_sec*SECTOR:(f_sec+4)*SECTOR]
    tok = img[t_sec*SECTOR:t_sec*SECTOR+256]
    return dict(weights=weights, font=font, tok=tok, eos=eos,
                model_id=model_id)

class Terminal:
    def __init__(self): self.fb = [[" "]*80 for _ in range(30)]; self.col = self.row = 0
    def put(self, ch):
        if ch == "\n": self.col, self.row = 0, min(29, self.row + 1); return
        self.fb[self.row][self.col] = ch; self.col += 1
    def text(self, row): return "".join(self.fb[row]).rstrip()

def vga_counts():
    h_total, v_total = 800, 525
    hsync_low = sum(1 for x in range(h_total) if 656 <= x < 752)
    vsync_low_lines = sum(1 for y in range(v_total) if 490 <= y < 492)
    return dict(frame_pixels=h_total*v_total, hsync_low=hsync_low,
                vsync_low_lines=vsync_low_lines, active=640*480)

def run():
    img = build()
    b = boot(img)
    blob = load_blob()
    assert len(b["weights"]) == 4608 and len(b["font"]) == 2048
    assert b["weights"][:len(blob)] == blob and b["model_id"] == 2
    assert b["eos"] == 0 and b["tok"][ord("A")] == ord("A")
    typed = ps2_decode([ps2_frame(SCAN[c]) for c in "hi"] +
                       [ps2_frame(SCAN["enter"])])
    assert typed == "hi\n", typed
    term = Terminal()
    for ch in "BAREMETALMIND - NO CPU, NO OS": term.put(ch)
    term.put("\n"); term.put(">"); term.put(" ")
    line = ""
    for ch in typed:
        if ch == "\n": break
        line += ch; term.put(ch)
    term.put("\n")
    answer = generate_exact(line, blob)     # real model, exact tile arith
    for ch in answer:
        term.put(chr(b["tok"][ord(ch)]))
    assert term.text(0) == "BAREMETALMIND - NO CPU, NO OS", term.text(0)
    assert term.text(1) == "> hi", term.text(1)
    assert term.text(2) == "hello jeff.", term.text(2)
    tokens = len(answer) + 1                # + EOS
    descriptors = 4 + 22 * tokens           # DMA_W init + 22/token
    assert descriptors == 268, descriptors
    v = vga_counts()
    assert v == dict(frame_pixels=420000, hsync_low=96,
                     vsync_low_lines=2, active=307200), v
    print("boot: weights 4608 B (blob 4256 B), font 2048 B, tok 256 B")
    print(f"ps2 typed {typed!r}; framebuffer rows:")
    for r in range(3): print(f"  {term.text(r)!r}")
    print(f"descriptors {descriptors}, tokens {tokens} incl EOS")
    print(f"vga {v}")
    print("CYCLE MODEL PASS")

if __name__ == "__main__":
    run()
