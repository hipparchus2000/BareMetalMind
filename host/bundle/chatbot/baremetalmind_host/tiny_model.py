#!/usr/bin/env python3
"""Tiny byte-level model for BareMetalMind, trained for Piranha tiles.

Choice (Jeff, 26 Dec 2026: "choose your own very light model"): the
smallest thing that generates recognisable text on the actual Piranha
datapath -- a context-window MLP language model, not a transformer:

  vocab 32 byte tokens (EOS, newline, space, a-z, . ? ')
  context 16 tokens x embedding 8  -> 128 FP8 activations
  hidden 48, ReLU                  -> FP8 activations
  logits 32, argmax sampler

Weights are FP4 E2M1 (Piranha tile native, scale 0.25 per layer),
activations FP8 E4M3 (tile native). Training is float Adam for 200
epochs then quantisation-aware (straight-through) for 400 epochs on a
hand-written QA corpus (47 prompt/answer pairs, loss on answer+EOS
only). It memorises a small world -- greetings, Cardiff, counting,
what it is, where Jeff lives, Piranha, no-CPU -- and generalises a
little across phrasings. It is not a general LLM and is not claimed
to be: outside its corpus it produces plausible-sounding replies from
the same small world (e.g. "xyzzy" -> "hello jeff.").

Parameters: embedding 256 + W1 6144 + b1 48 + W2 1536 + b2 32 = 8016.
Weight blob: FP4 nibbles 3840 B + FP8 embedding 256 B + int16 biases
160 B = 4256 B, loaded from SD by boot DMA, DMA_W'd into 4 Piranha
tiles (12 hidden rows + 8 logit rows per tile).

Exact tile arithmetic (mirrored in rtl/infer_piranha.v): tile acc =
sum(dec_fp4 * dec_fp8) where dec_fp4 = 2*fp4_value and dec_fp8 is
the tile's truncating E4M3 decode x32; bias added as int16
round(bias*256); hidden = relu(acc+bias)/256 encoded to FP8 E4M3 by
truncation; logits = acc2+bias2, argmax. generate_exact() below
reproduces the Verilog bit for bit and is checked against tb_chat.

Usage: tiny_model.py train   -> writes model/weights.hex + report
       tiny_model.py check   -> exact-arithmetic generation checks
"""
import os, struct, sys

VOCAB = "\0\n abcdefghijklmnopqrstuvwxyz.?'"
V, CTX, EMB, HID, NTILE = len(VOCAB), 16, 8, 48, 4
SCALE = 0.25                      # FP4 weight scale, both layers
IDX = {c: i for i, c in enumerate(VOCAB)}
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WEIGHTS_HEX = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "model", "weights.hex")

PAIRS = []
def _add(prompts, ans):
    for p in prompts:
        PAIRS.append((p, ans))
_add(["hello", "hi", "hey", "hello there", "hi there", "good morning",
      "hello mind", "hi mind"], "hello jeff.")
_add(["capital of wales", "what is the capital of wales", "wales capital",
      "capital city of wales", "what is wales capital",
      "capital of wales please"], "cardiff.")
_add(["count to three", "count", "count please", "one two",
      "please count to three"], "one two three.")
_add(["what are you", "who are you", "what are you please",
      "tell me what you are"], "i am baremetalmind a tiny model.")
_add(["where do i live", "where is aberystwyth", "where am i"],
     "you live in aberystwyth in wales.")
_add(["what is piranha", "tell me about piranha", "piranha"],
     "piranha is inference silicon.")
_add(["do you have a cpu", "have you a cpu", "is there a cpu", "cpu"],
     "no. i have no cpu and no os.")
_add(["what is the sea like", "sea", "how is the sea"],
     "the sea is close and the wind is high.")
_add(["thank you", "thanks", "thanks mind"], "you are welcome.")
_add(["goodbye", "bye", "see you"], "goodbye jeff.")
_add(["what can you do", "help", "what do you do"],
     "i chat remember and run timed tasks.")
_add(["where is cardiff", "cardiff"], "cardiff is in wales.")

FP4_VALS = [0, .5, 1, 1.5, 2, 3, 4, 6]

def fp8_value(code):
    sign = -1 if code & 128 else 1
    e, m = (code >> 3) & 15, code & 7
    if e == 15 and m == 7:
        return float("nan")
    if e == 0:
        return sign * (m / 8) * 2**-6
    return sign * (1 + m / 8) * 2**(e - 7)

def dec_fp8(code):
    """Tile's truncating E4M3 decode, value x32 (piranha_tile.v)."""
    e, m = (code >> 3) & 15, code & 7
    if e == 15 and m == 7:
        mag = 0
    elif e == 0:
        mag = m >> 3
    elif e >= 5:
        mag = (8 + m) << (e - 5)
    else:
        mag = (8 + m) >> (5 - e)
    mag = min(mag, 511)
    return -mag if code & 128 else mag

def enc_fp8_trunc(x):
    """Largest positive E4M3 code with value <= x (wrapper FSM rule)."""
    if x <= 0:
        return 0
    best = 0
    for code in range(0x7F):
        if fp8_value(code) <= x:
            best = code
    return best

def enc_fp8_nearest(x):
    best, bd = 0, 1e18
    for code in range(256):
        v = fp8_value(code)
        if v != v:
            continue
        if abs(v - x) < bd:
            best, bd = code, abs(v - x)
    return best

def fp4_code(w):
    k = min(range(8), key=lambda i: abs(abs(w) / SCALE - FP4_VALS[i]))
    return (8 if w < 0 else 0) | k

# ---- weight blob layout (4256 B) -------------------------------------
# per tile t (960 B): W1 rows t,t+4,..t+44 (12 rows x 128 nibbles=64 B)
#                     W2 rows t,t+4,..t+28 (8 rows x 48 nibbles=24 B)
# embedding 256 B FP8 codes; bias1 48 x int16; bias2 32 x int16.
BLOB_LEN = NTILE * 960 + 256 + 96 + 64

def pack_blob(Ecode, W1c, W2c, b1i, b2i):
    blob = bytearray()
    for t in range(NTILE):
        for j in range(t, HID, NTILE):            # W1 row j: input-major
            nib = [int(W1c[i][j]) for i in range(CTX * EMB)]
            blob += bytes(nib[i] | (nib[i + 1] << 4)
                          for i in range(0, len(nib), 2))
        for o in range(t, V, NTILE):              # W2 row o, pad to 48
            nib = [int(W2c[i][o]) for i in range(HID)] + [0] * 0
            blob += bytes(nib[i] | (nib[i + 1] << 4)
                          for i in range(0, len(nib), 2))
    blob += bytes(int(c) for row in Ecode for c in row)
    blob += struct.pack("<48h", *[int(x) for x in b1i])
    blob += struct.pack("<32h", *[int(x) for x in b2i])
    assert len(blob) == BLOB_LEN, len(blob)
    return bytes(blob)

def unpack_blob(blob):
    assert len(blob) == BLOB_LEN
    W1c = [[0] * HID for _ in range(CTX * EMB)]
    W2c = [[0] * V for _ in range(HID)]
    off = 0
    for t in range(NTILE):
        for j in range(t, HID, NTILE):
            for i in range(CTX * EMB):
                byte = blob[off + i // 2]
                W1c[i][j] = byte & 15 if i % 2 == 0 else byte >> 4
            off += 64
        for o in range(t, V, NTILE):
            for i in range(HID):
                byte = blob[off + i // 2]
                W2c[i][o] = byte & 15 if i % 2 == 0 else byte >> 4
            off += 24
    Ecode = [[blob[off + r * EMB + c] for c in range(EMB)]
             for r in range(V)]
    off += 256
    b1i = list(struct.unpack("<48h", blob[off:off + 96])); off += 96
    b2i = list(struct.unpack("<32h", blob[off:off + 64]))
    return Ecode, W1c, W2c, b1i, b2i

def load_blob():
    return bytes(int(l, 16) for l in open(WEIGHTS_HEX) if l.strip())

def _tile_dot(wcodes, acodes):
    acc = 0
    for wc, ac in zip(wcodes, acodes):
        wv = FP4_VALS[wc & 7] * (-1 if wc & 8 else 1)
        acc += int(2 * wv) * dec_fp8(ac)
    return acc

def generate_exact(prompt, blob=None, max_tokens=48):
    Ecode, W1c, W2c, b1i, b2i = unpack_blob(blob or load_blob())
    seq = [IDX[c] for c in prompt] + [IDX["\n"]]
    out = ""
    for _ in range(max_tokens):
        ctx = [0] * max(0, CTX - len(seq)) + seq[-CTX:]
        acodes = [c for tok in ctx for c in Ecode[tok]]
        hcodes = []
        for j in range(HID):
            acc = _tile_dot([W1c[i][j] for i in range(CTX * EMB)],
                            acodes) + b1i[j]
            hcodes.append(enc_fp8_trunc(max(acc, 0) / 256.0))
        logits = [_tile_dot([W2c[i][o] for i in range(HID)], hcodes)
                  + b2i[o] for o in range(V)]
        t = max(range(V), key=lambda o: logits[o])
        if t == 0:
            break
        out += VOCAB[t]
        seq.append(t)
    return out

