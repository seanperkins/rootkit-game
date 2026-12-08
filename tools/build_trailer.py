#!/usr/bin/env python3
"""Assemble ROOTKIT's 48 s beat-synced 120 BPM darksynth trailer and 4 focused
gameplay loops (GIF + MP4) from frames/SFX recorded by tools/capture_site_media.sh.

Run from the repository root after tools/capture_site_media.sh:
    python3 tools/build_trailer.py

Outputs:
    .site/media/trailer.mp4           (1920x1080, 60 fps, H.264 + AAC 48 kHz)
    .site/media/trailer-poster.png    (1920x1080 poster frame)
    .site/media/clips/combat.{mp4,gif}
    .site/media/clips/compile.{mp4,gif}
    .site/media/clips/bosses.{mp4,gif}
    .site/media/clips/collapse.{mp4,gif}
"""
from __future__ import annotations

import json
import math
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
WORK = ROOT / ".tmp" / "trailer-work"
BUILD = WORK / "build"
SITE_MEDIA = ROOT / ".site" / "media"
CLIPS_OUT = SITE_MEDIA / "clips"
MUSIC = ROOT / "audio" / "music"
LOGO_SPLASH = ROOT / "packaging" / "logo_splash.png"

W, H = 1920, 1080
FPS = 60

# Exact ROOTKIT palette (matches tools/manual_template.html)
C_GROUND = (5, 9, 8)
C_SURFACE = (11, 19, 16)
C_RULE = (27, 51, 41)
C_RULE_HI = (43, 84, 67)
C_PHOSPHOR = (140, 255, 184)
C_CYAN = (96, 240, 255)
C_DIM = (89, 158, 122)
C_AMBER = (255, 191, 64)
C_ALERT = (255, 115, 112)
C_VIOLET = (179, 167, 255)


def run_ffmpeg(args: list[str], label: str) -> None:
    cmd = ["ffmpeg", "-y", "-v", "error", *args]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        raise RuntimeError(f"ffmpeg failed ({label}):\n{res.stderr}\ncmd: {' '.join(cmd)}")


def load_font(candidates: list[str], size: int, index: int = 0) -> ImageFont.FreeTypeFont:
    for p in candidates:
        path = Path(p)
        if path.exists():
            try:
                return ImageFont.truetype(str(path), size=size, index=index)
            except OSError:
                continue
    return ImageFont.load_default()


FONT_DISPLAY = [
    "/System/Library/Fonts/Avenir Next Condensed.ttc",
    "/System/Library/Fonts/HelveticaNeue.ttc",
    "/System/Library/Fonts/Supplemental/Courier New Bold.ttf",
]
FONT_MONO = [
    "/System/Library/Fonts/Menlo.ttc",
    "/System/Library/Fonts/Monaco.ttf",
    "/System/Library/Fonts/Supplemental/Courier New.ttf",
]


def draw_iso_bg(img: Image.Image, accent: tuple[int, int, int] = C_RULE) -> None:
    draw = ImageDraw.Draw(img)
    # Subtle isometric 60-degree lattice lines matching the Field Manual & game backdrop
    step = 110
    col = (
        int(C_GROUND[0] * 0.72 + accent[0] * 0.28),
        int(C_GROUND[1] * 0.72 + accent[1] * 0.28),
        int(C_GROUND[2] * 0.72 + accent[2] * 0.28),
    )
    for x in range(-H * 2, W + H * 2, step):
        draw.line([(x, 0), (x + H * 2, H)], fill=col, width=1)
        draw.line([(x, 0), (x - H * 2, H)], fill=col, width=1)
    # Subtle dark vignette around edges
    vig = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    vd = ImageDraw.Draw(vig)
    for i in range(0, 120, 6):
        alpha = int(115 * (1.0 - i / 120.0) ** 2)
        vd.rectangle([i, i, W - 1 - i, H - 1 - i], outline=(0, 0, 0, alpha), width=6)
    img.paste(Image.alpha_composite(img.convert("RGBA"), vig).convert("RGB"))


def make_kinetic_card(
    out_path: Path,
    headline: str,
    subline: str,
    pill: str,
    accent: tuple[int, int, int] = C_PHOSPHOR,
    tag: str = "// ROOTKIT",
) -> None:
    img = Image.new("RGB", (W, H), C_GROUND)
    draw_iso_bg(img, accent=accent)

    # Glow layer for headline
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    f_head = load_font(FONT_DISPLAY, 132, index=0)
    f_sub = load_font(FONT_MONO, 34, index=0)
    f_pill = load_font(FONT_MONO, 24, index=0)
    f_tag = load_font(FONT_MONO, 22, index=0)

    # Corner framing brackets
    m = 72
    blen = 48
    for (x0, y0, sx, sy) in [(m, m, 1, 1), (W - m, m, -1, 1), (m, H - m, 1, -1), (W - m, H - m, -1, -1)]:
        gd.line([(x0, y0), (x0 + sx * blen, y0)], fill=(*accent, 210), width=3)
        gd.line([(x0, y0), (x0, y0 + sy * blen)], fill=(*accent, 210), width=3)

    # Headline centered
    hb = gd.textbbox((0, 0), headline, font=f_head)
    hw, hh = hb[2] - hb[0], hb[3] - hb[1]
    hx = (W - hw) // 2
    hy = H // 2 - hh - 22
    gd.text((hx, hy), headline, font=f_head, fill=(*accent, 150))
    glow = glow.filter(ImageFilter.GaussianBlur(radius=14))

    rgba = Image.alpha_composite(img.convert("RGBA"), glow)
    d = ImageDraw.Draw(rgba)

    # Top tag
    tb = d.textbbox((0, 0), tag, font=f_tag)
    tw = tb[2] - tb[0]
    d.text(((W - tw) // 2, hy - 68), tag, font=f_tag, fill=(*C_DIM, 230))

    # Crisp headline + rule
    d.text((hx, hy), headline, font=f_head, fill=(*accent, 255))
    rule_y = hy + hh + 34
    rule_w = min(max(hw + 140, 720), W - 260)
    d.line([((W - rule_w) // 2, rule_y), ((W + rule_w) // 2, rule_y)], fill=(*accent, 190), width=2)

    # Subline
    sb = d.textbbox((0, 0), subline, font=f_sub)
    sw = sb[2] - sb[0]
    d.text(((W - sw) // 2, rule_y + 32), subline, font=f_sub, fill=(*C_PHOSPHOR, 245))

    # Detail pill
    pb = d.textbbox((0, 0), pill, font=f_pill)
    pw, ph = pb[2] - pb[0], pb[3] - pb[1]
    px0 = (W - pw) // 2 - 28
    py0 = rule_y + 108
    px1 = (W + pw) // 2 + 28
    py1 = py0 + ph + 24
    d.rounded_rectangle([px0, py0, px1, py1], radius=6, fill=(*C_SURFACE, 235), outline=(*accent, 185), width=2)
    d.text(((W - pw) // 2, py0 + 11), pill, font=f_pill, fill=(*C_AMBER, 255))

    # Re-draw crisp corner brackets on top
    for (x0, y0, sx, sy) in [(m, m, 1, 1), (W - m, m, -1, 1), (m, H - m, 1, -1), (W - m, H - m, -1, -1)]:
        d.line([(x0, y0), (x0 + sx * blen, y0)], fill=(*accent, 235), width=3)
        d.line([(x0, y0), (x0, y0 + sy * blen)], fill=(*accent, 235), width=3)

    rgba.convert("RGB").save(out_path)


def make_logo_card(out_path: Path, line1: str, line2: str, line3: str = "") -> None:
    img = Image.new("RGB", (W, H), C_GROUND)
    draw_iso_bg(img, accent=C_RULE)

    splash = Image.open(LOGO_SPLASH).convert("RGBA")
    # Place logo cleanly in the upper-middle 68% of the 1080p frame
    target_w = 1120
    target_h = int(splash.height * target_w / splash.width)
    splash = splash.resize((target_w, target_h), Image.Resampling.LANCZOS)

    rgba = img.convert("RGBA")
    lx = (W - target_w) // 2
    ly = 110
    # Soft dark backdrop glow behind logo so grid doesn't distract
    rgba.paste(splash, (lx, ly), splash)

    d = ImageDraw.Draw(rgba)
    f_l1 = load_font(FONT_MONO, 30, index=0)
    f_l2 = load_font(FONT_MONO, 24, index=0)
    f_l3 = load_font(FONT_MONO, 22, index=0)

    y = ly + target_h + 26
    for text, font, color in [
        (line1, f_l1, C_PHOSPHOR),
        (line2, f_l2, C_AMBER),
        (line3, f_l3, C_DIM),
    ]:
        if not text:
            continue
        bb = d.textbbox((0, 0), text, font=font)
        tw, th = bb[2] - bb[0], bb[3] - bb[1]
        d.text(((W - tw) // 2, y), text, font=font, fill=(*color, 250))
        y += th + 20

    # Crisp corner brackets
    m = 64
    blen = 42
    for (x0, y0, sx, sy) in [(m, m, 1, 1), (W - m, m, -1, 1), (m, H - m, 1, -1), (W - m, H - m, -1, -1)]:
        d.line([(x0, y0), (x0 + sx * blen, y0)], fill=(*C_PHOSPHOR, 210), width=3)
        d.line([(x0, y0), (x0, y0 + sy * blen)], fill=(*C_PHOSPHOR, 210), width=3)

    rgba.convert("RGB").save(out_path)


def make_callout_overlay(out_path: Path, text: str, accent: tuple[int, int, int] = C_PHOSPHOR, y0: int = 186) -> None:
    """Transparent 1920x1080 RGBA overlay with a sleek HUD-safe pill banner below the
    subnet timer/collapse header without covering gameplay or exploit rows."""
    rgba = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(rgba)
    f = load_font(FONT_MONO, 26, index=0)
    bb = d.textbbox((0, 0), text, font=f)
    tw, th = bb[2] - bb[0], bb[3] - bb[1]
    pad_x, pad_y = 28, 12
    x0 = (W - tw) // 2 - pad_x
    x1 = (W + tw) // 2 + pad_x
    y1 = y0 + th + pad_y * 2
    d.rounded_rectangle([x0, y0, x1, y1], radius=6, fill=(5, 9, 8, 205), outline=(*accent, 230), width=2)
    # Left accent bar
    d.rectangle([x0 + 2, y0 + 2, x0 + 8, y1 - 2], fill=(*accent, 255))
    d.text(((W - tw) // 2 + 3, y0 + pad_y - 1), text, font=f, fill=(*C_PHOSPHOR, 255))
    rgba.save(out_path)


def load_clip_meta(clip: str) -> dict:
    meta_path = WORK / clip / "meta.json"
    if not meta_path.exists():
        raise FileNotFoundError(f"Missing {meta_path} — run tools/capture_site_media.sh first")
    return json.loads(meta_path.read_text())


def render_clip_segment(
    clip: str,
    start_s: float,
    dur_s: float,
    out_mp4: Path,
    overlay_png: Path | None = None,
    sfx_gain: float = 0.55,
) -> None:
    """Slice [start_s, start_s + dur_s] from a recorded 60fps clip + synced SFX."""
    meta = load_clip_meta(clip)
    warmup_s = float(meta["warmup_frames"]) / FPS
    start_frame = int(round(start_s * FPS))
    max_frames = int(meta["frames"])
    need_frames = int(round(dur_s * FPS))
    if start_frame + need_frames > max_frames:
        start_frame = max(0, max_frames - need_frames)

    frames_pat = str(WORK / clip / "frames" / "f_%04d.jpg")
    if not (WORK / clip / "frames" / "f_0000.jpg").exists():
        frames_pat = str(WORK / clip / "frames" / "f_%04d.png")
    sfx_wav = WORK / clip / "sfx.wav"
    audio_start = warmup_s + (start_frame / FPS)

    inputs = [
        "-framerate", str(FPS),
        "-start_number", str(start_frame),
        "-i", frames_pat,
        "-ss", f"{audio_start:.4f}",
        "-t", f"{dur_s:.4f}",
        "-i", str(sfx_wav),
    ]
    if overlay_png is not None:
        inputs += ["-loop", "1", "-t", f"{dur_s:.4f}", "-i", str(overlay_png)]
        # Fade overlay smoothly in (0.2s) and out (0.25s)
        fade_out_t = max(0.0, dur_s - 0.30)
        vf = (
            f"[2:v]format=rgba,fade=t=in:st=0.15:d=0.22:alpha=1,"
            f"fade=t=out:st={fade_out_t:.3f}:d=0.25:alpha=1[ov];"
            f"[0:v]scale={W}:{H},format=yuv420p[base];"
            f"[base][ov]overlay=0:0:shortest=1,format=yuv420p[v]"
        )
    else:
        vf = f"[0:v]scale={W}:{H},format=yuv420p[v]"

    af = (
        f"[1:a]aresample=48000,volume={sfx_gain:.3f},"
        f"afade=t=in:st=0:d=0.05,afade=t=out:st={max(0.0, dur_s - 0.06):.3f}:d=0.06[a]"
    )

    run_ffmpeg(
        [
            *inputs,
            "-filter_complex", f"{vf};{af}",
            "-map", "[v]",
            "-map", "[a]",
            "-t", f"{dur_s:.4f}",
            "-r", str(FPS),
            "-c:v", "libx264", "-preset", "fast", "-crf", "14", "-pix_fmt", "yuv420p",
            "-c:a", "pcm_s16le", "-ar", "48000", "-ac", "2",
            str(out_mp4),
        ],
        f"segment {clip} {start_s}+{dur_s}",
    )


def render_card_segment(
    card_png: Path,
    dur_s: float,
    out_mp4: Path,
    zoom_rate: float = 0.0,
    fade_in: float = 0.0,
    fade_out: float = 0.0,
) -> None:
    """Turn a 1920x1080 card PNG into a 60fps video segment with silent 48kHz audio."""
    frames = int(round(dur_s * FPS))
    if zoom_rate > 0.0:
        z_expr = f"1+{zoom_rate:.6f}*on/{frames}"
        v_chain = (
            f"scale=2560:1440,"
            f"zoompan=z='{z_expr}':d={frames}:x='iw/2-(iw/zoom/2)':y='ih/2-(ih/zoom/2)':s={W}x{H}:fps={FPS}"
        )
    else:
        v_chain = f"scale={W}:{H},fps={FPS}"

    if fade_in > 0.0:
        v_chain += f",fade=t=in:st=0:d={fade_in:.3f}"
    if fade_out > 0.0:
        v_chain += f",fade=t=out:st={max(0.0, dur_s - fade_out):.3f}:d={fade_out:.3f}"
    v_chain += ",format=yuv420p"

    run_ffmpeg(
        [
            "-loop", "1", "-t", f"{dur_s:.4f}", "-i", str(card_png),
            "-f", "lavfi", "-t", f"{dur_s:.4f}", "-i", "anullsrc=r=48000:cl=stereo",
            "-vf", v_chain,
            "-map", "0:v", "-map", "1:a",
            "-t", f"{dur_s:.4f}",
            "-r", str(FPS),
            "-c:v", "libx264", "-preset", "fast", "-crf", "14", "-pix_fmt", "yuv420p",
            "-c:a", "pcm_s16le", "-ar", "48000", "-ac", "2",
            str(out_mp4),
        ],
        f"card {card_png.name}",
    )


def build_soundtrack(out_wav: Path) -> None:
    """Build an exact 48.000 s (24 bars @ 120 BPM) escalating darksynth soundtrack
    directly from ROOTKIT's loop-exact 16.000 s (8-bar) stems in audio/music/."""
    # All stems are 16.000s (8 bars at 120 BPM) and phase-locked to bar 0!
    # Timeline layout (bars 1..24 = 0..48s):
    #   0.0 -  4.0s (bars  1- 2): hub_ambient (fade in 0.6s, fade out 0.4s at 4.0)
    #   4.0 - 12.0s (bars  3- 6): subnet1_base (4..12) + subnet1_high fading in (8..12)
    #  12.0 - 20.0s (bars  7-10): subnet1_high (12..20, offset 0..8)
    #  20.0 - 26.0s (bars 11-13): subnet2_high (20..26, offset 4..10)
    #  26.0 - 44.0s (bars 14-22): subnet3_high (26..44, looped) + boss_layer (30..44)
    #  44.0 - 48.0s (bars 23-24): hub_ambient resolve + smooth fadeout (46.4..48.0)
    inputs = [
        "-stream_loop", "-1", "-i", str(MUSIC / "hub_ambient.ogg"),   # 0
        "-stream_loop", "-1", "-i", str(MUSIC / "subnet1_base.ogg"),  # 1
        "-stream_loop", "-1", "-i", str(MUSIC / "subnet1_high.ogg"),  # 2
        "-stream_loop", "-1", "-i", str(MUSIC / "subnet2_high.ogg"),  # 3
        "-stream_loop", "-1", "-i", str(MUSIC / "subnet3_high.ogg"),  # 4
        "-stream_loop", "-1", "-i", str(MUSIC / "boss_layer.ogg"),    # 5
    ]

    fc = ";".join([
        # Intro ambient: 0.0 -> 4.3s
        "[0:a]aresample=48000,atrim=0:4.3,asetpts=PTS-STARTPTS,afade=t=in:st=0:d=0.5,afade=t=out:st=3.8:d=0.5,volume=0.88[m_intro]",
        # Subnet 1 base: 4.0 -> 12.3s (phase-aligned at 4.0s)
        "[1:a]aresample=48000,atrim=4.0:12.3,asetpts=PTS-STARTPTS,afade=t=in:st=0:d=0.15,afade=t=out:st=7.9:d=0.4,volume=0.82,adelay=4000|4000[m_s1b]",
        # Subnet 1 high: 8.0 -> 20.3s (phase-aligned at 8.0s)
        "[2:a]aresample=48000,atrim=8.0:20.3,asetpts=PTS-STARTPTS,afade=t=in:st=0:d=0.4,afade=t=out:st=11.9:d=0.4,volume=0.88,adelay=8000|8000[m_s1h]",
        # Subnet 2 high: 20.0 -> 26.3s (phase-aligned at 4.0s mod 16)
        "[3:a]aresample=48000,atrim=4.0:10.3,asetpts=PTS-STARTPTS,afade=t=in:st=0:d=0.25,afade=t=out:st=5.9:d=0.4,volume=0.90,adelay=20000|20000[m_s2h]",
        # Subnet 3 high: 26.0 -> 44.3s (phase-aligned at 10.0s mod 16)
        "[4:a]aresample=48000,atrim=10.0:28.3,asetpts=PTS-STARTPTS,afade=t=in:st=0:d=0.25,afade=t=out:st=17.8:d=0.5,volume=0.88,adelay=26000|26000[m_s3h]",
        # Boss layer kicks in on bar 16 (30.0s) through climax (44.3s)
        "[5:a]aresample=48000,atrim=14.0:28.3,asetpts=PTS-STARTPTS,afade=t=in:st=0:d=0.5,afade=t=out:st=13.7:d=0.6,volume=0.65,adelay=30000|30000[m_boss]",
        # Outro resolve ambient: 44.0 -> 48.0s
        "[0:a]aresample=48000,atrim=0:4.0,asetpts=PTS-STARTPTS,afade=t=in:st=0:d=0.35,afade=t=out:st=2.6:d=1.4,volume=0.85,adelay=44000|44000[m_outro]",
        # Combine & gentle limiter
        "[m_intro][m_s1b][m_s1h][m_s2h][m_s3h][m_boss][m_outro]amix=inputs=7:duration=longest:normalize=0,atrim=0:48.0,alimiter=limit=0.92[music]",
    ])

    run_ffmpeg(
        [
            *inputs,
            "-filter_complex", fc,
            "-map", "[music]",
            "-c:a", "pcm_s16le", "-ar", "48000", "-ac", "2",
            str(out_wav),
        ],
        "soundtrack mix",
    )


def build_trailer() -> None:
    BUILD.mkdir(parents=True, exist_ok=True)
    SITE_MEDIA.mkdir(parents=True, exist_ok=True)

    # 1. Generate title cards & callout overlays
    card_intro = BUILD / "card_intro.png"
    card_compile = BUILD / "card_compile.png"
    card_bosses = BUILD / "card_bosses.png"
    card_outro = BUILD / "card_outro.png"

    make_logo_card(
        card_intro,
        "> INJECTING PROCESS // SUBNET 01",
        "COMPILE EXPLOITS. HIJACK THE SWARM. OUTRUN THE COLLAPSE.",
    )
    make_kinetic_card(
        card_compile,
        "COMPILE EXPLOITS",
        "VECTOR  ·  TRIGGER  ·  PAYLOAD",
        "5 EXPLOIT ROWS  //  20 FUSION RECIPES",
        accent=C_PHOSPHOR,
        tag="// BUILD ENGINE",
    )
    make_kinetic_card(
        card_bosses,
        "3 SUBNETS · 3 BOSSES",
        "SENTINEL ARRAY  ·  WORM.EXE  ·  ROOT CAUSE",
        "PROCEDURAL ARENAS  //  ESCALATING THREAT PALETTES",
        accent=C_ALERT,
        tag="// DEEP BREACH",
    )
    make_logo_card(
        card_outro,
        "ZERO IMAGE ASSETS  ·  ZERO SOUND FILES  ·  100% PROCEDURAL CODE",
        "MACOS  ·  WINDOWS  ·  LINUX",
        "github.com/seanperkins/rootkit-game",
    )

    ov_move = BUILD / "ov_move.png"
    ov_proc = BUILD / "ov_proc.png"
    ov_compile = BUILD / "ov_compile.png"
    ov_bench = BUILD / "ov_bench.png"
    ov_collapse = BUILD / "ov_collapse.png"
    ov_coop = BUILD / "ov_coop.png"

    make_callout_overlay(ov_move, "YOU MOVE. EVERYTHING ELSE FIRES ITSELF.", C_PHOSPHOR)
    make_callout_overlay(ov_proc, "ZERO IMAGE ASSETS  ·  100% PROCEDURAL CODE", C_CYAN)
    make_callout_overlay(ov_compile, "DRAFT MODULES  ·  FUSE RECIPES  ·  LIVE DPS INSPECTOR", C_AMBER)
    make_callout_overlay(ov_bench, "INTERACTIVE TEST BENCH SANDBOX", C_CYAN)
    make_callout_overlay(ov_collapse, "OUTRUN THE ARENA COLLAPSE", C_ALERT)
    make_callout_overlay(ov_coop, "4-PLAYER DETERMINISTIC LOCKSTEP CO-OP", C_VIOLET)

    # 2. Render each exact bar-aligned segment (total = 48.000 s = 24 bars @ 120 BPM)
    segs: list[Path] = []

    def add_card(idx: int, png: Path, dur: float, zoom: float = 0.0, fi: float = 0.0, fo: float = 0.0) -> None:
        p = BUILD / f"seg_{idx:02d}.mp4"
        render_card_segment(png, dur, p, zoom_rate=zoom, fade_in=fi, fade_out=fo)
        segs.append(p)

    def add_clip(idx: int, clip: str, start: float, dur: float, ov: Path | None = None, gain: float = 0.55) -> None:
        p = BUILD / f"seg_{idx:02d}.mp4"
        render_clip_segment(clip, start, dur, p, overlay_png=ov, sfx_gain=gain)
        segs.append(p)

    # Bars 1-2 (0..4s): Intro logo reveal
    add_card(0, card_intro, 4.0, zoom=0.055, fi=0.45, fo=0.18)
    # Bars 3-4 (4..8s): Subnet 1 live combat
    add_clip(1, "combat", 0.5, 4.0, ov=ov_move)
    # Bars 5-6 (8..12s): Escalating Subnet 1 storm
    add_clip(2, "combat", 5.0, 4.0, ov=ov_proc)
    # Bar 7 (12..14s): Kinetic card — COMPILE EXPLOITS
    add_card(3, card_compile, 2.0, zoom=0.03)
    # Bar 8 (14..16s): Draft card + pick (no overlay so cards & comparison stay 100% unobstructed)
    add_clip(4, "compile", 2.0, 2.0, ov=None, gain=0.45)
    # Bar 9 (16..18s): Live Quick-Peek DPS & Fusion Radar over active combat (unobstructed)
    add_clip(5, "compile", 6.0, 2.0, ov=None, gain=0.45)
    # Bar 10 (18..20s): Test Bench live DPS sandbox
    add_clip(6, "bench", 1.5, 2.0, ov=ov_bench, gain=0.50)
    # Bar 11 (20..22s): Kinetic card — 3 SUBNETS · 3 BOSSES
    add_card(7, card_bosses, 2.0, zoom=0.03)
    # Bars 12-13 (22..26s): Subnet 2 indigo/violet Worm.exe boss
    add_clip(8, "boss_s2", 1.0, 4.0, gain=0.55)
    # Bars 14-15 (26..30s): Subnet 3 obsidian/crimson Root Cause boss
    add_clip(9, "boss_s3", 1.0, 4.0, gain=0.55)
    # Bars 16-17 (30..34s): Active arena collapse escape
    add_clip(10, "collapse", 0.8, 4.0, ov=ov_collapse, gain=0.55)
    # Bars 18-19 (34..38s): 4-player deterministic lockstep co-op
    add_clip(11, "coop", 0.8, 4.0, ov=ov_coop, gain=0.55)
    # Bars 20-22 (38..44s): 6x 1.0s (2-beat) beat-locked climax sizzle cuts
    add_clip(12, "combat", 3.5, 1.0, gain=0.60)
    add_clip(13, "boss_s2", 5.2, 1.0, gain=0.60)
    add_clip(14, "boss_s3", 5.2, 1.0, gain=0.60)
    add_clip(15, "collapse", 5.0, 1.0, gain=0.60)
    add_clip(16, "coop", 4.6, 1.0, gain=0.60)
    add_clip(17, "bench", 3.5, 1.0, gain=0.60)
    # Bars 23-24 (44..48s): End card
    add_card(18, card_outro, 4.0, zoom=0.04, fi=0.25, fo=0.65)

    # 3. Concatenate video + live SFX track
    concat_list = BUILD / "concat.txt"
    concat_list.write_text("\n".join(f"file '{p.as_posix()}'" for p in segs) + "\n")
    raw_concat = BUILD / "trailer_video_sfx.mkv"
    run_ffmpeg(
        [
            "-f", "concat", "-safe", "0", "-i", str(concat_list),
            "-c:v", "copy", "-c:a", "copy",
            str(raw_concat),
        ],
        "concat segments",
    )

    # 4. Build 48.000s 120 BPM darksynth soundtrack & final master encode
    soundtrack = BUILD / "soundtrack.wav"
    build_soundtrack(soundtrack)

    trailer_out = SITE_MEDIA / "trailer.mp4"
    run_ffmpeg(
        [
            "-i", str(raw_concat),
            "-i", str(soundtrack),
            "-filter_complex",
            "[0:a]volume=0.45[sfx];[1:a]volume=0.92[mus];[mus][sfx]amix=inputs=2:duration=first:normalize=0,alimiter=limit=0.94[aout]",
            "-map", "0:v",
            "-map", "[aout]",
            "-c:v", "libx264",
            "-preset", "medium",
            "-crf", "23",
            "-pix_fmt", "yuv420p",
            "-movflags", "+faststart",
            "-c:a", "aac",
            "-b:a", "192k",
            "-ar", "48000",
            str(trailer_out),
        ],
        "master trailer",
    )

    # 5. Export crisp trailer poster frame (from intro logo card at t=2.0s)
    poster_out = SITE_MEDIA / "trailer-poster.png"
    card_intro.replace(card_intro)  # sanity check exists
    Image.open(card_intro).save(poster_out)

    mb = trailer_out.stat().st_size / (1024 * 1024)
    print(f"Built {trailer_out.relative_to(ROOT)} ({mb:.2f} MB)")


def export_loop(name: str, parts: list[tuple[str, float, float]]) -> None:
    """Build a crisp 720p60 MP4 + palette-optimized 960x540 20fps GIF loop."""
    CLIPS_OUT.mkdir(parents=True, exist_ok=True)
    part_paths: list[Path] = []
    for i, (clip, start, dur) in enumerate(parts):
        p = BUILD / f"loop_{name}_{i}.mp4"
        render_clip_segment(clip, start, dur, p, overlay_png=None, sfx_gain=0.80)
        part_paths.append(p)

    if len(part_paths) == 1:
        src = part_paths[0]
    else:
        lst = BUILD / f"loop_{name}.txt"
        lst.write_text("\n".join(f"file '{p.as_posix()}'" for p in part_paths) + "\n")
        src = BUILD / f"loop_{name}_joined.mkv"
        run_ffmpeg(
            ["-f", "concat", "-safe", "0", "-i", str(lst), "-c", "copy", str(src)],
            f"join loop {name}",
        )

    mp4_out = CLIPS_OUT / f"{name}.mp4"
    run_ffmpeg(
        [
            "-i", str(src),
            "-vf", "scale=1280:720:flags=lanczos,format=yuv420p",
            "-c:v", "libx264", "-preset", "slow", "-crf", "22", "-pix_fmt", "yuv420p",
            "-movflags", "+faststart",
            "-an",  # muted loop for clean inline autoplay
            str(mp4_out),
        ],
        f"mp4 loop {name}",
    )

    # High-clarity two-pass GIF sized cleanly under GitHub's 10 MB inline README proxy cap
    palette = BUILD / f"pal_{name}.png"
    gif_out = CLIPS_OUT / f"{name}.gif"
    gif_vf = "fps=15,scale=720:405:flags=lanczos"
    run_ffmpeg(
        ["-i", str(src), "-vf", f"{gif_vf},palettegen=max_colors=128:stats_mode=diff", str(palette)],
        f"gif palette {name}",
    )
    run_ffmpeg(
        [
            "-i", str(src), "-i", str(palette),
            "-lavfi", f"{gif_vf}[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle",
            "-loop", "0",
            str(gif_out),
        ],
        f"gif encode {name}",
    )

    mp4_mb = mp4_out.stat().st_size / (1024 * 1024)
    gif_mb = gif_out.stat().st_size / (1024 * 1024)
    print(f"Built clip '{name}': {mp4_out.name} ({mp4_mb:.2f} MB), {gif_out.name} ({gif_mb:.2f} MB)")


def main() -> int:
    build_trailer()
    # 4 focused loops (4.8s - 5.5s each)
    export_loop("combat", [("combat", 2.0, 5.0)])
    export_loop("compile", [("compile", 1.7, 2.7), ("compile", 5.8, 2.8)])
    export_loop("bosses", [("boss_s2", 1.2, 2.6), ("boss_s3", 1.2, 2.6)])
    export_loop("collapse", [("collapse", 0.8, 5.0)])
    print("Done.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
