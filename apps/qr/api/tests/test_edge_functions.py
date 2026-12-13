"""Runs the CloudFront Functions (infra/functions/*) in Node with the reserved list filled in the
way Terraform's templatefile() does. Skipped when node isn't installed."""
import json
import os
import shutil
import subprocess

import pytest

from qrcore.validation import RESERVED_SLUGS

QR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
FUNCS = os.path.join(QR, "infra", "functions")
pytestmark = pytest.mark.skipif(shutil.which("node") is None, reason="node not installed")


def _short_links_code():
    with open(os.path.join(FUNCS, "short-links.js.tftpl"), encoding="utf-8") as f:
        tpl = f.read()
    # Same substitutions as site.tf; any other ${ in the template would be a Terraform error.
    code = tpl.replace("${home_url}", "https://mattagreen.com").replace(
        "${reserved}", json.dumps({s: True for s in sorted(RESERVED_SLUGS)}))
    assert "${" not in code and "%{" not in code
    return code


def _run(code, uris):
    harness = code + """
var out = [];
var uris = %s;
for (var i = 0; i < uris.length; i++) {
  var r = handler({request: {method: 'GET', uri: uris[i], querystring: {utm: {value: 'x'}}, headers: {}, cookies: {}}});
  out.push(r.statusCode ? {status: r.statusCode, location: r.headers.location ? r.headers.location.value : null,
                           body: r.body ? r.body.data : null}
                        : {uri: r.uri, qs: Object.keys(r.querystring).length});
}
console.log(JSON.stringify(out));
""" % json.dumps(uris)
    res = subprocess.run(["node", "-e", harness], capture_output=True, text=True, check=True)
    return json.loads(res.stdout)


def test_short_links_edge_function():
    uris = ["/", "/card", "/CARD/", "/flip-out", "/admin", "/API", "/.env", "/_x", "/a--b", "/robots.txt",
            "/favicon.ico", "/a/b", "/" + "a" * 41, "/%41dmin", "/mattagreen", "/wp-login.php",
            "/admin-event", "/ADMINX/", "/administrator", "/badmin"]
    out = dict(zip(uris, _run(_short_links_code(), uris)))
    home = {"status": 302, "location": "https://mattagreen.com", "body": None}
    assert out["/"] == home
    assert out["/card"] == {"uri": "/card", "qs": 0}
    assert out["/CARD/"] == {"uri": "/card", "qs": 0}
    assert out["/flip-out"] == {"uri": "/flip-out", "qs": 0}
    assert out["/badmin"] == {"uri": "/badmin", "qs": 0}
    for u in ["/admin", "/API", "/.env", "/_x", "/a--b", "/favicon.ico", "/a/b", "/" + "a" * 41, "/%41dmin",
              "/mattagreen", "/wp-login.php", "/admin-event", "/ADMINX/", "/administrator"]:
        assert out[u] == home, u
    assert out["/robots.txt"]["status"] == 200 and "Disallow: /" in out["/robots.txt"]["body"]


def test_admin_spa_function():
    with open(os.path.join(FUNCS, "admin.js"), encoding="utf-8") as f:
        code = f.read()
    uris = ["/admin", "/admin/", "/admin/codes/card", "/admin/new", "/admin/assets/index-abc.js",
            "/admin/config.json", "/admin/codes/admin-event"]
    out = dict(zip(uris, _run(code, uris)))
    # Only /admin and /admin/* reach this function (two exact CloudFront behaviors).
    for u in ["/admin", "/admin/", "/admin/codes/card", "/admin/new", "/admin/codes/admin-event"]:
        assert out[u]["uri"] == "/admin/index.html", u
    assert out["/admin/assets/index-abc.js"]["uri"] == "/admin/assets/index-abc.js"
    assert out["/admin/config.json"]["uri"] == "/admin/config.json"


def test_admin_behaviors_are_exact():
    """site.tf must route exactly /admin and /admin/* to the bucket, never /admin*."""
    with open(os.path.join(QR, "infra", "site.tf"), encoding="utf-8") as f:
        tf = f.read()
    assert '"/admin*"' not in tf
    assert 'for_each = ["/admin", "/admin/*"]' in tf
