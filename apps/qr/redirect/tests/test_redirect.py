import importlib
import os

import boto3
import pytest
from moto import mock_aws

HOME = "https://mattagreen.com"


@pytest.fixture
def env():
    with mock_aws():
        ddb = boto3.client("dynamodb", region_name="us-east-1")
        ddb.create_table(TableName=os.environ["CODES_TABLE"], BillingMode="PAY_PER_REQUEST",
                         KeySchema=[{"AttributeName": "slug", "KeyType": "HASH"}],
                         AttributeDefinitions=[{"AttributeName": "slug", "AttributeType": "S"}])
        ddb.create_table(TableName=os.environ["SCANS_TABLE"], BillingMode="PAY_PER_REQUEST",
                         KeySchema=[{"AttributeName": "slug", "KeyType": "HASH"}, {"AttributeName": "sk", "KeyType": "RANGE"}],
                         AttributeDefinitions=[{"AttributeName": "slug", "AttributeType": "S"}, {"AttributeName": "sk", "AttributeType": "S"}])

        def put(slug, destination, active=True, count=None):
            item = {"slug": {"S": slug}, "destination": {"S": destination}, "active": {"BOOL": active}}
            if count is not None:
                item["scan_count"] = {"N": str(count)}
            ddb.put_item(TableName=os.environ["CODES_TABLE"], Item=item)

        import redirect_handler
        importlib.reload(redirect_handler)
        yield redirect_handler, ddb, put


def _ev(path, method="GET", headers=None):
    return {"rawPath": path, "headers": headers or {}, "requestContext": {"http": {"method": method}}}


def _count(ddb, slug):
    item = ddb.get_item(TableName=os.environ["CODES_TABLE"], Key={"slug": {"S": slug}})["Item"]
    return int(item.get("scan_count", {"N": "0"})["N"])


def _scans(ddb, slug):
    return ddb.query(TableName=os.environ["SCANS_TABLE"], KeyConditionExpression="slug = :s",
                     ExpressionAttributeValues={":s": {"S": slug}})["Items"]


def test_active_slug_redirects_and_counts(env):
    h, ddb, put = env
    put("card", "https://mattagreen.com/about", count=4)
    res = h.handler(_ev("/card", headers={
        "user-agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)",
        "cloudfront-viewer-country": "US", "cloudfront-viewer-city": "Washington",
        "x-forwarded-for": "203.0.113.9",
    }))
    assert res["statusCode"] == 302
    assert res["headers"]["Location"] == "https://mattagreen.com/about"
    assert res["headers"]["Cache-Control"] == "no-store"
    assert _count(ddb, "card") == 5
    scans = _scans(ddb, "card")
    assert len(scans) == 1
    s = scans[0]
    assert s["device"]["S"] == "ios" and s["country"]["S"] == "US" and s["city"]["S"] == "Washington"
    assert "expires_at" in s
    # no IP or user agent stored anywhere
    flat = str(s)
    assert "203.0.113.9" not in flat and "Mozilla" not in flat


def test_counter_starts_from_missing(env):
    h, ddb, put = env
    put("pins", "https://etsy.com")
    h.handler(_ev("/pins"))
    h.handler(_ev("/pins"))
    assert _count(ddb, "pins") == 2


def test_case_insensitive_and_trailing_slash(env):
    h, ddb, put = env
    put("flip-out", "https://knckr.com")
    for path in ("/FLIP-OUT", "/Flip-Out/", "/flip-out"):
        assert h.handler(_ev(path))["headers"]["Location"] == "https://knckr.com"
    assert _count(ddb, "flip-out") == 3


@pytest.mark.parametrize("path", ["/", "", "/nope", "/admin", "/api", "/a/b", "/.env", "/_x", "/robots.txt",
                                  "/a--b", "/" + "a" * 41, "/%2e%2e", "/<script>"])
def test_unknown_or_bad_paths_go_home(env, path):
    h, ddb, put = env
    put("admin", "https://evil.example")  # even if a reserved slug somehow got into the table
    res = h.handler(_ev(path))
    assert res["statusCode"] == 302 and res["headers"]["Location"] == HOME


def test_inactive_goes_home_and_is_not_counted(env):
    h, ddb, put = env
    put("old", "https://example.com", active=False)
    assert h.handler(_ev("/old"))["headers"]["Location"] == HOME
    assert _count(ddb, "old") == 0


@pytest.mark.parametrize("bad", ["javascript:alert(1)", "http://insecure.com", "https://qr.mattagreen.com/loop",
                                 "https://127.0.0.1/", "https://u:p@example.com", "https://example.com/\r\nX: y"])
def test_bad_stored_destination_goes_home(env, bad):
    h, ddb, put = env
    put("tampered", bad)
    assert h.handler(_ev("/tampered"))["headers"]["Location"] == HOME


def test_head_is_not_counted(env):
    h, ddb, put = env
    put("card", "https://a.com")
    assert h.handler(_ev("/card", method="HEAD"))["statusCode"] == 302
    assert _count(ddb, "card") == 0


def test_scan_detail_count_only(env, monkeypatch):
    h, ddb, put = env
    monkeypatch.setattr(h, "SCAN_DETAIL", "count")
    put("card", "https://a.com")
    h.handler(_ev("/card", headers={"cloudfront-viewer-city": "Washington"}))
    assert _count(ddb, "card") == 1
    assert _scans(ddb, "card") == []


def test_fails_open_when_dynamodb_breaks(env, monkeypatch):
    h, ddb, put = env

    class Broken:
        def get_item(self, **kw):
            raise RuntimeError("dynamodb down")

    monkeypatch.setattr(h, "ddb", Broken())
    res = h.handler(_ev("/card"))
    assert res["statusCode"] == 302 and res["headers"]["Location"] == HOME


def test_scan_write_failure_still_redirects(env, monkeypatch):
    h, ddb, put = env
    put("card", "https://a.com")
    real = h.ddb

    class Flaky:
        def get_item(self, **kw):
            return real.get_item(**kw)

        def update_item(self, **kw):
            raise RuntimeError("throttled")

    monkeypatch.setattr(h, "ddb", Flaky())
    res = h.handler(_ev("/card"))
    assert res["headers"]["Location"] == "https://a.com"


def test_garbage_event_goes_home(env):
    h, _, _ = env
    assert h.handler({})["headers"]["Location"] == HOME
    assert h.handler({"rawPath": None})["headers"]["Location"] == HOME


@pytest.mark.parametrize("headers,expected", [
    ({"cloudfront-is-ios-viewer": "true"}, "ios"),
    ({"cloudfront-is-android-viewer": "true"}, "android"),
    ({"user-agent": "Mozilla/5.0 (Linux; Android 14; Pixel 8)"}, "android"),
    ({"user-agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 14_0)"}, "desktop"),
    ({"user-agent": "Googlebot/2.1"}, "other"),
    ({"user-agent": "facebookexternalhit/1.1", "cloudfront-is-desktop-viewer": "true"}, "other"),
    ({}, "other"),
])
def test_device_class(env, headers, expected):
    h, _, _ = env
    assert h.device_class(headers) == expected
