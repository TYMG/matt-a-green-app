"""Slug, destination and color rules. Used by the admin API (on every write) and by the redirect
(again, just before sending a visitor anywhere), so a bad value that somehow got into the table
still never becomes a redirect.

Everything here is pure Python with no AWS imports, so it is fast to load and easy to test.
"""

from __future__ import annotations

import ipaddress
import json
import os
import re
from urllib.parse import urlsplit

# The host the short links live on. A destination may not point back at it (redirect loops).
SHORT_HOST = os.environ.get("SHORT_HOST", "qr.mattagreen.com").lower()

SLUG_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?$")
MAX_DESTINATION_LENGTH = 2048
ERROR_CORRECTION_LEVELS = ("L", "M", "Q", "H")
DEFAULT_ERROR_CORRECTION = "M"
HEX_COLOR_RE = re.compile(r"^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$")
COLOR_KEYS = ("dark", "light", "finder_dark", "finder_light", "data_dark")
REQUIRED_COLOR_KEYS = ("dark", "light")
DEFAULT_COLORS = {"dark": "#000000", "light": "#ffffff"}

_HERE = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(_HERE, "reserved_slugs.json"), encoding="utf-8") as _f:
    RESERVED_SLUGS = frozenset(s.lower() for s in json.load(_f)["reserved"])

# Hostnames that only ever mean "this machine" or a private network.
_LOCAL_HOSTS = {"localhost", "localhost.localdomain", "ip6-localhost", "ip6-loopback"}
_LOCAL_SUFFIXES = (".localhost", ".local", ".internal", ".localdomain", ".home.arpa", ".arpa")
_LABEL_RE = re.compile(r"^(?!-)[a-z0-9-]{1,63}(?<!-)$")
_TLD_RE = re.compile(r"^(?:[a-z]{2,63}|xn--[a-z0-9-]{1,59})$")


class ValidationError(ValueError):
    """A value a person typed is not allowed. The message is safe to show them."""


# ---------- Slugs ----------

def normalize_slug(raw: object) -> str:
    """Lowercase and trim. Slugs are case-insensitive everywhere."""
    if not isinstance(raw, str):
        return ""
    return raw.strip().lower()


def is_reserved(slug: str) -> bool:
    """Reserved words, anything starting with '_' or '.', and anything starting with 'admin'
    (keeps every admin-looking path away from short links, whatever the CloudFront patterns)."""
    s = slug.lower()
    return s in RESERVED_SLUGS or s.startswith(("_", ".", "admin"))


def slug_shape_ok(slug: str) -> bool:
    """Shape only (no reserved check): 1-40 chars, a-z 0-9 and single hyphens inside."""
    return bool(SLUG_RE.match(slug)) and "--" not in slug


def validate_slug(raw: object) -> str:
    """Returns the normalized slug or raises ValidationError."""
    slug = normalize_slug(raw)
    if not slug:
        raise ValidationError("Slug is required.")
    if is_reserved(slug):
        raise ValidationError(f"'{slug}' is reserved and can't be used as a slug.")
    if not slug_shape_ok(slug):
        raise ValidationError(
            "Slug must be 1-40 characters: lowercase letters, digits and single hyphens, "
            "not starting or ending with a hyphen."
        )
    return slug


def is_valid_public_slug(raw: object) -> bool:
    """For the redirect: would this slug be allowed to exist at all?"""
    slug = normalize_slug(raw)
    return bool(slug) and slug_shape_ok(slug) and not is_reserved(slug)


# ---------- Destinations ----------

def _host_is_ip_literal(host: str) -> bool:
    h = host.strip("[]")
    try:
        ipaddress.ip_address(h)
        return True
    except ValueError:
        pass
    # Old-style numeric forms browsers still accept: 2130706433, 0x7f.1, 0177.0.0.1, 127.1
    labels = h.split(".")
    numeric = re.compile(r"^(?:0x[0-9a-f]*|[0-9]+)$")
    return all(numeric.match(label) for label in labels if label) and any(labels)


def validate_destination(raw: object) -> str:
    """Returns the (trimmed) destination URL or raises ValidationError.

    Rules: absolute https:// URL, at most 2048 characters, ASCII only (percent-encoded /
    punycode), no user:password@, no whitespace or control characters or backslashes, a real DNS hostname (not an IP literal, not localhost or a
    private-network name), and not the short-link host itself.
    """
    if not isinstance(raw, str):
        raise ValidationError("Destination is required.")
    url = raw.strip()
    if not url:
        raise ValidationError("Destination is required.")
    if len(url) > MAX_DESTINATION_LENGTH:
        raise ValidationError(f"Destination is longer than {MAX_DESTINATION_LENGTH} characters.")
    if any(ord(c) < 0x21 or ord(c) == 0x7F for c in url):
        raise ValidationError("Destination can't contain spaces or control characters.")
    if any(ord(c) > 0x7E for c in url):
        # Non-ASCII in a Location header is ambiguous (and a homograph risk); make it explicit.
        raise ValidationError(
            "Destination can only contain plain ASCII characters. Use a percent-encoded / "
            "punycode URL (e.g. https://xn--bcher-kva.example/caf%C3%A9)."
        )
    if "\\" in url:
        raise ValidationError("Destination can't contain backslashes.")
    if not url.lower().startswith("https://"):
        raise ValidationError("Destination must start with https://")

    try:
        parts = urlsplit(url)
        port = parts.port  # raises ValueError on a bad port
    except ValueError as exc:
        raise ValidationError("Destination is not a valid URL.") from exc
    if parts.scheme.lower() != "https":
        raise ValidationError("Destination must start with https://")
    netloc = parts.netloc
    if not netloc:
        raise ValidationError("Destination needs a hostname.")
    if "@" in netloc:
        raise ValidationError("Destination can't contain a username or password.")
    if port is not None and not (1 <= port <= 65535):
        raise ValidationError("Destination has an invalid port.")

    host = (parts.hostname or "").rstrip(".").lower()
    if not host:
        raise ValidationError("Destination needs a hostname.")
    if _host_is_ip_literal(host):
        raise ValidationError("Destination must use a domain name, not an IP address.")
    try:
        ascii_host = host.encode("idna").decode("ascii")
    except (UnicodeError, ValueError) as exc:
        raise ValidationError("Destination hostname is not valid.") from exc
    labels = ascii_host.split(".")
    if len(labels) < 2 or not all(_LABEL_RE.match(label) for label in labels):
        raise ValidationError("Destination hostname is not valid.")
    if not _TLD_RE.match(labels[-1]):
        raise ValidationError("Destination hostname is not valid.")
    if ascii_host in _LOCAL_HOSTS or ascii_host.endswith(_LOCAL_SUFFIXES):
        raise ValidationError("Destination can't point to a local or private hostname.")
    if ascii_host == SHORT_HOST:
        raise ValidationError(f"Destination can't point back at {SHORT_HOST} (redirect loop).")
    return url


def is_safe_destination(raw: object) -> bool:
    try:
        validate_destination(raw)
        return True
    except ValidationError:
        return False


# ---------- Colors and error correction ----------

def normalize_hex(color: str) -> str:
    c = color.lower()
    if len(c) == 4:  # #abc -> #aabbcc
        c = "#" + "".join(ch * 2 for ch in c[1:])
    return c


def validate_colors(raw: object, base: dict | None = None) -> dict:
    """Merges raw onto base (or the defaults). dark and light are required; finder_dark,
    finder_light and data_dark are optional (null or "" removes them)."""
    colors = dict(base or DEFAULT_COLORS)
    if raw is None:
        return colors
    if not isinstance(raw, dict):
        raise ValidationError("Colors must be an object.")
    unknown = set(raw) - set(COLOR_KEYS)
    if unknown:
        raise ValidationError(f"Unknown color keys: {', '.join(sorted(unknown))}")
    for key in COLOR_KEYS:
        if key not in raw:
            continue
        value = raw[key]
        if value in (None, ""):
            if key in REQUIRED_COLOR_KEYS:
                raise ValidationError(f"Color '{key}' is required.")
            colors.pop(key, None)
            continue
        if not isinstance(value, str) or not HEX_COLOR_RE.match(value):
            raise ValidationError(f"Color '{key}' must be a hex color like #1a2b3c.")
        colors[key] = normalize_hex(value)
    return colors


def validate_error_correction(raw: object) -> str:
    if raw in (None, ""):
        return DEFAULT_ERROR_CORRECTION
    if not isinstance(raw, str) or raw.upper() not in ERROR_CORRECTION_LEVELS:
        raise ValidationError("Error correction must be one of L, M, Q, H.")
    return raw.upper()


def _luminance(hex_color: str) -> float:
    c = normalize_hex(hex_color)
    rgb = [int(c[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    lin = [v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4 for v in rgb]
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2]


def contrast_warnings(colors: dict) -> list[str]:
    """Advice, not errors: scanners want dark modules on a light background."""
    warnings = []
    light = _luminance(colors["light"])
    for key in ("dark", "finder_dark", "data_dark"):
        if key not in colors:
            continue
        dark = _luminance(colors[key])
        if dark >= light:
            warnings.append(f"'{key}' is lighter than the background; many scanners fail on light-on-dark codes.")
        else:
            ratio = (light + 0.05) / (dark + 0.05)
            if ratio < 4:
                warnings.append(f"Low contrast between '{key}' and the background ({ratio:.1f}:1). Aim for 4:1 or more.")
    return warnings
