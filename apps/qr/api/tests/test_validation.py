import pytest

from qrcore.validation import (
    RESERVED_SLUGS,
    ValidationError,
    contrast_warnings,
    is_reserved,
    is_safe_destination,
    is_valid_public_slug,
    validate_colors,
    validate_destination,
    validate_error_correction,
    validate_slug,
)


# ---------- slugs ----------

@pytest.mark.parametrize("slug", ["a", "7", "card", "lymans", "flip-out", "ftfo-2027", "a" * 40, "a-b-c", "x1"])
def test_good_slugs(slug):
    assert validate_slug(slug) == slug


@pytest.mark.parametrize("raw,expected", [("  Card ", "card"), ("FLIPOUT", "flipout"), ("Pins-2", "pins-2")])
def test_slugs_are_normalized(raw, expected):
    assert validate_slug(raw) == expected


@pytest.mark.parametrize("slug", [
    "", " ", None, 42, "-card", "card-", "a--b", "a" * 41, "with space", "under_score", "dot.ted",
    "slash/x", "emoji😀", "ca%72d", "tab\tx", "new\nline", "üml", "a-", "-",
])
def test_bad_slugs(slug):
    with pytest.raises(ValidationError):
        validate_slug(slug)


@pytest.mark.parametrize("slug", sorted(RESERVED_SLUGS))
def test_every_reserved_word_is_rejected(slug):
    with pytest.raises(ValidationError):
        validate_slug(slug)
    with pytest.raises(ValidationError):
        validate_slug(slug.upper())
    assert not is_valid_public_slug(slug)


@pytest.mark.parametrize("slug", ["_hidden", ".env", ".git", "_next", ".well-known"])
def test_underscore_and_dot_prefixes_are_reserved(slug):
    assert is_reserved(slug)
    with pytest.raises(ValidationError):
        validate_slug(slug)


@pytest.mark.parametrize("slug", ["admin-event", "adminx", "administrator", "Admin2", "admins"])
def test_admin_prefix_is_reserved(slug):
    # CloudFront sends /admin and /admin/* to the admin bucket; keep every admin-looking slug out.
    assert is_reserved(slug)
    assert not is_valid_public_slug(slug)
    with pytest.raises(ValidationError, match="reserved"):
        validate_slug(slug)


@pytest.mark.parametrize("slug", ["badmin", "my-admin", "adm", "ad-min"])
def test_admin_inside_or_partial_is_fine(slug):
    assert validate_slug(slug) == slug


def test_required_reserved_words_present():
    must = {"admin", "api", "login", "logout", "favicon.ico", "robots.txt", ".well-known", "qr", "s",
            "go", "r", "u", "l", "mattagreen", "apple-app-site-association", "security.txt", "index.html"}
    assert must <= RESERVED_SLUGS


def test_reserved_message_mentions_reserved():
    with pytest.raises(ValidationError, match="reserved"):
        validate_slug("Admin")


# ---------- destinations ----------

@pytest.mark.parametrize("url", [
    "https://mattagreen.com",
    "https://www.etsy.com/shop/SuperJackpotPinsShop",
    "https://knckr.com/split-flip-island?utm_source=qr&utm_medium=card",
    "https://example.com:8443/path#frag",
    "https://xn--bcher-kva.example/",
    "https://example.com/caf%C3%A9?q=%E2%9C%93",
    "HTTPS://Example.COM/Upper",
    "https://mattagreen.com.",
    "https://sub.qr.mattagreen.com.evil.example/",
    "https://www.mattagreen.com/qr",
    "https://a.co/" + "x" * 2000,
])
def test_good_destinations(url):
    assert validate_destination(url) == url.strip()


@pytest.mark.parametrize("url", [
    # scheme attacks
    "javascript:alert(1)",
    "JavaScript:alert(document.cookie)",
    " javascript:alert(1)",
    "data:text/html,<script>alert(1)</script>",
    "data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==",
    "file:///etc/passwd",
    "vbscript:msgbox(1)",
    "http://example.com",
    "ftp://example.com/file",
    "//example.com/protocol-relative",
    "example.com",
    "/relative/path",
    "https:example.com",
    "https:/example.com",
    "https:///example.com",
    "https://",
    # credentials / confusion
    "https://user:pass@example.com/",
    "https://user@example.com/",
    "https://mattagreen.com@evil.example/",
    "https://evil.example\\@mattagreen.com/",
    "https://evil.example\\mattagreen.com",
    # whitespace and control characters
    "https://exa mple.com/",
    "https://example.com/\nSet-Cookie:x=1",
    "https://example.com/\r\nLocation: https://evil.example",
    "https://example.com/\tx",
    "https://exam\x00ple.com/",
    # non-ASCII (must be percent-encoded / punycode)
    "https://bücher.example/",
    "https://example.com/café",
    "https://example.com/?q=✓",
    "https://exаmple.com/",  # Cyrillic a (homograph)
    "https://example.com/a\u00a0b",
    "https://example.com/\u200b",
    "https://example.com/a\u2028b",
    # IP literals and local names
    "https://127.0.0.1/",
    "https://10.0.0.1/admin",
    "https://169.254.169.254/latest/meta-data/",
    "https://[::1]/",
    "https://[fe80::1]/",
    "https://2130706433/",
    "https://0x7f000001/",
    "https://0x7f.1/",
    "https://0177.0.0.1/",
    "https://127.1/",
    "https://localhost/",
    "https://LOCALHOST:8080/",
    "https://foo.localhost/",
    "https://printer.local/",
    "https://db.internal/",
    "https://router.home.arpa/",
    # redirect loops
    "https://qr.mattagreen.com/other",
    "https://QR.MATTAGREEN.COM/X",
    "https://qr.mattagreen.com./loop",
    "https://qr.mattagreen.com:443/loop",
    # malformed hosts
    "https://-bad-.com/",
    "https://bad..com/",
    "https://nodot/",
    "https://example.123/",
    "https://example.com:99999/",
    "https://example.com:abc/",
    # size and type
    "https://a.co/" + "x" * 2050,
    "",
    None,
    123,
    ["https://example.com"],
])
def test_bad_destinations(url):
    with pytest.raises(ValidationError):
        validate_destination(url)
    assert not is_safe_destination(url)


def test_non_ascii_destination_message():
    with pytest.raises(ValidationError, match="percent-encoded / punycode"):
        validate_destination("https://bücher.example/")


# ---------- colors / error correction ----------

def test_colors_default_and_merge():
    assert validate_colors(None) == {"dark": "#000000", "light": "#ffffff"}
    merged = validate_colors({"finder_dark": "#F00", "data_dark": "#112233"})
    assert merged == {"dark": "#000000", "light": "#ffffff", "finder_dark": "#ff0000", "data_dark": "#112233"}
    # null removes an optional color but never a required one
    assert "finder_dark" not in validate_colors({"finder_dark": None}, base=merged)
    with pytest.raises(ValidationError):
        validate_colors({"dark": None})


@pytest.mark.parametrize("colors", [
    {"dark": "red"}, {"dark": "#12345"}, {"light": "url(javascript:x)"}, {"dark": "#00000g"},
    {"glow": "#000000"}, "black", {"dark": 0},
])
def test_bad_colors(colors):
    with pytest.raises(ValidationError):
        validate_colors(colors)


def test_error_correction():
    assert validate_error_correction(None) == "M"
    assert validate_error_correction("h") == "H"
    for bad in ("X", "medium", 1):
        with pytest.raises(ValidationError):
            validate_error_correction(bad)


def test_contrast_warnings():
    assert contrast_warnings({"dark": "#000000", "light": "#ffffff"}) == []
    assert contrast_warnings({"dark": "#ffffff", "light": "#000000"})  # inverted
    assert contrast_warnings({"dark": "#cccccc", "light": "#ffffff"})  # too faint
