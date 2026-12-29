# BareMetalMind SD format v1 — raw sectors, no filesystem

Jeff, 29 Dec 2026: BareMetalMind also loads its model off SD, raw
sector format like Piranha, no FAT. Writer: `tool/baremetalmind_sd.py`
(build / inspect / verify / simulate / write-card, stdlib only,
Windows + Pi). This formalises the layout the PoC already boots in
simulation (`rtl/boot_dma.v` + `rtl/sd_spi.v`, `tools/make_sd_image.py`)
and adds a header extension; it does not change what current RTL reads.

## Layout (512-byte sectors, little-endian)

```
sector 0            header (below)
sector 1 .. 1+W-1   weights blob  -> DDR base 0 (boot_dma ddr_we port)
sector 1+W .. +3    font, 4 sectors = 2048 B (128 glyphs 8x16)
sector 1+W+4        token table, 256 B used
sector 1+W+5        task table ("TASK" + count)
sector 1+W+6 .. +13 memory region A (.md generation, "MDM1")
sector 1+W+14..+21  memory region B (inactive generation)
sector 1+W+22..+29  append log
```

Current tiny model: blob 4,256 B, W = 9, so font 10..13, token 14,
task 15, memory A 16..23, B 24..31, log 32..39 — byte-identical to
the existing `poc_sd.img` everywhere except header bytes 24..511
(test-enforced). W is padded to a minimum of 9 to preserve that map.

## Sector 0 header

Bytes 0..23 — existing PIR1 header, unchanged, parsed by boot_dma.v:
magic `PIR1`, weights_sector, weights_sectors (W), font_sector,
tokentab_sector (u32 each), model_id u8 (=2 tiny), eos_token u8,
context_len u16. Same first 24 bytes as the Piranha GGUF SD format —
one loader family, two payloads (Piranha: PIRW container in the
weights region; BareMetalMind: per-tile FP4/FP8/int16 blob, or a
future larger blob streamed to DDR).

Bytes 24..511 — v1 extension, ignored by current RTL, field offsets
aligned with Piranha v1 where they match: format_version u16=1 @24,
header_bytes u16=512 @26, flags u32 @28, weights_bytes_exact u64 @32,
weights_crc32 u32 @40, image_sectors u32 @44, ddr_base u32=0 @48,
ddr_capacity u32 @52 (default 1 GiB, Tang Mega 138K Dock),
eos/bos u32 @56/60, model name UTF-8 @64..127, source weights
SHA-256 @128..159, then BareMetalMind-only: task/mem-A/mem-B/log
sectors u32 @160..175, context_len full u32 @176, font_bytes @180.
Rest zero.

## Writer rules

- Refuses empty weights, weights larger than DDR capacity, font !=
  2048 B. Never truncates silently.
- `verify`: CRC32 of exact blob, layout, token-table identity,
  model_id 2 blob must be exactly 4,256 B.
- `simulate`: mirrors boot_dma.v sector-by-sector (weights->DDR,
  font, token table); test then runs exact tile arithmetic on the
  SD-loaded blob ("hello" -> "hello jeff.", "capital of wales" ->
  "cardiff.").
- `write-card`: raw write from sector 0, erases the card's
  filesystem; requires `--yes-erase-card`, readback-verified.

## Honest limits / board blockers

- Simulation-verified only. Board top today is BRAM-ROM boot
  (`BOOT_ROM=1`, sd pins unconnected) because the Tang Mega SD
  DAT3/CS ball is unevidenced (SD V15/Y16/AA15 known). No ball
  invented; nothing programmed. Hardware testing gated on DDR+SD
  per Jeff 29 Dec.
- Larger-than-9-sector models shift task/memory/log sectors;
  `rtl/md_memory.v` hardcodes 16/24/32 and must be parameterised
  (from header extension @160) before such an image boots on board
  RTL. Writer flags this in `verify`. Tiny model unaffected.
- DDR: boot_dma already presents a byte-wide DDR write port; the
  DDR3 controller/IP binding (Gowin >=1.9.12.02_SP1 per FIT-PLAN)
  is the queued board slice, shared with Piranha. Tiny model fits
  BRAM today; DDR is for the useful-model step, same descriptor
  interface, DMA_W into tile BRAM.
- Font in image is the placeholder glyph set unless `--font` given.
