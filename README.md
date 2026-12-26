# BareMetalMind — the no-CPU mind

LLM inference board with no CPU and no OS.

Jeff, 26 Dec 2026. Proof of concept, **simulation only — nothing
programmed, no board**. Every function is a fixed FSM; there is no
conventional CPU, no OS, no interrupts, no scheduler. The program is
the wiring.

## What it does

Power on → boot FSM loads weights, font and token table from raw SD
sectors → banner + prompt on a character terminal → type on a PS/2
keyboard → byte-level prompt (no BPE tokenizer anywhere) goes to a
tiny real model running on actual Piranha cluster/tile RTL →
sampled byte tokens are detokenised through the SD-loaded table and
written to the framebuffer → prompt again. No echo stub: the answers
below are generated token by token by the tiles.
A timer/scheduler FSM runs timed tasks beside the chat: a status
clock on the bottom row, a scheduled reminder, an inference watchdog,
and — on the reminder tick — a self-organised `.md` memory write to
the SD card (below).

```
SD card (SPI) ──boot_dma──► weight RAM   font RAM   token table
PS/2 keyboard ──decode──► line editor ──bytes──► wrapper FSM
wrapper ──256-bit descriptors──► Piranha cluster (NTILE=4 tiles)
framebuffer 80x30 + font ──scanout──► VGA 640x480 (HDMI: + TMDS)
tiles ──logits──► sampler (argmax) ──token──► detok ──► fb
```

## The tiny model, on actual Piranha RTL

Jeff: "choose your own very light model" + "it needs to run Piranha
sim running actual model". Choice: the smallest model that generates
recognisable text on the Piranha datapath -- a byte-level
context-window MLP language model, not a transformer:

- vocab 32 byte tokens (EOS, newline, space, a-z, . ? ')
- context 16 tokens x embedding 8 = 128 FP8 activations
- hidden 48 ReLU, logits 32, argmax sampler
- **8,016 parameters** (embedding 256 + W1 6,144 + b1 48 + W2 1,536
  + b2 32); weight blob **4,256 B** on the SD card
- weights FP4 E2M1 (scale 0.25/layer), activations FP8 E4M3 -- the
  tile-native formats, so every matvec executes in the tiles
- trained in `tools/tiny_model.py`: float Adam 200 epochs, then
  quantisation-aware (straight-through FP4/FP8) 400 epochs on a
  hand-written 47-pair QA corpus, loss on answer+EOS only. Exact
  tile-arithmetic generation reproduces all 47 answers; outside the
  corpus it answers from the same small world ("xyzzy" -> "hello
  jeff."). It memorises a small world with a little phrasing
  generalisation. It is not a general LLM.

Binding: `rtl/piranha_tile.v` and `rtl/piranha_cluster.v` are the
actual Piranha RTL, vendored from the Piranha repo `shared/rtl`
(tile byte-identical; cluster with one semantics-preserving
declaration-order move -- `dst_r`/`src_r` declared before the tile
generate -- because Icarus Verilog 14 fails to elaborate the original
declaration-after-use; that bug is in the upstream file as copied).
`rtl/infer_piranha.v` is a fixed wrapper FSM (no CPU) driving the
cluster's real 256-bit descriptor port: DMA_W loads each of the 4
tiles' private weight BRAM at boot (12 hidden rows + 8 logit rows
per tile, weight-stationary), then per generated token DMA_A
broadcasts activations, 12 RUN descriptors compute 48 hidden units
(4 tiles in parallel), DMA_A hidden, 8 RUN descriptors compute 32
logits, argmax samples. **22 descriptors/token, 684 cycles/token
measured in simulation** (47,196 cycles / 69 tokens incl. EOS;
wrapper embedding copy included). At a hypothetical 48 MHz that
cycle count would be ~70k tokens/s for this tiny model -- arithmetic
on a sim cycle count, not a board measurement; nothing is
programmed. The wrapper does embedding lookup, bias add, ReLU/FP8
encode and sampling -- the vector-unit jobs; all matvec MACs are in
the tiles.

## Files

| File | What |
|---|---|
| `rtl/sd_spi.v` | SD SPI-mode init (CMD0/8/55/41/58) + CMD17 sector reads |
| `rtl/boot_dma.v` | fixed boot script: header parse, region copies |
| `rtl/terminal.v` | 80x30 framebuffer, font RAM, VGA timing, scroll, cursor |
| `rtl/ps2_keyboard.v` | PS/2 receiver, parity, set-2 decode, shift |
| `rtl/infer_piranha.v` | wrapper FSM: descriptors to Piranha cluster, embedding/bias/ReLU/FP8-encode, sampler feed |
| `rtl/piranha_cluster.v` | actual Piranha cluster RTL (NTILE=4), vendored, see above |
| `rtl/piranha_tile.v` | actual Piranha tile RTL, vendored byte-identical |
| `rtl/infer_stub.v` | sampler only (echo stub deleted 26 Dec 2026) |
| `tools/tiny_model.py` | train/quantise the tiny model, exact tile-arithmetic check |
| `model/weights.hex` | 4,256 B weight blob (hex), built into the SD image |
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
| 1..9 | tiny-model weight blob, 4,256 B (per-tile FP4 layout) |
| 10..13 | font, 128 glyphs × 16 rows |
| 14 | token table, 256 B token byte → display byte |
| 15 | task table — initially empty (`"TASK"` + count 0) |
| 16..23 | memory region A: header sector + `.md` bytes (generation 1) |
| 24..31 | memory region B: inactive generation (written in sim) |
| 32..39 | append log: one line per memory generation |

Memory regions are A/B generations: header sector `"MDM1"` +
generation + length + checksum, then the `.md` text. A write goes to
the inactive region, so a power cut mid-write leaves the previous
generation intact; the append log records each generation. In
simulation the reminder tick triggers the first write: generation 2
to region B, log line `gen=2 tick=0004 bytes=192 sum=408f`, verified
by readback of the SD model image (header, length, checksum).

## Timed tasks (no CPU)

`timer_sched` is a tick divider plus scheduler FSM: status clock
`T+NNNNs` rewritten every tick on framebuffer row 29, a reminder
pulse at a set tick (printed at the next empty prompt), and a
watchdog that pulses if inference stays busy too many ticks. Tick =
1 s on a board; simulation accelerates it (tick = 2 ms, reminder at
tick 4) so the transcript shows `[timer] reminder: stretch`,
`[memory] wrote gen 2` and status `T+0004s`. Watchdog is unit-checked
in `tb_chat` with busy held high.

## Network: later

No network in the PoC. Later idea, design note only: an
inference-packet network — boards exchange fixed-format inference
packets (prompt bytes, descriptors, sampled tokens, memory
generations) over a simple link, no TCP/IP stack and no CPU to run
one. Deferred until the board itself is real.

## Honest limits

- **The model is tiny and memorised.** 8,016 parameters, 47-pair
  corpus, byte vocab of 32. Real inference, real Piranha tiles --
  and a very small world. A useful model needs the Tang Mega DDR3
  path and Qwen-class weights through the same descriptor interface.
- **Weights sit in wrapper RAM** in the PoC (board build: DDR3,
  DMA_W into tile BRAM the same way). Framebuffer/font clock
  crossing relies on dual-port BRAM in a board build; the
  framebuffer itself now has separate chat/timer write ports (a
  shared mux dropped chat chars on timer collisions -- found by
  this simulation run, fixed).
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
sampler ~200, timer ~150, memory writer ~300, inference wrapper
~600: **~3k LUT** beside the 4 tiles — noise next to NTILE=16 on a
Tang Mega 138K. Unmeasured until a Gowin run.

## Test evidence (26 Dec 2026, real Verilog simulation)

Icarus Verilog 14 (OSS CAD Suite 2026-12-12) runs both testbenches
end to end; `tools/run_tests.py` also runs the Python cycle model.
First real simulation found and fixed five bugs the cycle model had
missed: SD command frame one byte too long, OCR/CCS byte captured
from R1 (sector addressing wrong), token table overwritten by the
second half of its sector, PS/2 odd-parity check excluding the parity
bit, and the sampler handshake tick running past the result.

Multi-turn chatbot session (`tb_chat`, PS/2 in → framebuffer out,
tiny model generating on 4 actual Piranha tiles):

```
BAREMETALMIND - NO CPU, NO OS
> hello
hello jeff.
> capital of wales
cardiff.
> count to three
one two three.
> what are you
i am baremetalmind a tiny model.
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
- board: no CPU, no OS; tiny model on Piranha tiles in simulation
```

Append log: `gen=2 tick=0004 bytes=192 sum=408f`. Boot loads
4,608 B weights region (4,256 B blob) / 2,048 B font / 256 B token
table; 1,522 descriptors over the session (4 DMA_W init + 22/token
x 69 tokens incl. EOS); 47,196 inference cycles = 684 cycles/token;
VGA frame 420,001 pix clocks counted (420,000 nominal, ±1 counting
race in the TB). `ALL POC CHECKS PASS`. This run also found two
bugs: the upstream `piranha_cluster.v` declaration-order elaboration
failure on Icarus 14 (fixed in the vendored copy, see above) and
chat characters dropped when the timer status writer collided on a
shared framebuffer mux (fixed with a second write port).
Waveform: `tb_chat.vcd` (generated, not committed). Framebuffer and
card renders: `baremetalmind-sim.png`, `baremetalmind-card.png`.


## Licence

Software, tools and documentation: MIT. RTL, testbenches, board/FPGA
design and constraint/project files: CERN-OHL-P v2. Names and logos
are not licensed. BareMetalMind is the canonical home of this PoC;
the copy under `poc/` in the Piranha repo is a pointer.
