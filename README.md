# BareMetalMind — the no-CPU mind

LLM inference board with no CPU and no OS.

Jeff, 26 Dec 2026. Proof of concept, **simulation only — nothing
programmed, no board**. Every function is a fixed FSM; there is no
conventional CPU, no OS, no interrupts, no scheduler. The program is
the wiring.

## What it does

Power on → boot FSM loads weights, font and token table from raw SD
sectors → banner + prompt on a character terminal → type on a PS/2
keyboard → byte-level prompt (no BPE tokenizer anywhere) goes to the
inference interface → sampled byte tokens are detokenised through the
SD-loaded table and written to the framebuffer → prompt again.
A timer/scheduler FSM runs timed tasks beside the chat: a status
clock on the bottom row, a scheduled reminder, an inference watchdog,
and — on the reminder tick — a self-organised `.md` memory write to
the SD card (below).

```
SD card (SPI) ──boot_dma──► DDR (weights)   font RAM   token table
PS/2 keyboard ──decode──► line editor ──bytes──► inference interface
framebuffer 80x30 + font ──scanout──► VGA 640x480 (HDMI: + TMDS)
inference ──logits──► sampler (argmax/LFSR) ──token──► detok ──► fb
```

## Files

| File | What |
|---|---|
| `rtl/sd_spi.v` | SD SPI-mode init (CMD0/8/55/41/58) + CMD17 sector reads |
| `rtl/boot_dma.v` | fixed boot script: header parse, region copies |
| `rtl/terminal.v` | 80x30 framebuffer, font RAM, VGA timing, scroll, cursor |
| `rtl/ps2_keyboard.v` | PS/2 receiver, parity, set-2 decode, shift |
| `rtl/infer_stub.v` | stub tiles + descriptor stream + sampler |
| `rtl/timer_sched.v` | timed tasks: tick, status clock, reminder, watchdog |
| `rtl/md_memory.v` | self-organised `.md` memory A/B generations + append log |
| `rtl/poc_top.v` | chat FSM wiring it together |
| `tb/tb_poc.v` | SD + PS/2 models, framebuffer + VGA checks |
| `tb/tb_chat.v` | multi-turn chatbot session, timer + memory checks, transcript/.md dump |
| `tools/render_transcript.py` | white-style framebuffer/card PNGs from transcript |
| `tools/make_sd_image.py` | build raw SD image (+ hex for TB) |
| `tools/cycle_model.py` | Python mirror of the FSMs, end-to-end asserts |
| `tools/run_tests.py` | image + cycle model + syntax; runs TB if iverilog exists |

## Disk organisation (fixed sector map, no filesystem)

512-byte sectors, raw — Jeff: "any way it seems fit". Updating the
model is rewriting sectors; there is nothing to mount, parse or patch.

| Sectors | Region |
|---|---|
| 0 | header `"PIR1"` + region pointers, model id, EOS, context |
| 1..8 | weights blob (FP4 layout is the tiles' business) |
| 9..12 | font, 128 glyphs × 16 rows |
| 13 | token table, 256 B token byte → display byte |
| 14 | task table — initially empty (`"TASK"` + count 0) |
| 15..22 | memory region A: header sector + `.md` bytes (generation 1) |
| 23..30 | memory region B: inactive generation (written in sim) |
| 31..38 | append log: one line per memory generation |

Memory regions are A/B generations: header sector `"MDM1"` +
generation + length + checksum, then the `.md` text. A write goes to
the inactive region, so a power cut mid-write leaves the previous
generation intact; the append log records each generation. In
simulation the reminder tick triggers the first write: generation 2
to region B, log line `gen=2 tick=0004 bytes=186 sum=3e86`, verified
by readback of the SD model image (header, length, checksum).

## Timed tasks (no CPU)

`timer_sched` is a tick divider plus scheduler FSM: status clock
`T+NNNNs` rewritten every tick on framebuffer row 29, a reminder
pulse at a set tick (printed at the next empty prompt), and a
watchdog that pulses if inference stays busy too many ticks. Tick =
1 s on a board; simulation accelerates it (tick = 1.5 ms, reminder at
tick 4) so the transcript shows `[timer] reminder: stretch`,
`[memory] wrote gen 2` and status `T+0004s`. Watchdog is unit-checked
in `tb_chat` with busy held high.

## Network: later

No network in the PoC. Later idea, design note only: an
inference-packet network — boards exchange fixed-format inference
packets (prompt bytes, descriptors, sampled tokens, memory
generations) over a simple link, no TCP/IP stack and no CPU to run
one. Deferred until the board itself is real.

## What is stubbed / honest limits

- **Inference is a stub.** `infer_stub` answers `BAREMETALMIND: <PROMPT>.`
  deterministically, emitting one descriptor per layer per token and a
  2-candidate logit stream so the sampler's argmax is genuinely
  exercised. Real Piranha tiles replace the logit source; the board
  interface (prompt bytes in, descriptors out, logits in, token out)
  does not change.
- **DDR is a checksum sink** in the PoC; board build binds the Tang
  Mega DDR3 controller. Framebuffer/font clock crossing relies on
  dual-port BRAM in a board build.
- **VGA, not HDMI**, for the PoC: same pixel stream into a TMDS
  encoder (8b/10b + serialiser, ~200 LUT estimate) gives HDMI.
- **Font in the image is a placeholder** (border + code bits);
  drop in a real 8x16 font, no RTL change.
- **Sampler** is argmax + LFSR runner-up swap (toy temperature).
  Real top-k/softmax = sorter + exp LUT.
- **Byte-level tokens** mean a byte-level model or a host-side
  conversion; no BPE merge loop exists on the board, by design.
- PS/2, not USB: USB HID enumeration is a protocol stack and is where
  "no CPU" would start to cheat. PS/2 is two wires and a shift register.

## LUT estimate (estimate, not synthesis)

Terminal+font ~600, PS/2 ~250, SD+boot ~500, chat FSM ~400,
sampler ~200, timer ~150, memory writer ~300, stub excluded: **~2.5k LUT** beside the tiles — noise
next to NTILE=16 on a Tang Mega 138K. Unmeasured until a Gowin run.

## Test evidence (26 Dec 2026, real Verilog simulation)

Icarus Verilog 14 (OSS CAD Suite 2026-12-12) runs both testbenches
end to end; `tools/run_tests.py` also runs the Python cycle model.
First real simulation found and fixed five bugs the cycle model had
missed: SD command frame one byte too long, OCR/CCS byte captured
from R1 (sector addressing wrong), token table overwritten by the
second half of its sector, PS/2 odd-parity check excluding the parity
bit, and the sampler handshake tick running past the result.

Multi-turn chatbot session (`tb_chat`, PS/2 in → framebuffer out,
stub inference — deterministic echo, not model intelligence):

```
BAREMETALMIND - NO CPU, NO OS
> hello
BAREMETALMIND: HELLO.
> capital of wales
BAREMETALMIND: CAPITAL OF WALES.
> count to three
BAREMETALMIND: COUNT TO THREE.
> what are you
BAREMETALMIND: WHAT ARE YOU.
[timer] reminder: stretch
[memory] wrote gen 2
>
T+0004s
```

`.md` memory written to region B and read back from the SD image:

```
# BareMetalMind memory

- T+0004s first session: hello / capital of wales / count to three / what are you
- reminder: stretch
- board: no CPU, no OS; Piranha tiles stubbed in simulation
```

Append log: `gen=2 tick=0004 bytes=186 sum=3e86`. Boot loads
4096 B weights / 2048 B font / 256 B token table; 460 descriptors
over the session; VGA frame 420,001 pix clocks counted (420,000
nominal, ±1 counting race in the TB). `ALL POC CHECKS PASS`.
Waveform: `tb_chat.vcd` (generated, not committed). Framebuffer and
card renders: `baremetalmind-sim.png`, `baremetalmind-card.png`.


## Licence

Software, tools and documentation: MIT. RTL, testbenches, board/FPGA
design and constraint/project files: CERN-OHL-P v2. Names and logos
are not licensed. BareMetalMind is the canonical home of this PoC;
the copy under `poc/` in the Piranha repo is a pointer.
