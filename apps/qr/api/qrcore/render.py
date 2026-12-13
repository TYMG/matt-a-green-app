"""Turns a code's recipe into SVG and PNG with segno (pure Python, no Pillow needed).

The pattern depends only on the encoded text and the error-correction level. Colors change only
the look, so a recolor never changes what a printed code scans to.
"""

from __future__ import annotations

import hashlib
import io
import json
import os

import segno

SHORT_HOST = os.environ.get("SHORT_HOST", "qr.mattagreen.com").lower()
QUIET_ZONE = 4  # modules; the QR spec minimum. Never shrink it.


def encoded_text(slug: str, uppercase: bool = False) -> str:
    """What the code holds. Uppercase uses QR "alphanumeric" mode (0-9 A-Z $%*+-./: and space),
    which packs about 45% more per module, so the code can be a size smaller. It still works
    because the scheme and host are case-insensitive and the redirect lowercases slugs."""
    text = f"https://{SHORT_HOST}/{slug}"
    return text.upper() if uppercase else text


def make_qr(text: str, error_correction: str):
    # make_qr, not make: segno.make may pick a Micro QR for short text, which phone cameras
    # don't read. boost_error=False keeps exactly the level that was chosen, so the web preview
    # (which uses the same level) matches.
    return segno.make_qr(text, error=error_correction.lower(), boost_error=False)


def _color_kwargs(colors: dict) -> dict:
    kwargs = {"dark": colors["dark"], "light": colors["light"]}
    for key in ("finder_dark", "finder_light", "data_dark"):
        if colors.get(key):
            kwargs[key] = colors[key]
    return kwargs


def render_svg(text: str, error_correction: str, colors: dict, title: str | None = None) -> bytes:
    qr = make_qr(text, error_correction)
    out = io.BytesIO()
    # scale 10 with unit-less size; SVG is vector, so print shops can scale it freely.
    qr.save(out, kind="svg", scale=10, border=QUIET_ZONE, xmldecl=True, title=title,
            **_color_kwargs(colors))
    return out.getvalue()


def render_png(text: str, error_correction: str, colors: dict, scale: int = 16) -> bytes:
    qr = make_qr(text, error_correction)
    out = io.BytesIO()
    qr.save(out, kind="png", scale=scale, border=QUIET_ZONE, **_color_kwargs(colors))
    return out.getvalue()


def recipe_version(text: str, error_correction: str, colors: dict, png_scale: int) -> str:
    """Same recipe -> same version, so re-rendering an unchanged code overwrites the same files
    instead of piling up copies."""
    blob = json.dumps(
        {"t": text, "e": error_correction, "c": colors, "s": png_scale}, sort_keys=True
    ).encode()
    return hashlib.sha256(blob).hexdigest()[:12]


def qr_info(text: str, error_correction: str) -> dict:
    qr = make_qr(text, error_correction)
    return {"version": qr.version, "modules": qr.symbol_size(border=0)[0], "mode": qr.mode}
