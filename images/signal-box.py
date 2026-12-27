"""Draws bars.png for the wiki: the signal box at the top of the app. python signal-box.py <file>"""
import sys

from PIL import Image, ImageDraw, ImageFont

S = 3
BG, CARD, INK, SOFT, GREEN, RED = "#FFFFFF", "#FFFFFF", "#0F2A27", "#50655F", "#21894B", "#B3231B"


def font(size, bold=False):
    for name in (("seguisb.ttf",) if bold else ("segoeui.ttf",)) + ("DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf",):
        try:
            return ImageFont.truetype(name, size * S)
        except OSError:
            pass
    raise SystemExit("no font")


image = Image.new("RGB", (650 * S, 316 * S), BG)
d = ImageDraw.Draw(image)


def mark(x, y, ok, color, r=8):
    d.ellipse([(x - r) * S, (y - r) * S, (x + r) * S, (y + r) * S], fill=color if ok else None, outline=color, width=2 * S)
    if ok:
        d.line([((x - 4) * S, y * S), ((x - 1) * S, (y + 3) * S), ((x + 4) * S, (y - 3) * S)], fill=CARD, width=2 * S)
    else:
        for k in (1, -1):
            d.line([((x - 3) * S, (y - 3 * k) * S), ((x + 3) * S, (y + 3 * k) * S)], fill=color, width=2 * S)


def box(x, y, bars, key, halow, lora):
    d.rounded_rectangle([x * S, y * S, (x + 216) * S, (y + 74) * S], 16 * S, fill=CARD)
    color = GREEN if key else RED
    pale = "#D9EFE2" if key else "#FFD8D7"
    for i in range(5):
        h = 14 + i * 7
        d.rounded_rectangle([(x + 18 + i * 13) * S, (y + 58 - h) * S, (x + 27 + i * 13) * S, (y + 58) * S], 2 * S, fill=color if i < bars else pale)
    mark(x + 98, y + 48, key, color, 9)
    for n, (name, ok) in enumerate((("HaLow", halow), ("LoRa", lora))):
        yy = y + 24 + n * 26
        mark(x + 132, yy, ok, GREEN if ok else SOFT, 7)
        d.text(((x + 146) * S, yy * S), name, INK if ok else SOFT, font(17, ok), "lm")


rows = [(4, True, True, True, "Registered, tower in range", "Text, voice and data all work."),
        (2, True, False, True, "Registered, no HaLow tower", "Text only, over LoRa."),
        (0, False, False, False, "Not registered, nothing connected", "Tap the box to see why.")]
for i, (bars, key, halow, lora, title, words) in enumerate(rows):
    y = 24 + i * 98
    box(24, y, bars, key, halow, lora)
    d.text((270 * S, (y + 25) * S), title, INK, font(22, True), "lm")
    d.text((270 * S, (y + 52) * S), words, SOFT, font(18), "lm")
image.resize((650 * 2, 316 * 2), Image.LANCZOS).save(sys.argv[1])
