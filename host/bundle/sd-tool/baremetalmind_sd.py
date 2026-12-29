#!/usr/bin/env python3
"""BareMetalMind model -> raw SD image builder, verifier, card writer.

Jeff, 29 Dec 2026: BareMetalMind also loads its model off SD, raw
sectors, no FAT -- same approach as Piranha (piranha_sd.py). Stdlib
only; runs on Windows (py launcher) and Raspberry Pi / Linux (python3).
See SD-FORMAT.md. Sector 0's first 24 bytes are byte-identical to the
header rtl/boot_dma.v already parses (magic "PIR1"); bytes 24..511 are
a v1 extension (CRC, exact sizes, DDR capacity, region sectors) that
current RTL ignores. The board build today boots from BRAM ROM
(BOOT_ROM=1) because the SD DAT3/CS ball is unevidenced; this tool and
format are simulation-verified only, no card booted on hardware.
"""
from __future__ import annotations
import argparse, hashlib, os, struct, sys, zlib

SECTOR = 512
FORMAT_VERSION = 1
DEFAULT_DDR_BYTES = 1 << 30          # Tang Mega 138K Dock: 1 GiB DDR3
TINY_BLOB_BYTES = 4256               # current tiny model, model_id 2
MIN_WEIGHTS_SECTORS = 9              # keeps task/mem/log at 15/16/24/32

def _sectors(n): return (n + SECTOR - 1) // SECTOR

def placeholder_glyph(ch):
    """Same placeholder font as tools/make_sd_image.py."""
    rows = [0xFF]
    for r in range(14):
        bit = (ch >> (r % 7)) & 1
        rows.append(0x81 | (0x3C if bit else 0x00)
                    | ((ch & 0x0F) << 2 if r % 3 == 0 else 0))
    rows.append(0xFF)
    return bytes(rows)

def load_weights(path):
    """Accept model/weights.hex (one hex byte per line) or raw .bin."""
    with open(path, "rb") as f:
        data = f.read()
    if path.endswith(".hex"):
        return bytes(int(l, 16) for l in data.decode().splitlines() if l.strip())
    return data

def build_image(weights, *, font=None, model_name="baremetalmind-tiny",
                model_id=2, eos=0, context_len=512,
                ddr_bytes=DEFAULT_DDR_BYTES, source_sha256=None):
    if not weights:
        raise ValueError("empty weights blob")
    if len(weights) > ddr_bytes:
        raise ValueError(f"weights {len(weights)} B exceed DDR capacity "
                         f"{ddr_bytes} B; refused, never truncated")
    if font is None:
        font = b"".join(placeholder_glyph(c) for c in range(128))
    if len(font) != 2048:
        raise ValueError(f"font must be 2048 bytes, got {len(font)}")
    wsec = max(MIN_WEIGHTS_SECTORS, _sectors(len(weights)))
    w_sector, font_sector = 1, 1 + wsec
    tok_sector = font_sector + 4
    task_sector = tok_sector + 1
    mem_a, mem_b, log_sector = task_sector + 1, task_sector + 9, task_sector + 17
    image_sectors = log_sector + 8
    img = bytearray(image_sectors * SECTOR)
    # bytes 0..23: existing PIR1 header, unchanged (boot_dma.v)
    struct.pack_into("<4sIIII BBH", img, 0, b"PIR1", w_sector, wsec,
                     font_sector, tok_sector, model_id, eos,
                     min(context_len, 65535))
    # bytes 24..511: v1 extension, Piranha-aligned where fields match
    struct.pack_into("<HHI", img, 24, FORMAT_VERSION, SECTOR, 0)
    struct.pack_into("<Q", img, 32, len(weights))
    struct.pack_into("<I", img, 40, zlib.crc32(weights) & 0xFFFFFFFF)
    struct.pack_into("<I", img, 44, image_sectors)
    struct.pack_into("<II", img, 48, 0, ddr_bytes)       # ddr_base, capacity
    struct.pack_into("<II", img, 56, eos, 0)              # eos/bos u32
    name = model_name.encode()[:63]
    img[64:64 + len(name)] = name
    if source_sha256:
        img[128:160] = source_sha256
    struct.pack_into("<IIIIII", img, 160, task_sector, mem_a, mem_b,
                     log_sector, context_len, len(font))
    img[w_sector * SECTOR:w_sector * SECTOR + len(weights)] = weights
    img[font_sector * SECTOR:font_sector * SECTOR + 2048] = font
    for t in range(256):
        img[tok_sector * SECTOR + t] = t if 32 <= t < 127 else 0x20
    img[task_sector * SECTOR:task_sector * SECTOR + 8] = \
        b"TASK" + struct.pack("<I", 0)
    tpl = b"# BareMetalMind memory\n"
    hdr = b"MDM1" + struct.pack("<IIH", 1, len(tpl), sum(tpl) & 0xFFFF)
    img[mem_a * SECTOR:mem_a * SECTOR + len(hdr)] = hdr
    img[(mem_a + 1) * SECTOR:(mem_a + 1) * SECTOR + len(tpl)] = tpl
    return bytes(img)

def parse_header(img):
    if len(img) < SECTOR or img[0:4] != b"PIR1":
        raise ValueError("bad magic: not a PIR1 raw SD image")
    w_sector, wsec, font_sector, tok_sector = struct.unpack_from("<IIII", img, 4)
    model_id, eos, ctx16 = struct.unpack_from("<BBH", img, 20)
    h = dict(weights_sector=w_sector, weights_sectors=wsec,
             font_sector=font_sector, tokentab_sector=tok_sector,
             model_id=model_id, eos_token=eos, context_len=ctx16)
    ver, hbytes = struct.unpack_from("<HH", img, 24)
    h["format_version"] = ver
    if ver >= 1 and hbytes == SECTOR:
        h["weights_bytes_exact"] = struct.unpack_from("<Q", img, 32)[0]
        h["weights_crc32"] = struct.unpack_from("<I", img, 40)[0]
        h["image_sectors"] = struct.unpack_from("<I", img, 44)[0]
        h["ddr_base"], h["ddr_capacity"] = struct.unpack_from("<II", img, 48)
        h["model_name"] = img[64:128].split(b"\0")[0].decode(errors="replace")
        h["source_sha256"] = img[128:160].hex()
        (h["task_sector"], h["mem_a_sector"], h["mem_b_sector"],
         h["log_sector"], h["context_len_full"],
         h["font_bytes"]) = struct.unpack_from("<IIIIII", img, 160)
    return h

def simulate_boot(img):
    """Mirror rtl/boot_dma.v sector by sector: weights -> DDR base,
    font -> font RAM, token table -> tok RAM. Returns loaded regions."""
    h = parse_header(img)
    def sector(n):
        s = img[n * SECTOR:(n + 1) * SECTOR]
        if len(s) != SECTOR:
            raise ValueError(f"sector {n} truncated")
        return s
    weights = b"".join(sector(h["weights_sector"] + i)
                        for i in range(h["weights_sectors"]))
    exact = h.get("weights_bytes_exact", len(weights))
    ddr = bytearray(h.get("ddr_capacity", DEFAULT_DDR_BYTES)
                    if exact <= (1 << 26) else exact)
    if exact > len(ddr):
        raise ValueError("weights exceed DDR capacity")
    ddr[0:exact] = weights[:exact]
    font = b"".join(sector(h["font_sector"] + i) for i in range(4))
    tok = sector(h["tokentab_sector"])[:256]
    return h, bytes(ddr[:exact]), font, tok

def verify_image(img):
    h, weights, font, tok = simulate_boot(img)
    problems = []
    if "weights_crc32" in h:
        crc = zlib.crc32(weights) & 0xFFFFFFFF
        if crc != h["weights_crc32"]:
            problems.append(f"weights CRC32 {crc:08x} != header "
                            f"{h['weights_crc32']:08x}")
    else:
        problems.append("no v1 extension: CRC/exact size unverifiable")
    if h["model_id"] == 2 and len(weights) != TINY_BLOB_BYTES:
        problems.append(f"model_id 2 tiny blob must be {TINY_BLOB_BYTES} B, "
                        f"got {len(weights)}")
    if h["weights_sectors"] != MIN_WEIGHTS_SECTORS:
        problems.append("weights region != 9 sectors: task/mem/log sectors "
                        "shift; rtl/md_memory.v fixed map (16/24/32) must be "
                        "parameterised before this image boots on board RTL")
    if len(img) != h.get("image_sectors", len(img) // SECTOR) * SECTOR:
        problems.append("image size != header image_sectors")
    if font == bytes(2048):
        problems.append("font region all zero")
    if tok[0x41] != 0x41:
        problems.append("token table identity check failed")
    return h, problems

def write_card(img, device, *, confirmed=False, allow_file=False):
    if not confirmed:
        raise ValueError("refusing: pass --yes-erase-card; raw write erases "
                         "the card's filesystem")
    if not allow_file and not (device.startswith("/dev/") or
                               device.startswith("\\\\.\\")):
        raise ValueError(f"{device!r} does not look like a raw device; "
                         "use --allow-file only for testing")
    with open(device, "r+b") as f:
        f.write(img)
        f.flush()
        os.fsync(f.fileno())
    # readback verify
    with open(device, "rb") as f:
        back = f.read(len(img))
    if back != img:
        raise ValueError("readback mismatch after write")
    return len(img)

def _load(path):
    with open(path, "rb") as f:
        return f.read()

def cmd_build(a):
    weights = load_weights(a.weights)
    font = _load(a.font) if a.font else None
    img = build_image(weights, font=font, model_name=a.name,
                      model_id=a.model_id, ddr_bytes=a.ddr_mib << 20,
                      source_sha256=hashlib.sha256(weights).digest())
    with open(a.out, "wb") as f:
        f.write(img)
    print(f"{a.out}: {len(img)} bytes, {len(img)//SECTOR} sectors, "
          f"weights {len(weights)} B crc32 "
          f"{zlib.crc32(weights) & 0xFFFFFFFF:08x} "
          f"sha256 {hashlib.sha256(img).hexdigest()}")
    return 0

def cmd_inspect(a):
    h = parse_header(_load(a.image))
    for k, v in h.items():
        print(f"{k}: {v}")
    return 0

def cmd_verify(a):
    h, problems = verify_image(_load(a.image))
    for p in problems:
        print(f"PROBLEM: {p}")
    print("VERIFY " + ("FAIL" if problems else "OK") +
          f" model_id={h['model_id']} weights_sectors={h['weights_sectors']}")
    return 1 if problems else 0

def cmd_simulate(a):
    h, weights, font, tok = simulate_boot(_load(a.image))
    print(f"SIMULATE OK boot_dma: weights {len(weights)} B -> DDR "
          f"{h.get('ddr_base', 0)}, font {len(font)} B, tok {len(tok)} B, "
          f"model_id {h['model_id']}")
    return 0

def cmd_write_card(a):
    n = write_card(_load(a.image), a.device,
                   confirmed=a.yes_erase_card, allow_file=a.allow_file)
    print(f"wrote+readback-verified {n} bytes to {a.device}")
    return 0

def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build", help="weights .hex/.bin -> SD image")
    b.add_argument("weights"); b.add_argument("out")
    b.add_argument("--name", default="baremetalmind-tiny")
    b.add_argument("--model-id", type=int, default=2)
    b.add_argument("--font", help="2048-byte 8x16 font file")
    b.add_argument("--ddr-mib", type=int, default=1024)
    b.set_defaults(fn=cmd_build)
    for name, fn, help_ in [("inspect", cmd_inspect, "show header"),
                            ("verify", cmd_verify, "CRC + layout checks"),
                            ("simulate", cmd_simulate, "boot_dma simulation")]:
        s = sub.add_parser(name, help=help_); s.add_argument("image")
        s.set_defaults(fn=fn)
    w = sub.add_parser("write-card", help="raw-write image to card (erases it)")
    w.add_argument("image"); w.add_argument("device")
    w.add_argument("--yes-erase-card", action="store_true")
    w.add_argument("--allow-file", action="store_true",
                   help="testing only: allow a regular file as device")
    w.set_defaults(fn=cmd_write_card)
    a = p.parse_args(argv)
    try:
        return a.fn(a)
    except (ValueError, OSError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 2

if __name__ == "__main__":
    sys.exit(main())
