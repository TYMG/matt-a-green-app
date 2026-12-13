import re

import segno

from qrcore import render


def test_encoded_text_lower_and_upper():
    assert render.encoded_text("card") == "https://qr.mattagreen.com/card"
    assert render.encoded_text("flip-out", uppercase=True) == "HTTPS://QR.MATTAGREEN.COM/FLIP-OUT"


def test_uppercase_uses_alphanumeric_mode_and_is_not_bigger():
    lower = render.make_qr(render.encoded_text("business-card"), "M")
    upper = render.make_qr(render.encoded_text("business-card", True), "M")
    assert upper.mode == "alphanumeric"
    assert lower.mode == "byte"
    assert upper.version <= lower.version


def test_never_micro_qr():
    qr = render.make_qr(render.encoded_text("a", True), "L")
    assert not qr.is_micro


def test_svg_has_colors():
    colors = {"dark": "#112233", "light": "#fafad2", "finder_dark": "#ff0000", "data_dark": "#0000ff"}
    svg = render.render_svg("https://qr.mattagreen.com/card", "M", colors, title="card").decode()
    assert "<svg" in svg and "</svg>" in svg
    low = svg.lower()
    # segno writes the shortest form of each color (#112233 -> #123, #ff0000 -> red)
    for forms in (("#fafad2", "lightgoldenrodyellow"), ("#123", "#112233"), ("red", "#f00", "#ff0000"), ("blue", "#00f", "#0000ff")):
        assert any(f'"{f}"' in low for f in forms), forms
    assert "<title>card</title>" in svg


def test_svg_plain_colors():
    svg = render.render_svg("https://qr.mattagreen.com/x", "H", {"dark": "#123456", "light": "#ffffff"}).decode().lower()
    assert "#123456" in svg
    # white background is drawn (segno writes #fff)
    assert re.search(r'fill="#fff(fff)?"', svg)


def test_png_is_png_and_colored():
    png = render.render_png("https://qr.mattagreen.com/x", "M", {"dark": "#ff0000", "light": "#ffffff"}, scale=4)
    assert png.startswith(b"\x89PNG\r\n\x1a\n")
    # PNG palette contains red
    assert b"\xff\x00\x00" in png


def test_pattern_depends_only_on_text_and_error_correction():
    a = render.make_qr("https://qr.mattagreen.com/card", "M")
    b = render.make_qr("https://qr.mattagreen.com/card", "M")
    assert a.matrix == b.matrix
    assert a.matrix != render.make_qr("https://qr.mattagreen.com/card", "H").matrix


def test_recipe_version_stable_and_sensitive():
    c = {"dark": "#000000", "light": "#ffffff"}
    v1 = render.recipe_version("t", "M", c, 16)
    assert v1 == render.recipe_version("t", "M", dict(c), 16)
    assert v1 != render.recipe_version("t", "M", {**c, "dark": "#111111"}, 16)
    assert re.fullmatch(r"[0-9a-f]{12}", v1)


def test_segno_decodes_back_via_matrix_size():
    info = render.qr_info(render.encoded_text("card"), "M")
    assert info["modules"] == 17 + 4 * info["version"]
