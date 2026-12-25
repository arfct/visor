# /// script
# requires-python = ">=3.11"
# dependencies = ["fonttools==4.60.1"]
# ///
"""Writes the LED beat fonts in ios/VisorWidget/Fonts. Run: uv run scripts/gen-led-fonts.py

A widget or Live Activity can't animate a view for long, but the system keeps redrawing a timer's text. In
these fonts a timer reading ends in one square whose alpha is an LED's level at that moment: the characters
`S.hh` (seconds' last digit, hundredths) are a ligature for it, and everything before them is blank and has
no width. The beat repeats every two seconds, so only whether S is odd counts. Used as a mask
(ios/Shared/BeatLights.swift), the square dims whatever is under it.

The curves are LEDWave.swift's `attention`, `working` and `quiet`: change one, change both.
LEDFontTests compares the two.
"""
import math
import struct
import zlib
from pathlib import Path

from fontTools.feaLib.builder import addOpenTypeFeaturesFromString
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.ttLib import newTable
from fontTools.ttLib.tables.sbixGlyph import Glyph
from fontTools.ttLib.tables.sbixStrike import Strike

OUT = Path(__file__).resolve().parent.parent / "ios/VisorWidget/Fonts"
EM = 1000
PPEM = 32
LEVELS = 64
PERIOD = 2.0
BEATS = {
    "Attention": dict(every=1.0, rest=0, drop=0.25, low=0.15, rise=0.11, high=1, settle=0.6, echo=0),
    "Working": dict(every=2.0, rest=0.6, drop=1, low=0.1, rise=0.28, high=1, settle=0.22, echo=1 / 3),
    "Quiet": dict(every=2.0, rest=0.8, drop=0.45, low=0.65, rise=0.18, high=1, settle=0.6, echo=0),
}
DIGITS = "zero one two three four five six seven eight nine".split()


def level(b, t):
    """LEDWave.Beat.level."""
    x = t % b["every"]
    now = nxt = 1.0
    gap = b["every"]
    if b["echo"] > 0:
        gap = b["every"] / 2
        if x < gap:
            nxt = b["echo"]
        else:
            now = b["echo"]
            x -= gap
    reach = lambda l, s: b["rest"] + (l - b["rest"]) * s
    if x < b["rise"]:
        u = x / b["rise"]
        return reach(b["low"], now) + (reach(b["high"], now) - reach(b["low"], now)) * u * (2 - u)
    v = reach(b["high"], now) + (b["rest"] - reach(b["high"], now)) * (1 - math.exp(-(x - b["rise"]) / b["settle"]))
    fall = min(b["drop"] * nxt, gap - b["rise"])
    u = (x - (gap - fall)) / fall
    return v if u <= 0 else v + (reach(b["low"], nxt) - v) * u * u * (3 - 2 * u)


def png(alpha):
    """A white square at `alpha`."""
    row = b"\0" + bytes([255, 255, 255, alpha]) * PPEM
    chunk = lambda k, d: struct.pack(">I", len(d)) + k + d + struct.pack(">I", zlib.crc32(k + d))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", PPEM, PPEM, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(row * PPEM, 9)) + chunk(b"IEND", b""))


def build(name, beat):
    marks = [f"level{n}" for n in range(LEVELS)]
    blanks = [".notdef", "space", "period", "colon", "comma", "hyphen", *DIGITS]
    order = blanks + marks
    pen = TTGlyphPen(None)
    pen.moveTo((0, 0)); pen.lineTo((0, EM)); pen.lineTo((EM, EM)); pen.lineTo((EM, 0)); pen.closePath()
    square, blank = pen.glyph(), TTGlyphPen(None).glyph()

    fb = FontBuilder(EM, isTTF=True)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap({0x20: "space", 0xA0: "space", 0x2E: "period", 0x3A: "colon", 0x2C: "comma", 0x2D: "hyphen",
                          **{0x30 + n: d for n, d in enumerate(DIGITS)}})
    # The square is also the outline, so a renderer that skips the bitmaps shows a steady light.
    fb.setupGlyf({g: square if g in marks else blank for g in order})
    fb.setupHorizontalMetrics({g: (EM if g in marks else 0, 0) for g in order})
    fb.setupHorizontalHeader(ascent=EM, descent=0)
    family = f"VisorBeat{name}"
    fb.setupNameTable(dict(familyName=family, styleName="Regular", uniqueFontIdentifier=f"{family}-Regular",
                           fullName=f"{family} Regular", psName=f"{family}-Regular", version="Version 1.0"))
    fb.setupOS2(sTypoAscender=EM, sTypoDescender=0, sTypoLineGap=0, usWinAscent=EM, usWinDescent=0)
    fb.setupPost()
    fb.setupHead(unitsPerEm=EM, created=0, modified=0)

    # The reading holds for a hundredth, so its middle is the moment to draw.
    rules = []
    for odd in (0, 1):
        for h in range(100):
            n = round(level(beat, odd + (h + 0.5) / 100) * (LEVELS - 1))
            seconds = " ".join(DIGITS[odd::2])
            rules.append(f"  sub [{seconds}] period {DIGITS[h // 10]} {DIGITS[h % 10]} by level{n};")
    addOpenTypeFeaturesFromString(fb.font, "languagesystem DFLT dflt;\nlanguagesystem latn dflt;\nfeature rlig {\n" + "\n".join(rules) + "\n} rlig;\n")

    sbix = newTable("sbix")
    sbix.version, sbix.flags = 1, 1
    strike = Strike(ppem=PPEM, resolution=72)
    for g in order:
        data = png(round(255 * marks.index(g) / (LEVELS - 1))) if g in marks else None
        strike.glyphs[g] = Glyph(glyphName=g, graphicType="png " if data else None, imageData=data, originOffsetX=0, originOffsetY=0)
    sbix.strikes = {PPEM: strike}
    fb.font["sbix"] = sbix
    fb.font.recalcTimestamp = False
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / f"{family}.ttf"
    fb.save(path)
    print(path.name, path.stat().st_size, "bytes")


for name, beat in BEATS.items():
    build(name, beat)
