#!/usr/bin/env python3
"""Build a raw SD image for the CPU/OS-free Piranha PoC board.

Layout (512-byte sectors, no filesystem):
  sector 0            header "PIR1" + region pointers (see boot_dma.v)
  sectors 1..9        tiny-model weight blob, 4256 B (model/weights.hex,
                      tools/tiny_model.py; FP4 weights + FP8 embedding
                      + int16 biases, per-tile layout)
  sectors 10..13      font, 128 glyphs x 16 rows x 1 byte (8x16)
  sector 14           tokentab, 256 B detokenise table
  sector 15           task table (initially empty: "TASK" + count 0)
  sectors 16..23      memory region A (.md generation 1 template)
  sectors 24..31      memory region B (inactive generation, zeros)
  sectors 32..39      append log (zeros; first entry appended in sim)
Usage: make_sd_image.py [out.img] [weights_sectors]
Also writes out.hex (one byte per line) for the Verilog testbench.
"""
import os, struct, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tiny_model import load_blob

SECTOR = 512

def glyph(ch):
    """Placeholder 8x16 glyph: border + character-code bits.
    Replace with a real font by dropping 2048 bytes into the image;
    the board neither knows nor cares."""
    rows = [0xFF]
    for r in range(14):
        bit = (ch >> (r % 7)) & 1
        rows.append(0x81 | (0x3C if bit else 0x00) | ((ch & 0x0F) << 2 if r % 3 == 0 else 0))
    rows.append(0xFF)
    return bytes(rows)

def build(weights_sectors=9, model_id=2, eos=0):
    weights_sector = 1
    font_sector = weights_sector + weights_sectors
    tok_sector = font_sector + 4
    img = bytearray(40 * SECTOR)  # fixed map through append log 32..39
    header = struct.pack("<4sIII I BBH", b"PIR1", weights_sector,
                         weights_sectors, font_sector, tok_sector,
                         model_id, eos, 512)
    img[0:len(header)] = header
    blob = load_blob()                                  # real tiny model
    assert len(blob) <= weights_sectors * SECTOR
    img[weights_sector * SECTOR:weights_sector * SECTOR + len(blob)] = blob
    for ch in range(128):
        img[font_sector * SECTOR + ch * 16: font_sector * SECTOR + ch * 16 + 16] = glyph(ch)
    for t in range(256):                               # identity printable
        img[tok_sector * SECTOR + t] = t if 32 <= t < 127 else 0x20
    # task table: initially empty
    img[15*SECTOR:15*SECTOR+8] = b"TASK" + struct.pack("<I", 0)
    # memory region A: generation 1 template .md
    tpl = b"# BareMetalMind memory\n"
    hdr = b"MDM1" + struct.pack("<IIH", 1, len(tpl), sum(tpl) & 0xFFFF)
    img[16*SECTOR:16*SECTOR+len(hdr)] = hdr
    img[17*SECTOR:17*SECTOR+len(tpl)] = tpl
    return bytes(img)

if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "poc_sd.img"
    wsec = int(sys.argv[2]) if len(sys.argv) > 2 else 9
    img = build(wsec)
    open(out, "wb").write(img)
    open(out + ".hex", "w").write("\n".join(f"{b:02x}" for b in img) + "\n")
    print(f"{out}: {len(img)} bytes, {len(img)//SECTOR} sectors, weights {wsec} sectors")
