#!/usr/bin/env python3
"""Generate ROOTKIT app icons (.svg, .png, .icns, .ico) and boot splash (.png).

Run from the repository root:
    python3 tools/generate_logo.py

Requires: rsvg-convert (librsvg), Pillow (PIL), and iconutil (macOS, for .icns).
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "packaging"

# Exact match for project.godot default_clear_color Color(0.016, 0.031, 0.027, 1)
BG_HEX = "#040807"

ICON_SVG = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">
  <defs>
    <radialGradient id="bgGrad" cx="50%" cy="44%" r="58%">
      <stop offset="0%" stop-color="#0d241c"/>
      <stop offset="58%" stop-color="#06120e"/>
      <stop offset="100%" stop-color="{BG_HEX}"/>
    </radialGradient>
    <linearGradient id="frameGrad" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#4ef2ff" stop-opacity="0.85"/>
      <stop offset="50%" stop-color="#00ff88" stop-opacity="0.9"/>
      <stop offset="100%" stop-color="#1f6b4b" stop-opacity="0.85"/>
    </linearGradient>
    <linearGradient id="coreGrad" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#0d291f"/>
      <stop offset="100%" stop-color="#040c09"/>
    </linearGradient>
    <filter id="greenGlow" x="-30%" y="-30%" width="160%" height="160%">
      <feGaussianBlur stdDeviation="12" result="blur"/>
      <feMerge>
        <feMergeNode in="blur"/>
        <feMergeNode in="SourceGraphic"/>
      </feMerge>
    </filter>
    <filter id="cyanGlow" x="-40%" y="-40%" width="180%" height="180%">
      <feGaussianBlur stdDeviation="8" result="blur"/>
      <feMerge>
        <feMergeNode in="blur"/>
        <feMergeNode in="SourceGraphic"/>
      </feMerge>
    </filter>
    <clipPath id="squircle">
      <rect x="88" y="88" width="848" height="848" rx="188" ry="188"/>
    </clipPath>
  </defs>

  <!-- Outer rounded macOS-balanced chassis -->
  <rect x="88" y="88" width="848" height="848" rx="188" ry="188" fill="url(#bgGrad)"/>

  <!-- Subtle tactical grid & circuit traces clipped inside chassis -->
  <g clip-path="url(#squircle)">
    <g stroke="#113125" stroke-width="2" opacity="0.75">
      <line x1="88" y1="224" x2="936" y2="224"/>
      <line x1="88" y1="352" x2="936" y2="352"/>
      <line x1="88" y1="480" x2="936" y2="480"/>
      <line x1="88" y1="608" x2="936" y2="608"/>
      <line x1="88" y1="736" x2="936" y2="736"/>
      <line x1="224" y1="88" x2="224" y2="936"/>
      <line x1="352" y1="88" x2="352" y2="936"/>
      <line x1="480" y1="88" x2="480" y2="936"/>
      <line x1="608" y1="88" x2="608" y2="936"/>
      <line x1="736" y1="88" x2="736" y2="936"/>
    </g>

    <!-- Diagonal bus traces radiating from core -->
    <g stroke="#297a63" stroke-width="10" stroke-linecap="round" fill="none" opacity="0.65">
      <polyline points="512,188 512,118"/>
      <polyline points="512,836 512,906"/>
      <polyline points="188,512 118,512"/>
      <polyline points="836,512 906,512"/>
      <polyline points="292,292 224,224 164,224"/>
      <polyline points="732,292 800,224 860,224"/>
      <polyline points="292,732 224,800 164,800"/>
      <polyline points="732,732 800,800 860,800"/>
    </g>

    <!-- Subtle top phosphor scan highlight -->
    <rect x="88" y="88" width="848" height="18" fill="#8cffb8" opacity="0.10"/>
  </g>

  <!-- Chassis border -->
  <rect x="88" y="88" width="848" height="848" rx="188" ry="188"
        fill="none" stroke="url(#frameGrad)" stroke-width="18"/>

  <!-- Outer chamfered diamond ring (isometric arena echo) -->
  <polygon points="512,178 846,512 512,846 178,512"
           fill="url(#coreGrad)" stroke="#00ff88" stroke-width="22"
           stroke-linejoin="round" filter="url(#greenGlow)"/>

  <!-- Inner precision cyan rail -->
  <polygon points="512,232 792,512 512,792 232,512"
           fill="none" stroke="#4ef2ff" stroke-width="8"
           stroke-linejoin="round" opacity="0.72"/>

  <!-- Cardinal circuit nodes -->
  <g filter="url(#cyanGlow)">
    <circle cx="512" cy="178" r="22" fill="#4ef2ff"/>
    <circle cx="846" cy="512" r="22" fill="#4ef2ff"/>
    <circle cx="512" cy="846" r="22" fill="#4ef2ff"/>
    <circle cx="178" cy="512" r="22" fill="#4ef2ff"/>
  </g>
  <g fill="{BG_HEX}">
    <circle cx="512" cy="178" r="9"/>
    <circle cx="846" cy="512" r="9"/>
    <circle cx="512" cy="846" r="9"/>
    <circle cx="178" cy="512" r="9"/>
  </g>

  <!-- Bold geometric >_ rootkit sigil (legible down to 16px) -->
  <g filter="url(#greenGlow)" stroke-linecap="round" stroke-linejoin="round">
    <polyline points="392,434 494,512 392,590"
              fill="none" stroke="#8cffb8" stroke-width="52"/>
    <line x1="524" y1="586" x2="646" y2="586"
          stroke="#4ef2ff" stroke-width="48"/>
  </g>

  <!-- Breach indicator pip on top-right trace vertex -->
  <circle cx="800" cy="224" r="18" fill="#ff3b5c" filter="url(#cyanGlow)"/>
</svg>
"""


def _wordmark_paths(x0: float, y0: float, h: float, w: float, gap: float) -> str:
    """Clean geometric vector paths for R O O T K I T (zero system font deps)."""
    letters = []

    def add(d: str) -> None:
        letters.append(d)

    cx = x0
    # R
    add(f"M {cx},{y0+h} V {y0} H {cx+w*0.72} L {cx+w},{y0+h*0.22} V {y0+h*0.42} "
        f"L {cx+w*0.72},{y0+h*0.56} H {cx} M {cx+w*0.55},{y0+h*0.56} L {cx+w},{y0+h}")
    cx += w + gap
    # O
    add(f"M {cx+w*0.2},{y0} H {cx+w*0.8} L {cx+w},{y0+h*0.2} V {y0+h*0.8} "
        f"L {cx+w*0.8},{y0+h} H {cx+w*0.2} L {cx},{y0+h*0.8} V {y0+h*0.2} Z")
    cx += w + gap
    # O
    add(f"M {cx+w*0.2},{y0} H {cx+w*0.8} L {cx+w},{y0+h*0.2} V {y0+h*0.8} "
        f"L {cx+w*0.8},{y0+h} H {cx+w*0.2} L {cx},{y0+h*0.8} V {y0+h*0.2} Z")
    cx += w + gap
    # T
    add(f"M {cx},{y0} H {cx+w} M {cx+w*0.5},{y0} V {y0+h}")
    cx += w + gap
    # K
    add(f"M {cx},{y0} V {y0+h} M {cx+w},{y0} L {cx+w*0.18},{y0+h*0.52} L {cx+w},{y0+h}")
    cx += w + gap
    # I
    iw = w * 0.56
    add(f"M {cx},{y0} H {cx+iw} M {cx+iw*0.5},{y0} V {y0+h} M {cx},{y0+h} H {cx+iw}")
    cx += iw + gap
    # T
    add(f"M {cx},{y0} H {cx+w} M {cx+w*0.5},{y0} V {y0+h}")

    return " ".join(letters)


def build_splash_svg() -> str:
    # Center the 7-letter geometric wordmark horizontally inside 960px.
    # Total width = 6*w + 0.56*w + 6*gap
    w, h, gap = 54.0, 74.0, 22.0
    total_w = 6.56 * w + 6.0 * gap
    x0 = (960.0 - total_w) / 2.0
    y0 = 338.0
    word_d = _wordmark_paths(x0, y0, h, w, gap)

    # Inline scaled copy of the emblem centered at (480, 178)
    # 1024 -> 264 scale = 0.2578125; translate(348, 46)
    return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 960 540" width="960" height="540">
  <defs>
    <radialGradient id="sBg" cx="50%" cy="38%" r="55%">
      <stop offset="0%" stop-color="#0b1f18"/>
      <stop offset="62%" stop-color="#050d0b"/>
      <stop offset="100%" stop-color="{BG_HEX}"/>
    </radialGradient>
    <radialGradient id="bgGrad" cx="50%" cy="44%" r="58%">
      <stop offset="0%" stop-color="#0d241c"/>
      <stop offset="58%" stop-color="#06120e"/>
      <stop offset="100%" stop-color="{BG_HEX}"/>
    </radialGradient>
    <linearGradient id="frameGrad" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#4ef2ff" stop-opacity="0.88"/>
      <stop offset="50%" stop-color="#00ff88" stop-opacity="0.92"/>
      <stop offset="100%" stop-color="#1f6b4b" stop-opacity="0.88"/>
    </linearGradient>
    <linearGradient id="coreGrad" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#0d291f"/>
      <stop offset="100%" stop-color="#040c09"/>
    </linearGradient>
    <linearGradient id="ruleGrad" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#00ff88" stop-opacity="0"/>
      <stop offset="25%" stop-color="#00ff88" stop-opacity="0.8"/>
      <stop offset="50%" stop-color="#4ef2ff" stop-opacity="0.95"/>
      <stop offset="75%" stop-color="#00ff88" stop-opacity="0.8"/>
      <stop offset="100%" stop-color="#00ff88" stop-opacity="0"/>
    </linearGradient>
    <filter id="greenGlow" x="-30%" y="-30%" width="160%" height="160%">
      <feGaussianBlur stdDeviation="8" result="blur"/>
      <feMerge>
        <feMergeNode in="blur"/>
        <feMergeNode in="SourceGraphic"/>
      </feMerge>
    </filter>
    <filter id="textGlow" x="-20%" y="-40%" width="140%" height="180%">
      <feGaussianBlur stdDeviation="5" result="blur"/>
      <feMerge>
        <feMergeNode in="blur"/>
        <feMergeNode in="SourceGraphic"/>
      </feMerge>
    </filter>
  </defs>

  <rect x="0" y="0" width="960" height="540" fill="url(#sBg)"/>

  <!-- Centered emblem -->
  <g transform="translate(348, 44) scale(0.2578125)">
    <rect x="88" y="88" width="848" height="848" rx="188" ry="188" fill="url(#bgGrad)" stroke="url(#frameGrad)" stroke-width="20"/>
    <polygon points="512,178 846,512 512,846 178,512"
             fill="url(#coreGrad)" stroke="#00ff88" stroke-width="24"
             stroke-linejoin="round" filter="url(#greenGlow)"/>
    <polygon points="512,232 792,512 512,792 232,512"
             fill="none" stroke="#4ef2ff" stroke-width="10" stroke-linejoin="round" opacity="0.75"/>
    <circle cx="512" cy="178" r="22" fill="#4ef2ff"/>
    <circle cx="846" cy="512" r="22" fill="#4ef2ff"/>
    <circle cx="512" cy="846" r="22" fill="#4ef2ff"/>
    <circle cx="178" cy="512" r="22" fill="#4ef2ff"/>
    <g stroke-linecap="round" stroke-linejoin="round" filter="url(#greenGlow)">
      <polyline points="392,434 494,512 392,590" fill="none" stroke="#8cffb8" stroke-width="54"/>
      <line x1="524" y1="586" x2="646" y2="586" stroke="#4ef2ff" stroke-width="50"/>
    </g>
    <circle cx="800" cy="224" r="20" fill="#ff3b5c"/>
  </g>

  <!-- Vector geometric ROOTKIT wordmark -->
  <path d="{word_d}" fill="none" stroke="#8cffb8" stroke-width="9.5"
        stroke-linecap="round" stroke-linejoin="round" filter="url(#textGlow)"/>

  <!-- Scanline accent bar -->
  <rect x="210" y="444" width="540" height="3" fill="url(#ruleGrad)"/>

  <!-- Minimal terminal progress pips -->
  <g fill="#4ef2ff" opacity="0.78">
    <rect x="444" y="468" width="16" height="5" rx="1"/>
    <rect x="472" y="468" width="16" height="5" rx="1" fill="#8cffb8"/>
    <rect x="500" y="468" width="16" height="5" rx="1"/>
  </g>
</svg>
"""


def render_svg(svg_path: Path, png_path: Path, width: int, height: int) -> None:
    subprocess.run(
        ["rsvg-convert", "-w", str(width), "-h", str(height), str(svg_path), "-o", str(png_path)],
        check=True,
    )


def main() -> int:
    OUT.mkdir(parents=True, exist_ok=True)
    icon_svg = OUT / "icon.svg"
    icon_png = OUT / "icon.png"
    icon_icns = OUT / "icon.icns"
    icon_ico = OUT / "icon.ico"
    splash_png = OUT / "logo_splash.png"

    icon_svg.write_text(ICON_SVG, encoding="utf-8")
    render_svg(icon_svg, icon_png, 1024, 1024)

    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        # Splash SVG -> PNG
        splash_svg = tmp_path / "splash.svg"
        splash_svg.write_text(build_splash_svg(), encoding="utf-8")
        render_svg(splash_svg, splash_png, 960, 540)

        # Windows multi-size .ico
        base = Image.open(icon_png).convert("RGBA")
        base.save(
            icon_ico,
            format="ICO",
            sizes=[(16, 16), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
        )

        # macOS multi-size .icns (16..1024)
        base.save(icon_icns, format="ICNS")

    for p in (icon_svg, icon_png, icon_icns, icon_ico, splash_png):
        if p.exists():
            print(f"wrote {p.relative_to(ROOT)} ({p.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
