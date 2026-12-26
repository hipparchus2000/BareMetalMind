#!/usr/bin/env python3
"""Render the simulation transcript (transcript.txt, dumped from the
Verilog framebuffer by tb_chat.v) as white-style PNGs:
  baremetalmind-sim.png  - terminal framebuffer render
  baremetalmind-card.png - media card with title/tagline/diagram text
Requires Pillow. Fonts: DejaVu Sans Mono / Sans if present."""
import os, sys
from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(ROOT)
lines = [l.rstrip("\n") for l in open("transcript.txt") if l.strip()]
assert lines, "transcript.txt empty - run tb_chat first"

def font(name, size):
    for p in (f"/usr/share/fonts/truetype/dejavu/{name}",
              f"/usr/share/fonts/truetype/liberation/{name}"):
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()

mono = font("DejaVuSansMono.ttf", 28)
mono_b = font("DejaVuSansMono-Bold.ttf", 28)
sans = font("DejaVuSans.ttf", 30)
sans_b = font("DejaVuSans-Bold.ttf", 54)
sans_s = font("DejaVuSans.ttf", 26)

INK, OCHRE, GREY = (26, 26, 26), (196, 132, 30), (90, 90, 90)

# --- framebuffer render: white terminal, ink text, ochre prompt ---
W, H = 1280, 720
img = Image.new("RGB", (W, H), "white")
d = ImageDraw.Draw(img)
d.rectangle([40, 40, W - 40, H - 40], outline=(210, 210, 210), width=2)
y = 72
for line in lines:
    f = mono_b if line.startswith("BAREMETALMIND -") else mono
    col = OCHRE if line.startswith(">") else INK
    d.text((80, y), line, font=f, fill=col)
    y += 44
d.text((80, H - 78), "Verilog simulation framebuffer - tiny model on Piranha tiles, nothing programmed",
       font=sans_s, fill=GREY)
img.save("baremetalmind-sim.png")

# --- media card ---
img = Image.new("RGB", (W, H), "white")
d = ImageDraw.Draw(img)
d.ellipse([70, 60, 150, 140], outline=OCHRE, width=10)
d.text((180, 68), "BareMetalMind", font=sans_b, fill=INK)
d.text((182, 140), "the no-CPU mind", font=sans, fill=OCHRE)
flow = ["SD card", "boot FSM", "Piranha x4", "sampler", "display"]
x = 80
for i, s in enumerate(flow):
    w = int(d.textlength(s, font=sans_s)) + 36
    d.rounded_rectangle([x, 230, x + w, 292], radius=12,
                        outline=INK, width=2)
    d.text((x + 18, 246), s, font=sans_s, fill=INK)
    x += w + 34
    if i < len(flow) - 1:
        d.text((x - 28, 246), ">", font=sans_s, fill=OCHRE)
y = 350
for line in lines[:8]:
    col = OCHRE if line.startswith(">") else INK
    d.text((80, y), line, font=font("DejaVuSansMono.ttf", 24), fill=col)
    y += 38
d.text((80, H - 70), "No CPU. No OS. The program is the wiring.  -  LenaOS Team",
       font=sans_s, fill=GREY)
img.save("baremetalmind-card.png")
print("wrote baremetalmind-sim.png baremetalmind-card.png")
