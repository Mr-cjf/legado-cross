#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Generate the 「页窗」 app icon assets for the legado-cross reader.

Usage::

    python scripts/generate_app_icons.py          # generate / overwrite every asset
    python scripts/generate_app_icons.py --check  # verify every asset against the spec

Design specification: docs/design/app-icon/README.md
Requirement document: docs/versions/app-icon/README.md

The script is deterministic: Pillow + standard library only, no timestamps, no
randomness, no external assets or fonts.  Everything is drawn at 4x (4096px)
and downsampled with Lanczos resampling; RGBA resampling is done in
premultiplied alpha space (Pillow ``RGBa`` mode) so transparent edges stay clean.
"""

from __future__ import annotations

import argparse
import hashlib
import math
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Iterable

from PIL import Image, ImageDraw, ImageFont

# --------------------------------------------------------------------------
# Paths
# --------------------------------------------------------------------------

ROOT = Path(__file__).resolve().parents[1]

ANDROID_RES = ROOT / "apps" / "reader" / "android" / "app" / "src" / "main" / "res"
IOS_ASSETS = ROOT / "apps" / "reader" / "ios" / "Runner" / "Assets.xcassets"
IOS_APPICON = IOS_ASSETS / "AppIcon.appiconset"
IOS_LAUNCH = IOS_ASSETS / "LaunchImage.imageset"
MACOS_APPICON = (
    ROOT / "apps" / "reader" / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
)
WIN_ICO = ROOT / "apps" / "reader" / "windows" / "runner" / "resources" / "app_icon.ico"
LINUX_ICON = ROOT / "apps" / "reader" / "linux" / "runner" / "resources" / "app_icon.png"
DESIGN_DIR = ROOT / "docs" / "design" / "app-icon"
EXPORT_LINUX = DESIGN_DIR / "exports" / "linux"
TRAY_DIR = DESIGN_DIR / "tray"
PREVIEW_DIR = DESIGN_DIR / "preview"

# --------------------------------------------------------------------------
# Palette
# --------------------------------------------------------------------------

INK = (0x2A, 0x51, 0x42)  # #2A5142  墨绿底
PAPER = (0xF8, 0xF7, 0xF3)  # #F8F7F3  米白书页 / 纸底
SUN = (0xD6, 0xA4, 0x75)  # #D6A475  赭金圆日
WHITE = (0xFF, 0xFF, 0xFF)
BLACK = (0x00, 0x00, 0x00)

# --------------------------------------------------------------------------
# Geometry / rendering constants (all fractions of the design canvas)
# --------------------------------------------------------------------------

DESIGN = 1024
SUPERSAMPLE = 4
CANVAS = DESIGN * SUPERSAMPLE  # 4096 = 4x design canvas
SMALL_MAX = 24  # 16 / 24px tier: widened gutter, sun >= 3px

SAFE_FRAC = 62.0 / 108.0  # adaptive foreground/monochrome motif bbox / 108dp canvas
TRAY_TEMPLATE_FRAC = 0.86  # macOS template tray motif bbox / canvas
LAUNCH_TILE_FRAC = 0.58  # launch images: centered icon tile / min canvas side
MACOS_INSET = 0.10  # macOS icon: transparent margin on every side
MACOS_MOTIF_SCALE = 0.80  # motif scales with the 80% tile
ROUND_MOTIF_SCALE = 0.86  # extra breathing room inside the circular mask

PLACEHOLDER_WIN_ICO_SHA256 = (
    "c098d3fc85cacff98b8e69811b48e9f0d852fcee278132d794411d978869cbf8"
)


@dataclass(frozen=True)
class Geometry:
    """Motif geometry, normalized to a 1024 design canvas."""

    angle: float  # page tilt in degrees (left page +angle / right page -angle)
    page_w: float
    page_h: float
    page_r: float
    page_dx: float  # page center x offset from canvas centre
    page_dy: float  # vertical stagger: left page lower, right page higher
    sun_r: float
    bg_r: float = 0.22  # rounded-square corner radius (fraction of tile side)
    sun_dx: float = 0.0  # sun centre x offset from canvas centre
    sun_dy: float = 0.0  # sun centre y offset (negative = raised above centre)


# Regular tier (sizes > 24px): 13.2% V gutter, sun radius 8.7%.
NORMAL = Geometry(
    angle=7.0,
    page_w=0.32,
    page_h=0.50,
    page_r=0.045,
    page_dx=0.226,
    page_dy=0.024,
    sun_r=0.087,
    bg_r=0.22,
)

# Small tier (<= 24px): 25% pages at 27% offset -> 29.4% gutter at the sun row
# (4.70px at 16px); sun diameter 23% (3.68px at 16px, >= 3px) raised 0.5px at
# 16px so the disc shows a round arc inside the gutter instead of a warm seam.
SMALL = Geometry(
    angle=4.0,
    page_w=0.25,
    page_h=0.50,
    page_r=0.045,
    page_dx=0.270,
    page_dy=0.020,
    sun_r=0.115,
    bg_r=0.22,
    sun_dy=-0.03125,
)

# Monochrome tier (Android adaptive monochrome): gutter wider than the sun so
# the disc floats free.
MONO = Geometry(
    angle=5.0,
    page_w=0.30,
    page_h=0.50,
    page_r=0.045,
    page_dx=0.235,
    page_dy=0.022,
    sun_r=0.065,
    bg_r=0.22,
)

# macOS tray template tier: 24% pages at 26.5% offset -> 30.6% scaled gutter
# (5.51px at 18px) with a 14% sun (2.67px at 18px): >=1px clear on each side,
# and the 36px @2x still separates into three blocks.
TRAY = Geometry(
    angle=5.0,
    page_w=0.24,
    page_h=0.50,
    page_r=0.045,
    page_dx=0.265,
    page_dy=0.022,
    sun_r=0.070,
    bg_r=0.22,
)


def geometry_for_size(size: int) -> Geometry:
    return SMALL if size <= SMALL_MAX else NORMAL


def motif_bbox_wh(geom: Geometry) -> tuple[float, float]:
    """Bounding box (width, height) of both pages, as fractions of the canvas."""
    th = math.radians(geom.angle)
    ex = geom.page_w / 2 * math.cos(th) + geom.page_h / 2 * math.sin(th)
    ey = geom.page_w / 2 * math.sin(th) + geom.page_h / 2 * math.cos(th)
    return 2 * (geom.page_dx + ex), 2 * (geom.page_dy + ey)


# --------------------------------------------------------------------------
# Platform manifests
# --------------------------------------------------------------------------

ANDROID_DENSITIES: list[tuple[str, float]] = [
    ("mdpi", 1.0),
    ("hdpi", 1.5),
    ("xhdpi", 2.0),
    ("xxhdpi", 3.0),
    ("xxxhdpi", 4.0),
]

# iOS AppIcon.appiconset — filenames and pixel sizes from Contents.json (15 files).
IOS_APPICON_FILES: dict[str, int] = {
    "Icon-App-20x20@1x.png": 20,
    "Icon-App-20x20@2x.png": 40,
    "Icon-App-20x20@3x.png": 60,
    "Icon-App-29x29@1x.png": 29,
    "Icon-App-29x29@2x.png": 58,
    "Icon-App-29x29@3x.png": 87,
    "Icon-App-40x40@1x.png": 40,
    "Icon-App-40x40@2x.png": 80,
    "Icon-App-40x40@3x.png": 120,
    "Icon-App-60x60@2x.png": 120,
    "Icon-App-60x60@3x.png": 180,
    "Icon-App-76x76@1x.png": 76,
    "Icon-App-76x76@2x.png": 152,
    "Icon-App-83.5x83.5@2x.png": 167,
    "Icon-App-1024x1024@1x.png": 1024,
}

# iOS LaunchImage.imageset — Contents.json has no explicit size; the declared
# LaunchScreen.storyboard intrinsic size is 168x185 pt (Base.lproj/LaunchScreen.storyboard:35).
IOS_LAUNCH_FILES: dict[str, tuple[int, int]] = {
    "LaunchImage.png": (168, 185),
    "LaunchImage@2x.png": (336, 370),
    "LaunchImage@3x.png": (504, 555),
}

# macOS AppIcon.appiconset — 7 files from Contents.json.
MACOS_APPICON_FILES: dict[str, int] = {
    "app_icon_16.png": 16,
    "app_icon_32.png": 32,
    "app_icon_64.png": 64,
    "app_icon_128.png": 128,
    "app_icon_256.png": 256,
    "app_icon_512.png": 512,
    "app_icon_1024.png": 1024,
}

WIN_ICO_SIZES = (16, 32, 48, 256)
TRAY_WIN_ICO_SIZES = (16, 32)
TRAY_MACOS_TEMPLATE_SIZES = (18, 36)  # 1x / @2x
TRAY_LINUX_SIZE = 32
LINUX_EXPORT_SIZES = (48, 128, 256)
LINUX_ICON_SIZE = 256

PREVIEW_SIZES = (16, 24, 32, 48, 64, 128, 256, 512)
PREVIEW_LIGHT_BG = (0xF3, 0xF1, 0xEC)
PREVIEW_DARK_BG = (0x1E, 0x24, 0x22)
PREVIEW_GAP = 24
PREVIEW_PAD = 32
PREVIEW_LABEL_H = 34
PREVIEW_PANEL_PAD_TOP = 24
PREVIEW_W = PREVIEW_PAD * 2 + sum(PREVIEW_SIZES) + PREVIEW_GAP * (len(PREVIEW_SIZES) - 1)
PREVIEW_PANEL_H = PREVIEW_PANEL_PAD_TOP + max(PREVIEW_SIZES) + PREVIEW_LABEL_H
PREVIEW_H = PREVIEW_PANEL_H * 2

ADAPTIVE_XML = """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@mipmap/ic_launcher_background" />
    <foreground android:drawable="@mipmap/ic_launcher_foreground" />
    <monochrome android:drawable="@mipmap/ic_launcher_monochrome" />
</adaptive-icon>
"""


def android_dp(dp: int, dpi: float) -> int:
    return int(round(dp * dpi))


# --------------------------------------------------------------------------
# Drawing
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class Art:
    geom: Geometry
    bg_shape: str | None = "rounded"
    page_color: tuple[int, int, int] = PAPER
    sun_color: tuple[int, int, int] = SUN
    motif_scale: float = 1.0
    bg_inset: float = 0.0
    bg_color: tuple[int, int, int] = INK


def draw_art(art: Art, n: int = CANVAS) -> Image.Image:
    """Draw one art variant on an ``n`` x ``n`` RGBA canvas."""
    img = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    geom = art.geom
    scale = art.motif_scale

    if art.bg_shape is not None:
        inset = art.bg_inset * n
        box = (inset, inset, n - 1 - inset, n - 1 - inset)
        side = n - 2 * inset
        radius = geom.bg_r * side
        fill = art.bg_color + (255,)
        if art.bg_shape == "rounded":
            draw.rounded_rectangle(box, radius=radius, fill=fill)
        elif art.bg_shape == "square":
            draw.rectangle(box, fill=fill)
        elif art.bg_shape == "circle":
            draw.ellipse(box, fill=fill)
        else:  # pragma: no cover - internal guard
            raise ValueError(f"unknown bg_shape: {art.bg_shape}")

    # Sun sits behind the pages and shows through the V-shaped gutter.
    sun_cx = (0.5 + geom.sun_dx * scale) * n
    sun_cy = (0.5 + geom.sun_dy * scale) * n
    sun_r = geom.sun_r * scale * n
    draw.ellipse(
        (sun_cx - sun_r, sun_cy - sun_r, sun_cx + sun_r, sun_cy + sun_r),
        fill=art.sun_color + (255,),
    )

    # Pages: rounded rectangles, constant RGB with an alpha mask so rotation
    # never introduces dark fringes.
    pw = max(4, int(round(geom.page_w * scale * n)))
    ph = max(4, int(round(geom.page_h * scale * n)))
    pr = min(geom.page_r * scale * n, pw / 2, ph / 2)
    mask = Image.new("L", (pw, ph), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, pw - 1, ph - 1), radius=pr, fill=255)

    for side in (-1, 1):
        layer = Image.new("RGBA", (pw, ph), art.page_color + (0,))
        layer.putalpha(mask)
        angle = geom.angle if side == -1 else -geom.angle  # left page CCW, right page CW
        if angle:
            layer = layer.rotate(angle, resample=Image.Resampling.BICUBIC, expand=True)
        cx = (0.5 + side * geom.page_dx * scale) * n
        cy = (0.5 - side * geom.page_dy * scale) * n
        dest = (int(round(cx - layer.width / 2)), int(round(cy - layer.height / 2)))
        img.alpha_composite(layer, dest=dest)

    return img


def resize_rgba(img: Image.Image, size: tuple[int, int]) -> Image.Image:
    """Lanczos resize in premultiplied alpha space for clean transparent edges."""
    if img.size == size:
        return img.convert("RGBA")
    return (
        img.convert("RGBa")
        .resize(size, Image.Resampling.LANCZOS)
        .convert("RGBA")
    )


def resize_opaque(img: Image.Image, size: tuple[int, int]) -> Image.Image:
    if img.size == size:
        return img.convert("RGB")
    return img.convert("RGB").resize(size, Image.Resampling.LANCZOS)


class ArtRenderer:
    """Caches 4096px base renders and downsamples them to requested sizes."""

    def __init__(self) -> None:
        self._cache: dict[str, Image.Image] = {}

    # -- base renders -----------------------------------------------------
    def _base(self, key: str, builder: Callable[[], Image.Image]) -> Image.Image:
        if key not in self._cache:
            self._cache[key] = builder()
        return self._cache[key]

    def _icon_base(self, size: int, shape: str) -> Image.Image:
        tier = "small" if size <= SMALL_MAX else "normal"
        geom = SMALL if tier == "small" else NORMAL

        def build() -> Image.Image:
            if shape == "rounded":
                return draw_art(Art(geom, bg_shape="rounded"))
            if shape == "square":
                return draw_art(Art(geom, bg_shape="square"))
            if shape == "circle":
                return draw_art(Art(geom, bg_shape="circle", motif_scale=ROUND_MOTIF_SCALE))
            if shape == "macos":
                return draw_art(
                    Art(
                        geom,
                        bg_shape="rounded",
                        bg_inset=MACOS_INSET,
                        motif_scale=MACOS_MOTIF_SCALE,
                    )
                )
            raise ValueError(shape)

        return self._base(f"icon:{tier}:{shape}", build)

    def _foreground_base(self) -> Image.Image:
        scale = SAFE_FRAC / motif_bbox_wh(NORMAL)[0]
        return self._base(
            "foreground",
            lambda: draw_art(Art(NORMAL, bg_shape=None, motif_scale=scale)),
        )

    def _mono_base(self) -> Image.Image:
        scale = SAFE_FRAC / motif_bbox_wh(MONO)[0]
        return self._base(
            "mono",
            lambda: draw_art(
                Art(
                    MONO,
                    bg_shape=None,
                    page_color=WHITE,
                    sun_color=WHITE,
                    motif_scale=scale,
                )
            ),
        )

    def _tray_template_base(self) -> Image.Image:
        scale = TRAY_TEMPLATE_FRAC / motif_bbox_wh(TRAY)[0]
        return self._base(
            "tray-template",
            lambda: draw_art(
                Art(
                    TRAY,
                    bg_shape=None,
                    page_color=BLACK,
                    sun_color=BLACK,
                    motif_scale=scale,
                )
            ),
        )

    # -- sized outputs ----------------------------------------------------
    def rounded(self, size: int) -> Image.Image:
        return resize_rgba(self._icon_base(size, "rounded"), (size, size))

    def square(self, size: int) -> Image.Image:
        return resize_rgba(self._icon_base(size, "square"), (size, size))

    def circle(self, size: int) -> Image.Image:
        return resize_rgba(self._icon_base(size, "circle"), (size, size))

    def macos(self, size: int) -> Image.Image:
        return resize_rgba(self._icon_base(size, "macos"), (size, size))

    def foreground(self, size: int) -> Image.Image:
        return resize_rgba(self._foreground_base(), (size, size))

    def monochrome(self, size: int) -> Image.Image:
        return resize_rgba(self._mono_base(), (size, size))

    def background(self, size: int) -> Image.Image:
        return Image.new("RGB", (size, size), INK)

    def tray_template(self, size: int) -> Image.Image:
        return resize_rgba(self._tray_template_base(), (size, size))

    def launch(self, width: int, height: int) -> Image.Image:
        """Paper #F8F7F3 background with a centred rounded icon tile."""
        base_min = 2016
        if width <= height:
            base_w = base_min
            base_h = int(round(base_min * height / width))
        else:
            base_h = base_min
            base_w = int(round(base_min * width / height))
        paper = Image.new("RGBA", (base_w, base_h), PAPER + (255,))
        tile_side = int(round(min(base_w, base_h) * LAUNCH_TILE_FRAC))
        tile = self.rounded(tile_side)
        dest = ((base_w - tile.width) // 2, (base_h - tile.height) // 2)
        paper.alpha_composite(tile, dest)
        return resize_opaque(paper, (width, height))

    def preview(self) -> Image.Image:
        return build_preview(self)


# --------------------------------------------------------------------------
# Saving helpers
# --------------------------------------------------------------------------


def save_png(img: Image.Image, path: Path, *, mode: str = "RGBA") -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    out = img if img.mode == mode else img.convert(mode)
    out.save(path, format="PNG", optimize=True)


def save_ico(frames: list[tuple[int, Image.Image]], path: Path) -> None:
    """Write an ICO with one pre-rendered frame per size (PNG-compressed frames)."""
    path.parent.mkdir(parents=True, exist_ok=True)
    frames = sorted(frames, key=lambda item: item[0])
    base_size, base_img = frames[-1]
    base_img = base_img.convert("RGBA")
    if base_img.size != (base_size, base_size):  # pragma: no cover - internal guard
        raise ValueError("ICO base frame size mismatch")
    sizes = [(size, size) for size, _ in frames]
    extra = [img.convert("RGBA") for _, img in frames[:-1]]
    base_img.save(path, format="ICO", sizes=sizes, append_images=extra)


# --------------------------------------------------------------------------
# Preview sheet
# --------------------------------------------------------------------------


def _font(size: int) -> ImageFont.ImageFont:
    try:
        return ImageFont.load_default(size=size)
    except TypeError:  # pragma: no cover - very old Pillow
        return ImageFont.load_default()


def build_preview(renderer: ArtRenderer) -> Image.Image:
    img = Image.new("RGB", (PREVIEW_W, PREVIEW_H), PREVIEW_LIGHT_BG)
    draw = ImageDraw.Draw(img)
    font = _font(16)
    panels = [
        (0, PREVIEW_LIGHT_BG, (0x44, 0x4A, 0x46)),
        (PREVIEW_PANEL_H, PREVIEW_DARK_BG, (0xD8, 0xDC, 0xD8)),
    ]
    icons = {size: renderer.rounded(size) for size in PREVIEW_SIZES}

    for top, bg, label_color in panels:
        draw.rectangle((0, top, PREVIEW_W - 1, top + PREVIEW_PANEL_H - 1), fill=bg)
        baseline = top + PREVIEW_PANEL_PAD_TOP + max(PREVIEW_SIZES)
        x = PREVIEW_PAD
        for size in PREVIEW_SIZES:
            icon = icons[size]
            img.paste(icon, (x, baseline - size), icon)
            label = str(size)
            bbox = draw.textbbox((0, 0), label, font=font)
            tw = bbox[2] - bbox[0]
            draw.text(
                (x + size // 2 - tw // 2, baseline + 10),
                label,
                fill=label_color,
                font=font,
            )
            x += size + PREVIEW_GAP
    return img


# --------------------------------------------------------------------------
# Generation
# --------------------------------------------------------------------------


def generate() -> list[Path]:
    r = ArtRenderer()
    written: list[Path] = []

    def out_png(img: Image.Image, path: Path, *, mode: str = "RGBA") -> None:
        save_png(img, path, mode=mode)
        written.append(path)

    # Master + preview
    out_png(r.rounded(1024), DESIGN_DIR / "master-1024.png")
    out_png(r.preview(), PREVIEW_DIR / "preview-sizes.png", mode="RGB")

    # Android legacy icons, adaptive layers, launch images, anydpi XML
    for density, dpi in ANDROID_DENSITIES:
        res_dir = ANDROID_RES
        # legacy launcher icons (rounded square + circle masks, transparent corners)
        size = android_dp(48, dpi)
        out_png(r.rounded(size), res_dir / f"mipmap-{density}" / "ic_launcher.png")
        out_png(r.circle(size), res_dir / f"mipmap-{density}" / "ic_launcher_round.png")
        # adaptive icon layers (108dp canvas)
        adaptive = android_dp(108, dpi)
        out_png(
            r.foreground(adaptive),
            res_dir / f"mipmap-{density}" / "ic_launcher_foreground.png",
        )
        out_png(
            r.background(adaptive),
            res_dir / f"mipmap-{density}" / "ic_launcher_background.png",
            mode="RGB",
        )
        out_png(
            r.monochrome(adaptive),
            res_dir / f"mipmap-{density}" / "ic_launcher_monochrome.png",
        )
        # legacy splash image (128dp base)
        launch = android_dp(128, dpi)
        out_png(
            r.launch(launch, launch),
            res_dir / f"drawable-{density}" / "launch_image.png",
            mode="RGB",
        )

    for name in ("ic_launcher.xml", "ic_launcher_round.xml"):
        path = ANDROID_RES / "mipmap-anydpi-v26" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(ADAPTIVE_XML, encoding="utf-8", newline="\n")
        written.append(path)

    # iOS AppIcon — full-bleed opaque RGB (system applies the rounded mask)
    for filename, size in IOS_APPICON_FILES.items():
        out_png(r.square(size), IOS_APPICON / filename, mode="RGB")

    # iOS LaunchImage — paper background + centred tile, opaque RGB
    for filename, (width, height) in IOS_LAUNCH_FILES.items():
        out_png(r.launch(width, height), IOS_LAUNCH / filename, mode="RGB")

    # macOS AppIcon — RGBA, 80% tile with transparent margin
    for filename, size in MACOS_APPICON_FILES.items():
        out_png(r.macos(size), MACOS_APPICON / filename, mode="RGBA")

    # Windows app icon ICO (16/32/48/256)
    win_frames = [(size, r.rounded(size)) for size in WIN_ICO_SIZES]
    save_ico(win_frames, WIN_ICO)
    written.append(WIN_ICO)

    # Linux runner icon + hicolor export PNGs
    out_png(r.rounded(LINUX_ICON_SIZE), LINUX_ICON)
    for size in LINUX_EXPORT_SIZES:
        out_png(r.rounded(size), EXPORT_LINUX / f"icon-{size}.png")

    # Tray resources
    tray_frames = [(size, r.rounded(size)) for size in TRAY_WIN_ICO_SIZES]
    save_ico(tray_frames, TRAY_DIR / "tray-windows.ico")
    written.append(TRAY_DIR / "tray-windows.ico")

    tmpl_1x, tmpl_2x = TRAY_MACOS_TEMPLATE_SIZES
    out_png(r.tray_template(tmpl_1x), TRAY_DIR / "tray-macos-template.png")
    out_png(r.tray_template(tmpl_2x), TRAY_DIR / "tray-macos-template@2x.png")
    out_png(r.rounded(TRAY_LINUX_SIZE), TRAY_DIR / "tray-linux.png")

    return written


# --------------------------------------------------------------------------
# Verification (--check)
# --------------------------------------------------------------------------


class Checker:
    def __init__(self) -> None:
        self.errors: list[str] = []
        self.lines: list[str] = []
        self.count = 0

    def fail(self, rel: str, reason: str) -> None:
        self.errors.append(f"{rel}: {reason}")

    def ok(self, rel: str, desc: str) -> None:
        self.count += 1
        self.lines.append(f"  OK  {rel}  {desc}")

    def png(
        self,
        path: Path,
        size: tuple[int, int],
        *,
        mode: str | None = None,
        corner_alpha_zero: bool = False,
        opaque_corner: tuple[int, int, int] | None = None,
        solid_color: tuple[int, int, int] | None = None,
        center_rgb: tuple[int, int, int] | None = None,
        tol: int = 18,
        white_only: bool = False,
        black_only: bool = False,
        min_center_alpha: int = 255,
        min_side: int = 16,
    ) -> None:
        rel = path.relative_to(ROOT).as_posix()
        if not path.is_file():
            self.fail(rel, "missing")
            return
        if path.stat().st_size == 0:
            self.fail(rel, "empty file")
            return
        try:
            with Image.open(path) as im:
                im.load()
                actual_size = im.size
                actual_mode = im.mode
                rgb = im.convert("RGBA")
        except Exception as exc:  # noqa: BLE001 - report any decode failure
            self.fail(rel, f"cannot open PNG: {exc}")
            return

        errors: list[str] = []
        if actual_size != size:
            errors.append(f"size {actual_size} != expected {size}")
        if min(actual_size) < min_side:
            errors.append(f"placeholder-sized image {actual_size}")
        if mode is not None and actual_mode != mode:
            errors.append(f"mode {actual_mode} != expected {mode}")

        w, h = actual_size
        if corner_alpha_zero:
            corners = [(0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1)]
            for pt in corners:
                if rgb.getpixel(pt)[3] != 0:
                    errors.append(f"corner {pt} alpha != 0")
                    break
        if opaque_corner is not None:
            for pt in ((0, 0), (w - 1, h - 1)):
                if rgb.getpixel(pt)[:3] != opaque_corner:
                    errors.append(f"corner {pt} color {rgb.getpixel(pt)[:3]} != {opaque_corner}")
                    break
        if solid_color is not None:
            for pt in ((0, 0), (w // 2, h // 2), (w - 1, h - 1)):
                if rgb.getpixel(pt)[:3] != solid_color:
                    errors.append(f"pixel {pt} color {rgb.getpixel(pt)[:3]} != {solid_color}")
                    break
        if center_rgb is not None:
            # Small-tier icons (<= SMALL_MAX) raise the sun off the geometric
            # centre and shrink it to ~23% of the tile, so the exact centre
            # pixel can land on the warm anti-aliased rim; accept any opaque
            # pixel of the central 3x3 neighbourhood instead.
            span = 1 if min(actual_size) <= SMALL_MAX else 0
            cx, cy = w // 2, h // 2
            matched = False
            for oy in range(-span, span + 1):
                for ox in range(-span, span + 1):
                    px = rgb.getpixel((cx + ox, cy + oy))
                    if px[3] >= 250 and max(
                        abs(px[i] - center_rgb[i]) for i in range(3)
                    ) <= tol:
                        matched = True
                        break
                if matched:
                    break
            if not matched:
                center = rgb.getpixel((cx, cy))
                errors.append(f"center pixel {center} is not close to {center_rgb}")
        if white_only or black_only:
            target = 255 if white_only else 0
            alpha_values = set()
            bad = None
            pixels = (
                rgb.get_flattened_data()
                if hasattr(rgb, "get_flattened_data")
                else rgb.getdata()
            )
            for r_, g_, b_, a_ in pixels:
                alpha_values.add(a_)
                if a_ > 0 and (abs(r_ - target) > 6 or abs(g_ - target) > 6 or abs(b_ - target) > 6):
                    bad = (r_, g_, b_, a_)
                    break
            if bad is not None:
                errors.append(f"non-{'white' if white_only else 'black'} pixel {bad}")
            if 0 not in alpha_values or 255 not in alpha_values:
                errors.append("expected both transparent and opaque pixels")
            center_alpha = rgb.getpixel((w // 2, h // 2))[3]
            if center_alpha < min_center_alpha:
                errors.append(f"center pixel alpha {center_alpha} < {min_center_alpha}")

        if errors:
            for error in errors:
                self.fail(rel, error)
        else:
            desc = f"{w}x{h} {actual_mode}"
            self.ok(rel, desc)

    def ico(self, path: Path, expected_sizes: Iterable[int], *, forbidden_sha256: str | None = None) -> None:
        rel = path.relative_to(ROOT).as_posix()
        expected = set(expected_sizes)
        if not path.is_file():
            self.fail(rel, "missing")
            return
        data = path.read_bytes()
        if not data:
            self.fail(rel, "empty file")
            return
        errors: list[str] = []
        try:
            with Image.open(path) as im:
                sizes = {wh[0] for wh in im.info.get("sizes", set())}
        except Exception as exc:  # noqa: BLE001
            self.fail(rel, f"cannot open ICO: {exc}")
            return
        missing = sorted(expected - sizes)
        if missing:
            errors.append(f"missing frames {missing}; found {sorted(sizes)}")
        sha = hashlib.sha256(data).hexdigest()
        if forbidden_sha256 is not None and sha == forbidden_sha256:
            errors.append("ICO still equals the placeholder sha256")
        if errors:
            for error in errors:
                self.fail(rel, error)
        else:
            self.ok(rel, f"frames={','.join(str(s) for s in sorted(sizes))} sha256={sha}")

    def xml(self, path: Path) -> None:
        rel = path.relative_to(ROOT).as_posix()
        if not path.is_file():
            self.fail(rel, "missing")
            return
        text = path.read_text(encoding="utf-8")
        required = (
            "<adaptive-icon",
            "@mipmap/ic_launcher_background",
            "@mipmap/ic_launcher_foreground",
            "@mipmap/ic_launcher_monochrome",
        )
        missing = [token for token in required if token not in text]
        if missing:
            self.fail(rel, f"missing tokens {missing}")
        else:
            self.ok(rel, f"{path.stat().st_size}B adaptive-icon")

    def text_file(self, path: Path) -> None:
        rel = path.relative_to(ROOT).as_posix()
        if not path.is_file() or path.stat().st_size == 0:
            self.fail(rel, "missing or empty")
        else:
            self.ok(rel, f"{path.stat().st_size}B")


def geometry_metrics() -> dict[str, float]:
    """Derived pixel metrics for the small tier (16/24px) and tray template."""
    small_th = math.radians(SMALL.angle)
    small_gutter = (
        2 * SMALL.page_dx
        - SMALL.page_w / math.cos(small_th)
        - 2 * SMALL.sun_dy * math.tan(small_th)
    )
    tray_scale = TRAY_TEMPLATE_FRAC / motif_bbox_wh(TRAY)[0]
    tray_th = math.radians(TRAY.angle)
    tray_gutter = tray_scale * (
        2 * TRAY.page_dx
        - TRAY.page_w / math.cos(tray_th)
        - 2 * TRAY.sun_dy * math.tan(tray_th)
    )
    tray_sun = 2 * TRAY.sun_r * tray_scale
    return {
        "small_sun_16": 2 * SMALL.sun_r * 16,
        "small_gutter_16": small_gutter * 16,
        "small_rise_16": -SMALL.sun_dy * 16,
        "small_sun_24": 2 * SMALL.sun_r * 24,
        "small_gutter_24": small_gutter * 24,
        "small_rise_24": -SMALL.sun_dy * 24,
        "tray_sun_18": tray_sun * 18,
        "tray_gutter_18": tray_gutter * 18,
        "tray_margin_18": (tray_gutter - tray_sun) * 18 / 2,
        "tray_sun_36": tray_sun * 36,
        "tray_gutter_36": tray_gutter * 36,
        "tray_margin_36": (tray_gutter - tray_sun) * 36 / 2,
    }


def check_geometry(c: Checker) -> None:
    """Pin the small-tier and tray-template fixes so they cannot regress."""
    m = geometry_metrics()
    problems: list[str] = []
    if not (0.22 <= m["small_sun_16"] / 16 <= 0.24):
        problems.append(
            f"small 16px sun diameter {m['small_sun_16']:.2f}px is not 22-24% of the canvas"
        )
    if m["small_sun_16"] < 3.0:
        problems.append(f"small 16px sun diameter {m['small_sun_16']:.2f}px < 3px")
    if not (4.5 <= m["small_gutter_16"] <= 5.0):
        problems.append(
            f"small 16px gutter at the sun row {m['small_gutter_16']:.2f}px not in 4.5-5px"
        )
    if not (0.4 <= m["small_rise_16"] <= 0.6):
        problems.append(f"small 16px sun rise {m['small_rise_16']:.2f}px not ~0.5px")
    if not (0.22 <= m["small_sun_24"] / 24 <= 0.24):
        problems.append(
            f"small 24px sun diameter {m['small_sun_24']:.2f}px is not 22-24% of the canvas"
        )
    if not (2.5 <= m["tray_sun_18"] <= 3.0):
        problems.append(
            f"tray 18px sun diameter {m['tray_sun_18']:.2f}px not in 2.5-3px"
        )
    if m["tray_margin_18"] < 1.0:
        problems.append(
            f"tray 18px sun margin {m['tray_margin_18']:.2f}px < 1px per side"
        )
    if m["tray_margin_36"] < 2.0:
        problems.append(
            f"tray 36px sun margin {m['tray_margin_36']:.2f}px < 2px per side"
        )
    if problems:
        for problem in problems:
            c.fail("geometry", problem)
        return
    c.lines.append(
        "  GEOM  small@16 sun=%.2fpx gutter=%.2fpx rise=%.2fpx | "
        "small@24 sun=%.2fpx gutter=%.2fpx | "
        "tray@18 sun=%.2fpx gap=%.2fpx margin=%.2fpx | "
        "tray@36 sun=%.2fpx gap=%.2fpx margin=%.2fpx"
        % (
            m["small_sun_16"],
            m["small_gutter_16"],
            m["small_rise_16"],
            m["small_sun_24"],
            m["small_gutter_24"],
            m["tray_sun_18"],
            m["tray_gutter_18"],
            m["tray_margin_18"],
            m["tray_sun_36"],
            m["tray_gutter_36"],
            m["tray_margin_36"],
        )
    )


def run_check() -> int:
    c = Checker()
    check_geometry(c)

    # Master + preview
    c.png(
        DESIGN_DIR / "master-1024.png",
        (1024, 1024),
        mode="RGBA",
        corner_alpha_zero=True,
        center_rgb=SUN,
    )
    c.png(
        PREVIEW_DIR / "preview-sizes.png",
        (PREVIEW_W, PREVIEW_H),
        mode="RGB",
    )

    # Android legacy + adaptive + launch
    for density, dpi in ANDROID_DENSITIES:
        legacy = android_dp(48, dpi)
        c.png(
            ANDROID_RES / f"mipmap-{density}" / "ic_launcher.png",
            (legacy, legacy),
            mode="RGBA",
            corner_alpha_zero=True,
        )
        c.png(
            ANDROID_RES / f"mipmap-{density}" / "ic_launcher_round.png",
            (legacy, legacy),
            mode="RGBA",
            corner_alpha_zero=True,
        )
        adaptive = android_dp(108, dpi)
        c.png(
            ANDROID_RES / f"mipmap-{density}" / "ic_launcher_foreground.png",
            (adaptive, adaptive),
            mode="RGBA",
            corner_alpha_zero=True,
            center_rgb=SUN,
        )
        c.png(
            ANDROID_RES / f"mipmap-{density}" / "ic_launcher_background.png",
            (adaptive, adaptive),
            mode="RGB",
            solid_color=INK,
        )
        c.png(
            ANDROID_RES / f"mipmap-{density}" / "ic_launcher_monochrome.png",
            (adaptive, adaptive),
            mode="RGBA",
            corner_alpha_zero=True,
            white_only=True,
        )
        launch = android_dp(128, dpi)
        c.png(
            ANDROID_RES / f"drawable-{density}" / "launch_image.png",
            (launch, launch),
            mode="RGB",
            opaque_corner=PAPER,
            center_rgb=SUN,
        )

    c.xml(ANDROID_RES / "mipmap-anydpi-v26" / "ic_launcher.xml")
    c.xml(ANDROID_RES / "mipmap-anydpi-v26" / "ic_launcher_round.xml")

    # iOS AppIcon (all opaque RGB, 1024 explicitly RGB)
    for filename, size in IOS_APPICON_FILES.items():
        c.png(IOS_APPICON / filename, (size, size), mode="RGB")

    # iOS LaunchImage
    for filename, (width, height) in IOS_LAUNCH_FILES.items():
        c.png(
            IOS_LAUNCH / filename,
            (width, height),
            mode="RGB",
            opaque_corner=PAPER,
            center_rgb=SUN,
        )

    # macOS AppIcon (RGBA with transparent margin)
    for filename, size in MACOS_APPICON_FILES.items():
        c.png(
            MACOS_APPICON / filename,
            (size, size),
            mode="RGBA",
            corner_alpha_zero=True,
            center_rgb=SUN,
        )

    # Windows + Linux + exports
    c.ico(WIN_ICO, WIN_ICO_SIZES, forbidden_sha256=PLACEHOLDER_WIN_ICO_SHA256)
    c.png(
        LINUX_ICON,
        (LINUX_ICON_SIZE, LINUX_ICON_SIZE),
        mode="RGBA",
        corner_alpha_zero=True,
    )
    for size in LINUX_EXPORT_SIZES:
        c.png(
            EXPORT_LINUX / f"icon-{size}.png",
            (size, size),
            mode="RGBA",
            corner_alpha_zero=True,
        )

    # Tray resources
    c.ico(TRAY_DIR / "tray-windows.ico", TRAY_WIN_ICO_SIZES)
    tmpl_1x, tmpl_2x = TRAY_MACOS_TEMPLATE_SIZES
    c.png(
        TRAY_DIR / "tray-macos-template.png",
        (tmpl_1x, tmpl_1x),
        mode="RGBA",
        corner_alpha_zero=True,
        black_only=True,
        min_center_alpha=200,
    )
    c.png(
        TRAY_DIR / "tray-macos-template@2x.png",
        (tmpl_2x, tmpl_2x),
        mode="RGBA",
        corner_alpha_zero=True,
        black_only=True,
        min_center_alpha=200,
    )
    c.png(
        TRAY_DIR / "tray-linux.png",
        (TRAY_LINUX_SIZE, TRAY_LINUX_SIZE),
        mode="RGBA",
        corner_alpha_zero=True,
    )

    for line in c.lines:
        print(line)
    if c.errors:
        print("", file=sys.stderr)
        for err in c.errors:
            print(f"  FAIL  {err}", file=sys.stderr)
        print(
            f"[check] FAIL: {len(c.errors)} problem(s), {c.count} item(s) OK",
            file=sys.stderr,
        )
        return 1
    print(
        f"[check] PASS: {c.count} assets verified "
        "(sizes/formats match spec, no 1x1 placeholders, iOS 1024 RGB no alpha, "
        "Windows ICO frames 16/32/48/256, adaptive XML present, "
        "small-tier/tray geometry within spec)"
    )
    return 0


# --------------------------------------------------------------------------
# CLI
# --------------------------------------------------------------------------


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Generate or verify the 「页窗」 app icon assets (legado-cross)."
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="verify all generated assets exist with the expected sizes and formats",
    )
    args = parser.parse_args(argv)

    if args.check:
        return run_check()

    written = generate()
    print(f"[generate] wrote {len(written)} files")
    for path in written:
        print(f"  {path.relative_to(ROOT).as_posix()}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
