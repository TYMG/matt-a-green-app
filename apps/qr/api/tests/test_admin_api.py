import json
import os

import boto3
import pytest
from moto import mock_aws


def _event(route, body=None, slug=None, claims=None, query=None):
    return {
        "routeKey": route,
        "pathParameters": {"slug": slug} if slug else None,
        "queryStringParameters": query,
        "body": json.dumps(body) if body is not None else None,
        "isBase64Encoded": False,
        "requestContext": {"authorizer": {"jwt": {"claims": claims or {"token_use": "access", "client_id": "client-123"}}}},
    }


@pytest.fixture
def api():
    with mock_aws():
        ddb = boto3.client("dynamodb", region_name="us-east-1")
        ddb.create_table(TableName=os.environ["CODES_TABLE"], BillingMode="PAY_PER_REQUEST",
                         KeySchema=[{"AttributeName": "slug", "KeyType": "HASH"}],
                         AttributeDefinitions=[{"AttributeName": "slug", "AttributeType": "S"}])
        ddb.create_table(TableName=os.environ["SCANS_TABLE"], BillingMode="PAY_PER_REQUEST",
                         KeySchema=[{"AttributeName": "slug", "KeyType": "HASH"}, {"AttributeName": "sk", "KeyType": "RANGE"}],
                         AttributeDefinitions=[{"AttributeName": "slug", "AttributeType": "S"}, {"AttributeName": "sk", "AttributeType": "S"}])
        boto3.client("s3", region_name="us-east-1").create_bucket(Bucket=os.environ["ASSETS_BUCKET"])
        import importlib

        import admin_api
        importlib.reload(admin_api)  # bind clients inside the mock
        yield admin_api


def _call(api, *args, **kwargs):
    res = api.handler(_event(*args, **kwargs))
    return res["statusCode"], json.loads(res["body"])


def test_create_list_get(api):
    status, body = _call(api, "POST /api/codes", {"slug": "Card", "destination": "https://mattagreen.com/about", "label": "Business card"})
    assert status == 201, body
    assert body["code"]["slug"] == "card"
    assert body["code"]["active"] is True and body["code"]["scan_count"] == 0
    assert body["code"]["error_correction"] == "M"
    assert body["code"]["encoded_text"] == "https://qr.mattagreen.com/card"
    status, body = _call(api, "GET /api/codes")
    assert status == 200 and [c["slug"] for c in body["codes"]] == ["card"]
    status, body = _call(api, "GET /api/codes/{slug}", slug="CARD")
    assert status == 200 and body["code"]["label"] == "Business card"


def test_create_rejects_reserved_bad_and_duplicate(api):
    assert _call(api, "POST /api/codes", {"slug": "admin", "destination": "https://a.com"})[0] == 400
    assert _call(api, "POST /api/codes", {"slug": "ok", "destination": "javascript:alert(1)"})[0] == 400
    assert _call(api, "POST /api/codes", {"slug": "ok", "destination": "https://qr.mattagreen.com/x"})[0] == 400
    assert _call(api, "POST /api/codes", {"slug": "ok", "destination": "https://a.com", "colors": {"dark": "red"}})[0] == 400
    assert _call(api, "POST /api/codes", {"slug": "ok", "destination": "https://a.com"})[0] == 201
    status, body = _call(api, "POST /api/codes", {"slug": "OK", "destination": "https://b.com"})
    assert status == 409


def test_update_and_deactivate_never_deletes(api):
    _call(api, "POST /api/codes", {"slug": "pins", "destination": "https://etsy.com"})
    status, body = _call(api, "PUT /api/codes/{slug}", {"destination": "https://www.etsy.com/shop/x", "colors": {"finder_dark": "#f00"}}, slug="pins")
    assert status == 200, body
    assert body["code"]["destination"] == "https://www.etsy.com/shop/x"
    assert body["code"]["colors"] == {"dark": "#000000", "light": "#ffffff", "finder_dark": "#ff0000"}
    assert _call(api, "PUT /api/codes/{slug}", {"slug": "other"}, slug="pins")[0] == 400
    assert _call(api, "PUT /api/codes/{slug}", {"destination": "http://insecure.com"}, slug="pins")[0] == 400
    status, body = _call(api, "DELETE /api/codes/{slug}", slug="pins")
    assert status == 200 and body["code"]["active"] is False
    status, body = _call(api, "GET /api/codes/{slug}", slug="pins")
    assert status == 200 and body["code"]["active"] is False  # still there
    status, body = _call(api, "PUT /api/codes/{slug}", {"active": True}, slug="pins")
    assert body["code"]["active"] is True
    assert _call(api, "DELETE /api/codes/{slug}", slug="nope")[0] == 404


def test_claims_checked(api):
    res = api.handler(_event("GET /api/codes", claims={"token_use": "id", "client_id": "client-123"}))
    assert res["statusCode"] == 401
    res = api.handler(_event("GET /api/codes", claims={"token_use": "access", "client_id": "someone-else"}))
    assert res["statusCode"] == 401


def test_unknown_route(api):
    assert api.handler(_event("GET /api/secrets"))["statusCode"] == 404


def test_render_and_list(api):
    _call(api, "POST /api/codes", {"slug": "flipout", "destination": "https://a.com", "uppercase": True,
                                   "colors": {"dark": "#222222", "light": "#f5deb3"}})
    status, body = _call(api, "POST /api/codes/{slug}/render", {}, slug="flipout")
    assert status == 200, body
    assert body["encoded_text"] == "HTTPS://QR.MATTAGREEN.COM/FLIPOUT"
    assert body["qr"]["mode"] == "alphanumeric"
    assert "X-Amz-Signature" in body["svg_url"] and "X-Amz-Expires=300" in body["svg_url"]
    s3 = boto3.client("s3", region_name="us-east-1")
    key = f"codes/flipout/{body['version']}.svg"
    svg = s3.get_object(Bucket=os.environ["ASSETS_BUCKET"], Key=key)["Body"].read().decode()
    assert "<svg" in svg and "#f5deb3" in svg.lower()
    status, listing = _call(api, "GET /api/codes/{slug}/renders", slug="flipout")
    assert status == 200 and listing["renders"][0]["version"] == body["version"]
    assert _call(api, "POST /api/codes/{slug}/render", {"png_scale": 1000}, slug="flipout")[0] == 400


def test_stats(api):
    _call(api, "POST /api/codes", {"slug": "lymans", "destination": "https://a.com"})
    import redirect_like
    redirect_like.seed(os.environ["SCANS_TABLE"], "lymans")
    status, body = _call(api, "GET /api/codes/{slug}/stats", slug="lymans", query={"days": "30"})
    assert status == 200
    assert body["detailed_scans"] == 3
    assert {r["device"]: r["count"] for r in body["by_device"]} == {"ios": 2, "android": 1}
    assert body["by_city"][0] == {"city": "Washington, US", "count": 2}
    assert len(body["by_day"]) == 1
