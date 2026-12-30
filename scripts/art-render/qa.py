#!/usr/bin/env python3
"""Autonomous QA for the Prism art-render helper (macOS, stdlib only).

Compiles scripts/art-render/*.swift with swiftc into a temporary directory,
runs the helper on temporary fixtures, verifies PNG dimensions/pixels and
security/limit behaviour, and cleans everything up.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent.parent
SWIFT_SOURCES = sorted(SCRIPT_DIR.glob("*.swift"))
MAX_PNG = 4 * 1024 * 1024
PNG_SIG = b"\x89PNG\r\n\x1a\n"
SECRET_TITLE = "SecretTitleXYZ"
SECRET_CONTENT = "SecretContentXYZ"


def log(message: str) -> None:
    print(message, flush=True)


def near(color, target, tolerance=32):
    return all(abs(int(a) - int(b)) <= tolerance for a, b in zip(color, target))


# ---------------------------------------------------------------------------
# Minimal PNG reader / writer (8-bit, non-interlaced, stdlib only)
# ---------------------------------------------------------------------------


def png_chunk(kind: bytes, payload: bytes) -> bytes:
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload) & 0xFFFFFFFF)


def make_rgb_png(width: int, height: int, pixel):
    raw = bytearray()
    for y in range(height):
        raw.append(0)
        for x in range(width):
            r, g, b = pixel(x, y)
            raw.extend((r, g, b))
    return (
        PNG_SIG
        + png_chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + png_chunk(b"IDAT", zlib.compress(bytes(raw), 9))
        + png_chunk(b"IEND", b"")
    )


def png_info(data: bytes):
    if data[:8] != PNG_SIG or len(data) < 33:
        raise ValueError("not a PNG")
    length = struct.unpack(">I", data[8:12])[0]
    if data[12:16] != b"IHDR" or length != 13:
        raise ValueError("missing IHDR")
    width, height, bit_depth, color_type, compression, filter_method, interlace = struct.unpack(
        ">IIBBBBB", data[16:29]
    )
    if bit_depth != 8 or interlace != 0 or color_type not in (0, 2, 4, 6):
        raise ValueError("unsupported PNG format")
    return width, height, color_type


class PngImage:
    def __init__(self, width: int, height: int, color_type: int, rows):
        self.width = width
        self.height = height
        self.color_type = color_type
        self.rows = rows
        self.bpp = {0: 1, 2: 3, 4: 2, 6: 4}[color_type]

    def pixel(self, x: int, y: int):
        row = self.rows[y]
        if self.color_type == 6:
            offset = x * 4
            return row[offset], row[offset + 1], row[offset + 2]
        if self.color_type == 2:
            offset = x * 3
            return row[offset], row[offset + 1], row[offset + 2]
        if self.color_type == 4:
            value = row[x * 2]
            return value, value, value
        value = row[x]
        return value, value, value

    def region_count(self, x0: int, y0: int, x1: int, y1: int, predicate) -> int:
        count = 0
        for y in range(max(0, y0), min(self.height, y1)):
            row = self.rows[y]
            for x in range(max(0, x0), min(self.width, x1)):
                if self.color_type == 6:
                    o = x * 4
                    color = (row[o], row[o + 1], row[o + 2])
                elif self.color_type == 2:
                    o = x * 3
                    color = (row[o], row[o + 1], row[o + 2])
                elif self.color_type == 4:
                    v = row[x * 2]
                    color = (v, v, v)
                else:
                    v = row[x]
                    color = (v, v, v)
                if predicate(color):
                    count += 1
        return count


def decode_png(data: bytes) -> PngImage:
    width, height, color_type = png_info(data)
    pos = 8
    idat = bytearray()
    saw_end = False
    while pos + 12 <= len(data):
        length = struct.unpack(">I", data[pos : pos + 4])[0]
        kind = data[pos + 4 : pos + 8]
        payload = data[pos + 8 : pos + 8 + length]
        crc = struct.unpack(">I", data[pos + 8 + length : pos + 12 + length])[0]
        if zlib.crc32(kind + payload) & 0xFFFFFFFF != crc:
            raise ValueError("bad PNG CRC")
        pos += 12 + length
        if kind == b"IDAT":
            idat.extend(payload)
        elif kind == b"IEND":
            saw_end = True
            break
    if not saw_end:
        raise ValueError("missing IEND")
    raw = zlib.decompress(bytes(idat))
    bpp = {0: 1, 2: 3, 4: 2, 6: 4}[color_type]
    stride = width * bpp
    if len(raw) != (stride + 1) * height:
        raise ValueError("unexpected PNG payload size")
    rows = []
    prev = bytearray(stride)
    offset = 0
    for _ in range(height):
        filter_type = raw[offset]
        offset += 1
        row = bytearray(raw[offset : offset + stride])
        offset += stride
        if filter_type == 1:
            for i in range(bpp, stride):
                row[i] = (row[i] + row[i - bpp]) & 255
        elif filter_type == 2:
            for i in range(stride):
                row[i] = (row[i] + prev[i]) & 255
        elif filter_type == 3:
            for i in range(stride):
                a = row[i - bpp] if i >= bpp else 0
                row[i] = (row[i] + ((a + prev[i]) >> 1)) & 255
        elif filter_type == 4:
            for i in range(stride):
                a = row[i - bpp] if i >= bpp else 0
                b = prev[i]
                c = prev[i - bpp] if i >= bpp else 0
                p = a + b - c
                pa = p - a if p >= a else a - p
                pb = p - b if p >= b else b - p
                pc = p - c if p >= c else c - p
                predictor = a if (pa <= pb and pa <= pc) else (b if pb <= pc else c)
                row[i] = (row[i] + predictor) & 255
        elif filter_type != 0:
            raise ValueError(f"unsupported PNG filter {filter_type}")
        rows.append(bytes(row))
        prev = row
    return PngImage(width, height, color_type, rows)


# ---------------------------------------------------------------------------
# Fixtures and helper invocation
# ---------------------------------------------------------------------------


def make_card(index=0, kind="html", content="", width=400, height=300, title=None, **overrides):
    card = {
        "v": 1,
        "id": f"{index:032x}",
        "title": title if title is not None else f"Card {index + 1}",
        "kind": kind,
        "content": content,
        "width": width,
        "height": height,
        "created": 1_700_000_000_000 + index,
    }
    card.update(overrides)
    return card


def png_data_url(png: bytes) -> str:
    return "data:image/png;base64," + base64.b64encode(png).decode("ascii")


def run_render(binary: Path, payload, timeout=35):
    data = payload if isinstance(payload, bytes) else json.dumps(payload, ensure_ascii=False).encode("utf-8")
    started = time.monotonic()
    proc = subprocess.run([str(binary)], input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=timeout)
    return proc.returncode, proc.stdout, proc.stderr, time.monotonic() - started


class QA:
    def __init__(self, binary: Path):
        self.binary = binary
        self.passed = 0

    def ok(self, message: str) -> None:
        self.passed += 1
        log(f"PASS  {message}")

    def success(self, name: str, payload, timeout=35):
        rc, out, err, elapsed = run_render(self.binary, payload, timeout=timeout)
        if rc != 0:
            raise AssertionError(f"{name}: exit {rc}, stderr={err.decode(errors='replace')[:300]!r}")
        if err:
            raise AssertionError(f"{name}: unexpected stderr {err[:200]!r}")
        if not out.startswith(PNG_SIG):
            raise AssertionError(f"{name}: stdout is not a raw PNG ({len(out)} bytes)")
        if len(out) > MAX_PNG:
            raise AssertionError(f"{name}: PNG exceeds 4 MiB ({len(out)} bytes)")
        image = decode_png(out)
        self.ok(f"{name}: {image.width}x{image.height}, {len(out)} bytes, {elapsed:.2f}s")
        return image, out

    def failure(self, name: str, payload, expected: str | None = None, secret: str | None = None):
        rc, out, err, _ = run_render(self.binary, payload, timeout=15)
        if rc == 0:
            raise AssertionError(f"{name}: expected nonzero exit")
        if out:
            raise AssertionError(f"{name}: stdout must be empty on error ({len(out)} bytes)")
        if not err:
            raise AssertionError(f"{name}: missing stderr")
        text = err.decode("utf-8", errors="replace")
        if len(text) > 240 or "\n" in text.strip():
            raise AssertionError(f"{name}: stderr is not short: {text!r}")
        if not text.startswith("nekyia-render: "):
            raise AssertionError(f"{name}: unexpected stderr: {text!r}")
        if expected and expected not in text:
            raise AssertionError(f"{name}: expected {expected!r} in stderr, got {text!r}")
        if secret and secret in text:
            raise AssertionError(f"{name}: stderr leaked fixture content")
        self.ok(f"{name}: {text.strip()}")


def test_single_formats(qa: QA):
    # HTML + JS + 2D canvas + DOM.
    html = """<style>html,body{margin:0;width:100%;height:100%;background:#102030;overflow:hidden}
    canvas{position:absolute;left:0;top:0;width:400px;height:300px}
    #tag{position:absolute;left:0;top:0;width:100px;height:100px;background:#000}</style>
    <canvas id="c" width="400" height="300"></canvas><div id="tag"></div>
    <script>
    const c=document.getElementById('c'),g=c.getContext('2d');
    g.fillStyle='#00ff00';g.fillRect(200,100,150,150);
    document.getElementById('tag').style.background='#ff0000';
    </script>"""
    image, _ = qa.success("single html/js/canvas", {"cards": [make_card(0, "html", html, 400, 300)]})
    assert (image.width, image.height) == (400, 300), "single HTML dimensions"
    assert near(image.pixel(10, 10), (255, 0, 0)), f"html DOM red: {image.pixel(10, 10)}"
    assert near(image.pixel(250, 150), (0, 255, 0)), f"html canvas green: {image.pixel(250, 150)}"
    assert near(image.pixel(350, 250), (16, 32, 48)), f"html background: {image.pixel(350, 250)}"
    assert near(image.pixel(399, 299), (16, 32, 48)), "html corner background"
    qa.ok("single html pixels (DOM, JS canvas, background)")

    # Card HTML with closing-script/comment sequences must survive host embedding.
    tricky = """<!-- </script> </SCRIPT> --><script>
    document.documentElement.style.background='#00aa00';document.body.style.margin='0';
    </script>"""
    image, _ = qa.success("single html script-tag escaping", {"cards": [make_card(5, "html", tricky, 240, 160)]})
    assert near(image.pixel(120, 80), (0, 170, 0)), f"escaped HTML did not run: {image.pixel(120, 80)}"
    qa.ok("host JSON escaping preserves card scripts with </script> text")

    # WebGL.
    webgl = """<style>html,body{margin:0;width:100%;height:100%;background:#000;overflow:hidden}canvas{display:block;width:100%;height:100%}</style>
    <canvas id="gl" width="320" height="200"></canvas><script>
    const gl=document.getElementById('gl').getContext('webgl2',{preserveDrawingBuffer:true})||document.getElementById('gl').getContext('webgl',{preserveDrawingBuffer:true});
    if(gl){gl.clearColor(1,0.5,0,1);gl.clear(gl.COLOR_BUFFER_BIT);}
    </script>"""
    image, _ = qa.success("single WebGL", {"cards": [make_card(1, "html", webgl, 320, 200)]})
    assert (image.width, image.height) == (320, 200)
    assert near(image.pixel(160, 100), (255, 128, 0), 40), f"WebGL clear color: {image.pixel(160, 100)}"
    assert near(image.pixel(5, 5), (255, 128, 0), 40), "WebGL corner"
    qa.ok("single WebGL pixels")

    # SVG.
    svg = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 300">
    <rect width="400" height="300" fill="#ffaa00"/><circle cx="200" cy="150" r="80" fill="#0044ff"/></svg>"""
    image, _ = qa.success("single SVG", {"cards": [make_card(2, "svg", svg, 400, 300)]})
    assert (image.width, image.height) == (400, 300)
    assert near(image.pixel(10, 10), (255, 170, 0)), f"SVG corner: {image.pixel(10, 10)}"
    assert near(image.pixel(200, 150), (0, 68, 255)), f"SVG circle: {image.pixel(200, 150)}"
    qa.ok("single SVG pixels")

    # Text.
    image, _ = qa.success(
        "single text",
        {"cards": [make_card(3, "text", "Hello NEKYIA\nSecond line", 320, 200)]},
    )
    assert (image.width, image.height) == (320, 200)
    bright = image.region_count(0, 0, 320, 200, lambda c: max(c) > 80)
    assert bright > 150, f"text pixels: {bright}"
    assert near(image.pixel(319, 199), (0, 0, 0)), "text background"
    qa.ok("single text pixels")

    # Image.
    fixture_png = make_rgb_png(64, 48, lambda x, y: (20, 200, 120))
    image, _ = qa.success(
        "single image",
        {"cards": [make_card(4, "image", png_data_url(fixture_png), 400, 300)]},
    )
    assert (image.width, image.height) == (400, 300)
    assert near(image.pixel(200, 150), (20, 200, 120), 20), f"image pixel: {image.pixel(200, 150)}"
    qa.ok("single image pixels")

    # Empty SVG/text/html are valid ArtCards and must render black, not fail.
    for index, kind in enumerate(("html", "text", "svg")):
        image, _ = qa.success(f"empty {kind}", {"cards": [make_card(index, kind, "", 320, 200)]})
        assert (image.width, image.height) == (320, 200)
        assert near(image.pixel(160, 100), (0, 0, 0), 4), f"empty {kind} not black"
    qa.ok("empty html/text/svg render black")


def test_crop_and_override(qa: QA):
    quadrants = """<style>html,body{margin:0;width:100%;height:100%;overflow:hidden}
    .q{position:absolute;width:50%;height:50%}.a{left:0;top:0;background:#ff0000}.b{right:0;top:0;background:#00ff00}
    .c{left:0;bottom:0;background:#0000ff}.d{right:0;bottom:0;background:#ffff00}</style>
    <div class="q a"></div><div class="q b"></div><div class="q c"></div><div class="q d"></div>"""
    card = make_card(0, "html", quadrants, 200, 160)
    image, _ = qa.success(
        "crop + viewport override",
        {"cards": [card], "width": 400, "height": 300, "crop": {"x": 200, "y": 150, "w": 100, "h": 100}},
    )
    assert (image.width, image.height) == (100, 100), "crop dimensions"
    assert near(image.pixel(50, 50), (255, 255, 0)), f"crop bottom-right: {image.pixel(50, 50)}"
    assert near(image.pixel(2, 2), (255, 255, 0)), "crop corner"
    qa.ok("crop pixels + CSS-px coordinate origin")

    image, _ = qa.success(
        "crop top-left",
        {"cards": [card], "width": 400, "height": 300, "crop": {"x": 0, "y": 0, "w": 40, "h": 30}},
    )
    assert (image.width, image.height) == (40, 30)
    assert near(image.pixel(20, 15), (255, 0, 0)), f"crop top-left: {image.pixel(20, 15)}"
    qa.ok("crop top-left pixels")

    image, _ = qa.success(
        "crop 1x1",
        {"cards": [card], "width": 400, "height": 300, "crop": {"x": 399, "y": 299, "w": 1, "h": 1}},
    )
    assert (image.width, image.height) == (1, 1)
    assert near(image.pixel(0, 0), (255, 255, 0)), "1x1 crop pixel"
    qa.ok("1x1 crop")


def test_time_and_delay(qa: QA):
    anim = """<style>html,body{margin:0;width:100%;height:100%;background:#000;overflow:hidden}
    #box{position:absolute;top:100px;left:0;width:100px;height:100px;background:#00ff00;animation:move 1000ms linear forwards}
    @keyframes move{from{transform:translateX(0)}to{transform:translateX(300px)}}
    #wa{position:absolute;top:220px;left:0;width:100px;height:50px;background:#ff0000}</style>
    <div id="box"></div><div id="wa"></div><script>
    window.nekyiaSeek=async ms=>{await new Promise(r=>setTimeout(r,20));
      document.getElementById('wa').style.background = ms>=500 ? '#0000ff' : '#ff0000';};
    document.getElementById('wa').animate([{transform:'translateX(0)'},{transform:'translateX(300px)'}],
      {duration:1000,fill:'forwards'});
    </script>"""
    card = make_card(0, "html", anim, 400, 300)

    image, _ = qa.success("time=500 CSS/WAAPI/nekyiaSeek", {"cards": [card], "time": 500, "delay": 40})
    assert near(image.pixel(200, 150), (0, 255, 0)), f"CSS animation mid: {image.pixel(200, 150)}"
    assert near(image.pixel(50, 150), (0, 0, 0)), "CSS animation left should be empty at 500ms"
    assert near(image.pixel(350, 150), (0, 0, 0)), "CSS animation right should be empty at 500ms"
    assert near(image.pixel(200, 245), (0, 0, 255)), f"WAAPI/nekyiaSeek mid: {image.pixel(200, 245)}"
    assert near(image.pixel(50, 245), (0, 0, 0)), "WAAPI left should be empty at 500ms"
    qa.ok("time=500 pauses/seeks CSS animation, WAAPI and awaits nekyiaSeek")

    image, _ = qa.success("time=0", {"cards": [card], "time": 0})
    assert near(image.pixel(50, 150), (0, 255, 0)), f"CSS animation at 0: {image.pixel(50, 150)}"
    assert near(image.pixel(50, 245), (255, 0, 0)), f"WAAPI/nekyiaSeek at 0: {image.pixel(50, 245)}"
    assert near(image.pixel(350, 150), (0, 0, 0)), "CSS animation right at 0"
    qa.ok("time=0 is applied explicitly")

    short_image, _ = qa.success("delay=40", {"cards": [card], "delay": 40})
    long_image, _ = qa.success("delay=900", {"cards": [card], "delay": 900})

    def rightmost_green(image: PngImage) -> int:
        right = -1
        for x in range(image.width):
            if near(image.pixel(x, 150), (0, 255, 0), 40):
                right = x
        return right

    short_right = rightmost_green(short_image)
    long_right = rightmost_green(long_image)
    assert 0 <= short_right < 300, f"delay=40 animation too far: {short_right}"
    assert long_right >= 350, f"delay=900 animation not advanced: {long_right}"
    assert short_image.rows != long_image.rows, "delay must change rendered animation frame"
    qa.ok(f"delay advances frame-by-frame snapshots ({short_right} -> {long_right})")


def test_contact_sheet(qa: QA):
    red_html = """<style>html,body{margin:0;width:100%;height:100%;background:#a00020}</style>"""
    svg = """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 300">
    <rect width="400" height="300" fill="#ffaa00"/><circle cx="200" cy="150" r="80" fill="#0044ff"/></svg>"""
    green_png = make_rgb_png(64, 48, lambda x, y: (20, 200, 120))
    cards = [
        make_card(0, "html", red_html, 400, 300, "Alpha Author"),
        make_card(1, "svg", svg, 400, 300, "Beta Author"),
        make_card(2, "image", png_data_url(green_png), 400, 300, "Gamma Author"),
    ]
    image, out = qa.success("contact sheet 3 cards", {"cards": cards})
    assert (image.width, image.height) == (1292, 388), f"sheet layout: {image.width}x{image.height}"
    for point in ((0, 0), (image.width - 1, 0), (0, image.height - 1), (image.width - 1, image.height - 1)):
        assert near(image.pixel(*point), (0, 0, 0), 2), f"sheet corner not black: {point}"
    # A, B, C at x = 28, 446, 864; preview y = 60..359.
    xs = (28, 446, 864)
    for x in xs:
        letter_pixels = image.region_count(x, 28, x + 28, 54, lambda c: min(c) > 140)
        assert letter_pixels > 8, f"missing sheet letter at x={x}: {letter_pixels}"
    assert near(image.pixel(228, 210), (160, 0, 32)), f"cell A: {image.pixel(228, 210)}"
    assert near(image.pixel(470, 80), (255, 170, 0)), f"cell B corner: {image.pixel(470, 80)}"
    assert near(image.pixel(646, 210), (0, 68, 255)), f"cell B circle: {image.pixel(646, 210)}"
    assert near(image.pixel(1064, 210), (20, 200, 120), 20), f"cell C: {image.pixel(1064, 210)}"
    qa.ok("contact sheet black background, A/B/C labels and previews")

    title_counts = []
    for x in xs:
        title_counts.append(image.region_count(x + 30, 28, x + 400, 54, lambda c: max(c) > 60))
    assert all(count > 10 for count in title_counts), f"non-blind titles missing: {title_counts}"
    qa.ok("contact sheet non-blind shows titles")

    blind, _ = qa.success("contact sheet blind", {"cards": cards, "blind": True})
    assert (blind.width, blind.height) == (image.width, image.height)
    assert blind.rows != image.rows, "blind sheet must differ from titled sheet"
    for x in xs:
        title_pixels = blind.region_count(x + 30, 28, x + 400, 54, lambda c: max(c) > 12)
        assert title_pixels == 0, f"blind sheet leaked title pixels at x={x}: {title_pixels}"
        letter_pixels = blind.region_count(x, 28, x + 28, 54, lambda c: min(c) > 140)
        assert letter_pixels > 8, f"blind sheet missing letter at x={x}"
    qa.ok("blind sheet hides all titles while keeping A/B/C")

    narrow, _ = qa.success("contact sheet columns=1", {"cards": cards, "columns": 1, "blind": True})
    assert (narrow.width, narrow.height) == (456, 1096), f"columns=1 layout: {narrow.width}x{narrow.height}"
    for y, expected in ((210, (160, 0, 32)), (564, (0, 68, 255)), (918, (20, 200, 120))):
        assert near(narrow.pixel(228, y), expected, 35), f"columns=1 cell at y={y}: {narrow.pixel(228, y)}"
    qa.ok("columns=1 vertical contact sheet")

    # Sheet applies time to every HTML frame.
    anim = """<style>html,body{margin:0;width:100%;height:100%;background:#000;overflow:hidden}
    #b{position:absolute;top:100px;left:0;width:100px;height:100px;background:#00ff00;animation:m 1000ms linear forwards}
    @keyframes m{from{transform:translateX(0)}to{transform:translateX(300px)}}</style><div id="b"></div>"""
    pair = [make_card(0, "html", anim, 400, 300), make_card(1, "html", anim, 400, 300)]
    sheet, _ = qa.success("contact sheet time=500", {"cards": pair, "time": 500, "columns": 2})
    # cellW 400, pad 28, colGap 18 -> second cell x=446, preview y=60
    assert near(sheet.pixel(28 + 200, 60 + 150), (0, 255, 0)), "sheet frame 1 seek"
    assert near(sheet.pixel(446 + 200, 60 + 150), (0, 255, 0)), "sheet frame 2 seek"
    assert near(sheet.pixel(28 + 50, 60 + 150), (0, 0, 0)), "sheet frame 1 left should be empty"
    qa.ok("contact sheet time applies to all HTML frames")

    # 16 cards: valid, bounded, labels A..P (header + size only to keep QA fast).
    many = [make_card(i, "text", f"Card {i + 1}", 400, 300, f"T{i + 1}") for i in range(16)]
    _, out16 = qa.success("contact sheet 16 cards", {"cards": many, "blind": True})
    width16, height16, _ = png_info(out16)
    assert width16 <= 1800 and height16 <= 4096, f"16 sheet bounds: {width16}x{height16}"
    qa.ok(f"16-card contact sheet bounds ({width16}x{height16})")


def test_real_prism(qa: QA, tmp: Path):
    override = os.environ.get("NEKYIA_PRISM_HTML")
    prism = Path(override) if override else REPO_ROOT / "build" / "optics" / "NEKYIA Prism.html"
    if not prism.is_file():
        log(f"SKIP  real NEKYIA Prism.html not found at {prism}")
        return
    content = prism.read_text(encoding="utf-8")
    card = make_card(0, "html", content, 1350, 810, "NEKYIA / Оптика")
    image, out = qa.success("real NEKYIA Prism.html", {"cards": [card]})
    assert (image.width, image.height) == (1350, 810), f"Prism dimensions: {image.width}x{image.height}"
    assert near(image.pixel(0, 0), (0, 0, 0), 4), f"Prism corner: {image.pixel(0, 0)}"

    total = nonblack = saturated = 0
    quantized = set()
    bpp = image.bpp
    for y in range(0, image.height, 4):
        row = image.rows[y]
        for x in range(0, image.width, 4):
            o = x * bpp
            r, g, b = row[o], row[o + 1], row[o + 2]
            total += 1
            if max(r, g, b) > 24:
                nonblack += 1
            if max(r, g, b) - min(r, g, b) > 35:
                saturated += 1
            if len(quantized) < 5000:
                quantized.add((r >> 3, g >> 3, b >> 3))
    nonblack_ratio = nonblack / total
    sat_ratio = saturated / total
    assert nonblack_ratio > 0.05, f"Prism nonblack ratio too low: {nonblack_ratio:.3f}"
    assert sat_ratio > 0.008, f"Prism saturated/color ratio too low: {sat_ratio:.3f}"
    assert len(quantized) > 150, f"Prism too few colors: {len(quantized)}"
    # Logo/header and the central lens should contain rendered content.
    header_pixels = image.region_count(15, 15, 260, 80, lambda c: max(c) > 40)
    lens_pixels = image.region_count(500, 250, 850, 560, lambda c: max(c) > 40)
    spectrum_pixels = image.region_count(900, 250, 1300, 550, lambda c: max(c) - min(c) > 40)
    assert header_pixels > 200, f"Prism header missing: {header_pixels}"
    assert lens_pixels > 3000, f"Prism lens missing: {lens_pixels}"
    assert spectrum_pixels > 100, f"Prism dispersion/WebGL colors missing: {spectrum_pixels}"
    qa.ok(
        "real Prism pixels (nonblack %.2f, saturated %.3f, colors %d)"
        % (nonblack_ratio, sat_ratio, len(quantized))
    )

    crop, _ = qa.success(
        "real Prism crop",
        {"cards": [card], "crop": {"x": 450, "y": 250, "w": 300, "h": 200}},
    )
    assert (crop.width, crop.height) == (300, 200), "Prism crop dimensions"
    crop_nonblack = crop.region_count(0, 0, 300, 200, lambda c: max(c) > 40)
    assert crop_nonblack > 1500, f"Prism crop mostly blank: {crop_nonblack}"
    qa.ok(f"real Prism crop pixels ({crop_nonblack} nonblack)")


def test_security(qa: QA):
    hits = []

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            hits.append(self.path)
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.end_headers()
            self.wfile.write(b"network-should-not-be-reached")

        def log_message(self, *args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        base = f"http://127.0.0.1:{port}"
        html = f"""<style>html,body{{margin:0;width:100%;height:100%;background:#112233;overflow:hidden}}</style>
        <div style="position:absolute;left:0;top:0;width:100px;height:100px;background:#ff8800"></div>
        <script>
        fetch('{base}/fetch').catch(()=>{{}});
        const x=new XMLHttpRequest();try{{x.open('GET','{base}/xhr');x.send();}}catch(e){{}}
        try{{new WebSocket('ws://127.0.0.1:{port}/ws');}}catch(e){{}}
        try{{navigator.sendBeacon('{base}/beacon','x');}}catch(e){{}}
        try{{window.webkit.messageHandlers.prismArt.postMessage({{op:'zoom',value:1}});}}catch(e){{}}
        try{{alert('x');}}catch(e){{}}
        try{{confirm('x');}}catch(e){{}}
        try{{prompt('x');}}catch(e){{}}
        try{{window.open('{base}/popup');}}catch(e){{}}
        try{{window.print();}}catch(e){{}}
        fetch('file:///etc/passwd').catch(()=>{{}});
        </script>
        <img src="{base}/img"><img src="file:///etc/passwd">
        <iframe src="{base}/frame"></iframe><object data="{base}/object"></object>
        <link rel="stylesheet" href="{base}/style.css">"""
        card = make_card(0, "html", html, 400, 300, "Network Test")
        image, _ = qa.success("network/dialog/bridge isolation", {"cards": [card], "delay": 250})
        assert near(image.pixel(50, 50), (255, 136, 0)), f"isolated card body missing: {image.pixel(50, 50)}"
        assert near(image.pixel(320, 260), (17, 34, 51)), f"isolated card background: {image.pixel(320, 260)}"
        assert hits == [], f"network requests escaped CSP: {hits}"
        qa.ok("no network requests, dialogs, bridge or popups (CSP + sandbox)")

        # SVG-as-image external references and meta-refresh/navigation attempts.
        svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 400 300">
        <rect width="400" height="300" fill="#123456"/>
        <image href="{base}/svg.png" width="100" height="100"/>
        <style>@import url("{base}/svg.css");</style></svg>"""
        image, _ = qa.success("SVG external refs blocked", {"cards": [make_card(1, "svg", svg, 400, 300)], "delay": 150})
        assert near(image.pixel(20, 20), (18, 52, 86)), f"SVG fill: {image.pixel(20, 20)}"

        nav_html = f"""<meta http-equiv="refresh" content="0;url={base}/meta">
        <style>html,body{{margin:0;width:100%;height:100%;background:#223344}}</style>
        <script>try{{location.href='{base}/nav';}}catch(e){{}}</script>"""
        rc, out, err, _ = run_render(qa.binary, {"cards": [make_card(2, "html", nav_html, 400, 300)], "delay": 200})
        if rc == 0:
            if not out.startswith(PNG_SIG) or len(out) > MAX_PNG:
                raise AssertionError("navigation attempt produced invalid output")
        else:
            if out:
                raise AssertionError("navigation attempt wrote stdout on error")
            if not err.startswith(b"nekyia-render: "):
                raise AssertionError("navigation attempt error format")
        assert hits == [], f"navigation requests escaped: {hits}"
        qa.ok("meta-refresh / location navigation blocked")
    finally:
        server.shutdown()
        server.server_close()


def test_limits_and_errors(qa: QA):
    good = make_card(0, "html", "<div style='width:100%;height:100%;background:#123'></div>", 400, 300)
    secret_card = make_card(0, "html", f"<div>{SECRET_CONTENT}</div>", 400, 300, SECRET_TITLE)
    bad = [
        ("empty input", b"", None),
        ("invalid JSON", b"{not json", "invalid input"),
        ("zero cards", {"cards": []}, "expected 1 to 16 cards"),
        ("17 cards", {"cards": [make_card(i, "text", "x") for i in range(17)]}, "expected 1 to 16 cards"),
        ("bad version", {"cards": [make_card(0, v=2)]}, "invalid card"),
        ("uppercase id", {"cards": [make_card(0, id="A" * 32)]}, "invalid card"),
        ("bad kind", {"cards": [make_card(0, kind="video")]}, "invalid card"),
        ("card too small", {"cards": [make_card(0, width=100)]}, "invalid card"),
        ("negative created", {"cards": [make_card(0, created=-1)]}, "invalid card"),
        ("parent self", {"cards": [make_card(0, parent="0" * 32)]}, "invalid card"),
        ("image URL rejected", {"cards": [make_card(0, kind="image", content="http://example.com/a.png")]}, "invalid card"),
        ("bad image base64", {"cards": [make_card(0, kind="image", content="data:image/png;base64,!!!!")]}, "invalid card"),
        ("crop outside", {"cards": [good], "crop": {"x": 350, "y": 0, "w": 100, "h": 100}}, "crop outside viewport"),
        ("crop negative", {"cards": [good], "crop": {"x": -1, "y": 0, "w": 10, "h": 10}}, "invalid crop"),
        ("crop zero", {"cards": [good], "crop": {"x": 0, "y": 0, "w": 0, "h": 10}}, "invalid crop"),
        ("multi width", {"cards": [good, make_card(1, "text", "b")], "width": 300}, "width and height apply to one card"),
        ("multi crop", {"cards": [good, make_card(1, "text", "b")], "crop": {"x": 0, "y": 0, "w": 10, "h": 10}}, "crop applies to one card"),
        ("columns zero", {"cards": [good, make_card(1, "text", "b")], "columns": 0}, "invalid columns"),
        ("columns too many", {"cards": [good, make_card(1, "text", "b")], "columns": 7}, "invalid columns"),
        ("negative delay", {"cards": [good], "delay": -1}, "invalid delay"),
        ("delay too large", {"cards": [good], "delay": 10001}, "invalid delay"),
        ("negative time", {"cards": [good], "time": -1}, "invalid time"),
        ("time too large", {"cards": [good], "time": 3_600_001}, "invalid time"),
        ("width too large", {"cards": [good], "width": 2401}, "invalid width"),
        ("height too small", {"cards": [good], "height": 15}, "invalid height"),
        ("content too large", {"cards": [secret_card | {"content": "x" * (5 * 1024 * 1024 + 1)}]}, "card content too large"),
    ]
    for name, payload, expected in bad:
        qa.failure(name, payload, expected=expected, secret=SECRET_CONTENT)
        # Also ensure secret titles never leak through validation errors.
        if isinstance(payload, dict):
            rc, out, err, _ = run_render(qa.binary, payload, timeout=15)
            if rc != 0 and (SECRET_TITLE.encode() in err or SECRET_CONTENT.encode() in err):
                raise AssertionError(f"{name}: stderr leaked card source/title")
    qa.ok("error stderr never leaks card title/content")

    # Output > 4 MiB must be downscaled until it fits.
    noise = """<style>html,body{margin:0;width:100%;height:100%;overflow:hidden;background:#000}canvas{display:block;width:100%;height:100%}</style>
    <canvas id="c" width="1500" height="1500"></canvas><script>
    const c=document.getElementById('c'),g=c.getContext('2d'),d=g.createImageData(1500,1500),u=d.data;
    let s=123456789;for(let i=0;i<u.length;i+=4){s=(Math.imul(s,1664525)+1013904223)>>>0;u[i]=s>>>24;u[i+1]=(s>>>16)&255;u[i+2]=(s>>>8)&255;u[i+3]=255;}
    g.putImageData(d,0,0);</script>"""
    card = make_card(0, "html", noise, 1500, 1500, "Noise")
    rc, out, err, elapsed = run_render(qa.binary, {"cards": [card]}, timeout=40)
    if rc != 0:
        raise AssertionError(f"noise render failed: {err[:200]!r}")
    if err:
        raise AssertionError(f"noise render wrote stderr: {err[:200]!r}")
    if not out.startswith(PNG_SIG) or len(out) > MAX_PNG:
        raise AssertionError(f"noise output exceeds 4 MiB or is not PNG: {len(out)}")
    width, height, _ = png_info(out)
    assert width < 1500 and height < 1500, f"expected downscale, got {width}x{height}"
    assert width > 100 and height > 100, f"over-downscaled: {width}x{height}"
    qa.ok(f"PNG > 4 MiB downscaled to {width}x{height}, {len(out)} bytes ({elapsed:.2f}s)")


def compile_helper(tmp: Path) -> Path:
    if not SWIFT_SOURCES:
        raise RuntimeError("no Swift sources found")
    binary = tmp / "nekyia-render"
    cmd = ["swiftc", "-O", "-swift-version", "5", *[str(p) for p in SWIFT_SOURCES], "-o", str(binary)]
    log("swiftc: " + " ".join(cmd))
    proc = subprocess.run(cmd, cwd=str(REPO_ROOT), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if proc.returncode != 0:
        sys.stderr.write(proc.stdout.decode(errors="replace"))
        sys.stderr.write(proc.stderr.decode(errors="replace"))
        raise RuntimeError(f"swiftc failed with exit {proc.returncode}")
    if proc.stderr.strip():
        sys.stderr.write(proc.stderr.decode(errors="replace"))
    log("PASS  swiftc -O -swift-version 5")
    return binary


def main() -> int:
    parser = argparse.ArgumentParser(description="Autonomous QA for Prism art-render helper")
    parser.add_argument("--binary", type=Path, help="use an existing nekyia-render binary instead of compiling")
    parser.add_argument("--keep", action="store_true", help="keep temporary fixtures/binary")
    args = parser.parse_args()

    tmp = Path(tempfile.mkdtemp(prefix="nekyia-art-render-qa-"))
    try:
        binary = args.binary.resolve() if args.binary else compile_helper(tmp)
        if not binary.is_file():
            raise RuntimeError(f"helper binary not found: {binary}")
        qa = QA(binary)
        test_single_formats(qa)
        test_crop_and_override(qa)
        test_time_and_delay(qa)
        test_contact_sheet(qa)
        test_real_prism(qa, tmp)
        test_security(qa)
        test_limits_and_errors(qa)
        log(f"art-render QA OK ({qa.passed} checks)")
        if args.keep:
            log(f"kept temp dir: {tmp}")
        return 0
    except Exception as error:  # noqa: BLE001 - QA must report any failure
        sys.stderr.write(f"art-render QA FAILED: {error}\n")
        if args.keep:
            sys.stderr.write(f"kept temp dir: {tmp}\n")
        return 1
    finally:
        if not args.keep:
            shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
