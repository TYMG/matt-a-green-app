"""Public redirect for qr.mattagreen.com/<slug> (Lambda function URL behind CloudFront + OAC).
Handler: redirect_handler.handler

  active slug        -> 302 to its destination, scan recorded
  anything else      -> 302 to https://mattagreen.com
  any error at all   -> 302 to https://mattagreen.com  (fail open to the home page; a person
                        holding a printed code never sees an error page)

Every response is Cache-Control: no-store, and CloudFront doesn't cache this path either, so a
destination edit takes effect on the very next scan and every scan reaches us to be counted.

SCAN_DETAIL (env):
  "full"  (default) counter + one scans row per scan: time, country, city, device class
  "count" counter only; nothing about the visitor is stored
No IP address, full User-Agent or query string is ever stored.
"""

from __future__ import annotations

import logging
import os
import time
import uuid
from datetime import datetime, timezone
from urllib.parse import unquote

import boto3
from botocore.config import Config

from qrcore.validation import is_safe_destination, is_valid_public_slug, normalize_slug

log = logging.getLogger()
log.setLevel(logging.INFO)

HOME_URL = os.environ.get("HOME_URL", "https://mattagreen.com")
CODES_TABLE = os.environ.get("CODES_TABLE", "")
SCANS_TABLE = os.environ.get("SCANS_TABLE", "")
SCAN_DETAIL = os.environ.get("SCAN_DETAIL", "full").strip().lower()
SCAN_TTL_SECONDS = int(os.environ.get("SCAN_TTL_DAYS", "730")) * 86400

# Short timeouts and few retries: a slow table must not make a visitor wait. If DynamoDB is
# unreachable the visitor still gets the home page quickly.
ddb = boto3.client(
    "dynamodb",
    config=Config(connect_timeout=1, read_timeout=1, retries={"max_attempts": 2, "mode": "standard"}),
)


def _redirect(location: str) -> dict:
    return {
        "statusCode": 302,
        "headers": {
            "Location": location,
            "Cache-Control": "no-store",
            "Referrer-Policy": "no-referrer",
        },
        "body": "",
    }


def _header(headers: dict, name: str) -> str:
    return (headers.get(name) or headers.get(name.lower()) or "").strip()


def device_class(headers: dict) -> str:
    """ios / android / desktop / other. Prefers CloudFront's own device headers, falls back to a
    rough User-Agent check. Only the class is stored, never the User-Agent itself."""
    if _header(headers, "cloudfront-is-ios-viewer") == "true":
        return "ios"
    if _header(headers, "cloudfront-is-android-viewer") == "true":
        return "android"
    ua = _header(headers, "user-agent").lower()
    if any(k in ua for k in ("iphone", "ipad", "ipod")):
        return "ios"
    if "android" in ua:
        return "android"
    if any(k in ua for k in ("bot", "crawl", "spider", "preview", "facebookexternalhit", "slurp")):
        return "other"
    if _header(headers, "cloudfront-is-desktop-viewer") == "true":
        return "desktop"
    if any(k in ua for k in ("windows nt", "macintosh", "x11", "cros")):
        return "desktop"
    return "other"


def _geo(headers: dict, name: str, limit: int) -> str:
    value = _header(headers, name)
    try:
        value = unquote(value)
    except Exception:  # noqa: BLE001
        pass
    return "".join(c for c in value if c.isprintable())[:limit]


def record_scan(slug: str, headers: dict) -> None:
    """Atomic counter always; a detail row only when SCAN_DETAIL is "full"."""
    ddb.update_item(
        TableName=CODES_TABLE,
        Key={"slug": {"S": slug}},
        UpdateExpression="ADD scan_count :one",
        ExpressionAttributeValues={":one": {"N": "1"}},
    )
    if SCAN_DETAIL != "full":
        return
    now = datetime.now(timezone.utc)
    ts = now.isoformat(timespec="milliseconds").replace("+00:00", "Z")
    item = {
        "slug": {"S": slug},
        "sk": {"S": f"{ts}#{uuid.uuid4().hex}"},
        "ts": {"S": ts},
        "device": {"S": device_class(headers)},
        "expires_at": {"N": str(int(time.time()) + SCAN_TTL_SECONDS)},
    }
    country = _geo(headers, "cloudfront-viewer-country", 2).upper()
    city = _geo(headers, "cloudfront-viewer-city", 64)
    if country:
        item["country"] = {"S": country}
    if city:
        item["city"] = {"S": city}
    ddb.put_item(TableName=SCANS_TABLE, Item=item)


def handler(event: dict, context: object = None) -> dict:
    try:
        path = event.get("rawPath") or "/"
        raw = path.strip("/")
        if "/" in raw:  # only /<slug> exists
            return _redirect(HOME_URL)
        slug = normalize_slug(raw)
        if not is_valid_public_slug(slug):
            return _redirect(HOME_URL)

        res = ddb.get_item(
            TableName=CODES_TABLE,
            Key={"slug": {"S": slug}},
            ProjectionExpression="destination, active",
        )
        item = res.get("Item")
        if not item or not item.get("active", {}).get("BOOL", False):
            return _redirect(HOME_URL)
        destination = item.get("destination", {}).get("S", "")
        if not is_safe_destination(destination):  # double-check before sending anyone anywhere
            log.warning("Stored destination for %s failed validation; sent home", slug)
            return _redirect(HOME_URL)

        method = event.get("requestContext", {}).get("http", {}).get("method", "GET")
        if method == "GET":
            try:
                record_scan(slug, event.get("headers") or {})
            except Exception:  # noqa: BLE001 - counting must never block the redirect
                log.exception("Could not record scan for %s", slug)
        return _redirect(destination.strip())
    except Exception:  # noqa: BLE001 - fail open to the home page
        log.exception("Redirect failed; sent home")
        return _redirect(HOME_URL)
