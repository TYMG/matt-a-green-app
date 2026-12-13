"""Admin API for qr.mattagreen.com (API Gateway HTTP API, payload 2.0, behind a Cognito JWT
authorizer). Handler: admin_api.handler

Routes (all require a valid Cognito access token; API Gateway checks it before we run):
  GET    /api/codes                       list codes (active and inactive)
  POST   /api/codes                       create a code
  GET    /api/codes/{slug}                one code
  PUT    /api/codes/{slug}                change destination / colors / label / notes / placement /
                                          error_correction / uppercase / active
  DELETE /api/codes/{slug}                deactivate (active=false). Never a hard delete: printed
                                          codes must never die silently.
  GET    /api/codes/{slug}/stats?days=90  counts by day, device, city, country
  POST   /api/codes/{slug}/render         SVG + PNG into the assets bucket, presigned GET URLs back
  GET    /api/codes/{slug}/renders        earlier renders, newest first, with presigned URLs
"""

from __future__ import annotations

import base64
import json
import logging
import os
from collections import Counter
from datetime import datetime, timedelta, timezone

import boto3
from botocore.config import Config
from botocore.exceptions import ClientError

from qrcore import render as qrrender
from qrcore.validation import (
    ValidationError,
    contrast_warnings,
    normalize_slug,
    validate_colors,
    validate_destination,
    validate_error_correction,
    validate_slug,
)

log = logging.getLogger()
log.setLevel(logging.INFO)

CODES_TABLE = os.environ.get("CODES_TABLE", "")
SCANS_TABLE = os.environ.get("SCANS_TABLE", "")
ASSETS_BUCKET = os.environ.get("ASSETS_BUCKET", "")
CLIENT_ID = os.environ.get("USER_POOL_CLIENT_ID", "")
REGION = os.environ.get("AWS_REGION", "us-east-1")
URL_EXPIRY_SECONDS = int(os.environ.get("URL_EXPIRY_SECONDS", "300"))
MAX_TEXT = 500  # label / notes / placement
MAX_STATS_ITEMS = 50_000

_cfg = Config(retries={"max_attempts": 3, "mode": "standard"})
ddb = boto3.client("dynamodb", config=_cfg)
# Regional, virtual-hosted URLs (bucket.s3.us-east-1.amazonaws.com), which the admin CSP allows.
s3 = boto3.client(
    "s3", region_name=REGION, endpoint_url=f"https://s3.{REGION}.amazonaws.com",
    config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}),
)


# ---------- small helpers ----------

class HttpError(Exception):
    def __init__(self, status: int, message: str):
        super().__init__(message)
        self.status = status
        self.message = message


def _resp(status: int, body: object) -> dict:
    return {
        "statusCode": status,
        "headers": {"Content-Type": "application/json", "Cache-Control": "no-store"},
        "body": json.dumps(body, default=str),
    }


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def _body(event: dict) -> dict:
    raw = event.get("body") or ""
    if event.get("isBase64Encoded"):
        raw = base64.b64decode(raw).decode("utf-8")
    if not raw:
        return {}
    if len(raw) > 16_384:
        raise HttpError(413, "Request body too large.")
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise HttpError(400, "Body must be JSON.") from exc
    if not isinstance(data, dict):
        raise HttpError(400, "Body must be a JSON object.")
    return data


def _text(value: object, name: str) -> str:
    if value is None:
        return ""
    if not isinstance(value, str):
        raise ValidationError(f"'{name}' must be text.")
    value = value.strip()
    if len(value) > MAX_TEXT:
        raise ValidationError(f"'{name}' is longer than {MAX_TEXT} characters.")
    return value


def _bool(value: object, name: str) -> bool:
    if not isinstance(value, bool):
        raise ValidationError(f"'{name}' must be true or false.")
    return value


# DynamoDB attribute-value <-> plain Python (only the shapes this app stores).
def _to_av(value: object) -> dict:
    if isinstance(value, bool):
        return {"BOOL": value}
    if isinstance(value, (int, float)):
        return {"N": str(value)}
    if isinstance(value, dict):
        return {"M": {k: _to_av(v) for k, v in value.items()}}
    return {"S": str(value)}


def _from_av(av: dict) -> object:
    (kind, value), = av.items()
    if kind == "S":
        return value
    if kind == "N":
        return int(value) if value.lstrip("-").isdigit() else float(value)
    if kind == "BOOL":
        return value
    if kind == "M":
        return {k: _from_av(v) for k, v in value.items()}
    if kind == "NULL":
        return None
    if kind == "L":
        return [_from_av(v) for v in value]
    return value


def _item(raw: dict) -> dict:
    return {k: _from_av(v) for k, v in raw.items()}


def _check_claims(event: dict) -> None:
    """Defense in depth. API Gateway's JWT authorizer already verified the token's signature,
    issuer, expiry and client. Here we also insist it is an *access* token for our client."""
    claims = (event.get("requestContext", {}).get("authorizer", {}).get("jwt", {}).get("claims", {}))
    if claims.get("token_use") != "access":
        raise HttpError(401, "Access token required.")
    if CLIENT_ID and claims.get("client_id") != CLIENT_ID:
        raise HttpError(401, "Token is for another client.")


def _get_code(slug: str) -> dict:
    res = ddb.get_item(TableName=CODES_TABLE, Key={"slug": {"S": slug}}, ConsistentRead=True)
    if "Item" not in res:
        raise HttpError(404, "No code with that slug.")
    return _item(res["Item"])


def _public(code: dict) -> dict:
    code = dict(code)
    code.setdefault("scan_count", 0)
    code["short_url"] = qrrender.encoded_text(code["slug"], False)
    code["encoded_text"] = qrrender.encoded_text(code["slug"], bool(code.get("uppercase")))
    return code


# ---------- routes ----------

def list_codes(event: dict) -> dict:
    items, start = [], None
    while True:
        kwargs = {"TableName": CODES_TABLE}
        if start:
            kwargs["ExclusiveStartKey"] = start
        res = ddb.scan(**kwargs)
        items.extend(_item(i) for i in res.get("Items", []))
        start = res.get("LastEvaluatedKey")
        if not start:
            break
    items.sort(key=lambda c: c.get("created_at", ""), reverse=True)
    return _resp(200, {"codes": [_public(c) for c in items]})


def create_code(event: dict) -> dict:
    body = _body(event)
    slug = validate_slug(body.get("slug"))
    now = _now()
    code = {
        "slug": slug,
        "destination": validate_destination(body.get("destination")),
        "colors": validate_colors(body.get("colors")),
        "error_correction": validate_error_correction(body.get("error_correction")),
        "uppercase": _bool(body.get("uppercase", False), "uppercase"),
        "label": _text(body.get("label"), "label"),
        "notes": _text(body.get("notes"), "notes"),
        "placement": _text(body.get("placement"), "placement"),
        "created_at": now,
        "updated_at": now,
        "active": True,
        "scan_count": 0,
    }
    try:
        ddb.put_item(
            TableName=CODES_TABLE,
            Item={k: _to_av(v) for k, v in code.items()},
            ConditionExpression="attribute_not_exists(slug)",
        )
    except ClientError as exc:
        if exc.response["Error"]["Code"] == "ConditionalCheckFailedException":
            raise HttpError(409, f"'{slug}' already exists (it may be deactivated; reactivate it instead).") from exc
        raise
    return _resp(201, {"code": _public(code), "warnings": contrast_warnings(code["colors"])})


def get_code(event: dict, slug: str) -> dict:
    return _resp(200, {"code": _public(_get_code(slug))})


def update_code(event: dict, slug: str) -> dict:
    body = _body(event)
    current = _get_code(slug)
    allowed = {"destination", "colors", "error_correction", "uppercase", "label", "notes", "placement", "active"}
    unknown = set(body) - allowed
    if unknown:
        raise ValidationError(f"Can't change: {', '.join(sorted(unknown))}")
    changes: dict = {}
    if "destination" in body:
        changes["destination"] = validate_destination(body["destination"])
    if "colors" in body:
        changes["colors"] = validate_colors(body["colors"], base=current.get("colors"))
    if "error_correction" in body:
        changes["error_correction"] = validate_error_correction(body["error_correction"])
    if "uppercase" in body:
        changes["uppercase"] = _bool(body["uppercase"], "uppercase")
    if "active" in body:
        changes["active"] = _bool(body["active"], "active")
    for key in ("label", "notes", "placement"):
        if key in body:
            changes[key] = _text(body[key], key)
    if not changes:
        raise ValidationError("Nothing to change.")
    changes["updated_at"] = _now()

    names = {f"#k{i}": k for i, k in enumerate(changes)}
    values = {f":v{i}": _to_av(v) for i, v in enumerate(changes.values())}
    expr = "SET " + ", ".join(f"#k{i} = :v{i}" for i in range(len(changes)))
    res = ddb.update_item(
        TableName=CODES_TABLE,
        Key={"slug": {"S": slug}},
        UpdateExpression=expr,
        ExpressionAttributeNames=names,
        ExpressionAttributeValues=values,
        ConditionExpression="attribute_exists(slug)",
        ReturnValues="ALL_NEW",
    )
    code = _item(res["Attributes"])
    return _resp(200, {"code": _public(code), "warnings": contrast_warnings(code["colors"])})


def deactivate_code(event: dict, slug: str) -> dict:
    _get_code(slug)
    res = ddb.update_item(
        TableName=CODES_TABLE,
        Key={"slug": {"S": slug}},
        UpdateExpression="SET active = :f, updated_at = :u",
        ExpressionAttributeValues={":f": {"BOOL": False}, ":u": {"S": _now()}},
        ConditionExpression="attribute_exists(slug)",
        ReturnValues="ALL_NEW",
    )
    return _resp(200, {"code": _public(_item(res["Attributes"])),
                       "note": "Deactivated, not deleted. Scans now go to https://mattagreen.com; reactivate any time."})


def stats(event: dict, slug: str) -> dict:
    code = _get_code(slug)
    params = event.get("queryStringParameters") or {}
    try:
        days = int(params.get("days", "90"))
    except ValueError:
        days = 90
    days = max(1, min(days, 730))
    since = (datetime.now(timezone.utc) - timedelta(days=days)).strftime("%Y-%m-%d")

    by_day, by_device, by_city, by_country = Counter(), Counter(), Counter(), Counter()
    total, start, truncated = 0, None, False
    while True:
        kwargs = {
            "TableName": SCANS_TABLE,
            "KeyConditionExpression": "slug = :s AND sk >= :since",
            "ExpressionAttributeValues": {":s": {"S": slug}, ":since": {"S": since}},
            "ProjectionExpression": "ts, device, city, country",
        }
        if start:
            kwargs["ExclusiveStartKey"] = start
        res = ddb.query(**kwargs)
        for raw in res.get("Items", []):
            scan = _item(raw)
            total += 1
            by_day[str(scan.get("ts", ""))[:10]] += 1
            by_device[scan.get("device") or "other"] += 1
            country = scan.get("country") or ""
            city = scan.get("city") or ""
            by_country[country or "unknown"] += 1
            by_city[f"{city}, {country}" if city else (country or "unknown")] += 1
        start = res.get("LastEvaluatedKey")
        if not start:
            break
        if total >= MAX_STATS_ITEMS:
            truncated = True
            break

    def rows(counter: Counter, key: str) -> list[dict]:
        return [{key: k, "count": v} for k, v in counter.most_common()]

    return _resp(200, {
        "slug": slug,
        "scan_count": code.get("scan_count", 0),  # every scan ever, even with SCAN_DETAIL=count
        "days": days,
        "detailed_scans": total,  # scans with detail stored in this window
        "truncated": truncated,
        "by_day": sorted(rows(by_day, "day"), key=lambda r: r["day"]),
        "by_device": rows(by_device, "device"),
        "by_city": rows(by_city, "city")[:50],
        "by_country": rows(by_country, "country"),
    })


def _presign(key: str, filename: str) -> str:
    return s3.generate_presigned_url(
        "get_object",
        Params={"Bucket": ASSETS_BUCKET, "Key": key,
                "ResponseContentDisposition": f'attachment; filename="{filename}"'},
        ExpiresIn=URL_EXPIRY_SECONDS,
    )


def _presign_inline(key: str) -> str:
    return s3.generate_presigned_url(
        "get_object", Params={"Bucket": ASSETS_BUCKET, "Key": key}, ExpiresIn=URL_EXPIRY_SECONDS,
    )


def render(event: dict, slug: str) -> dict:
    body = _body(event)
    code = _get_code(slug)
    png_scale = body.get("png_scale", 16)
    if not isinstance(png_scale, int) or isinstance(png_scale, bool) or not (4 <= png_scale <= 40):
        raise ValidationError("png_scale must be a whole number from 4 to 40.")
    colors = validate_colors(code.get("colors"))  # re-check what's stored
    ec = validate_error_correction(code.get("error_correction"))
    text = qrrender.encoded_text(slug, bool(code.get("uppercase")))
    version = qrrender.recipe_version(text, ec, colors, png_scale)

    svg = qrrender.render_svg(text, ec, colors, title=f"{qrrender.SHORT_HOST}/{slug}")
    png = qrrender.render_png(text, ec, colors, scale=png_scale)
    base = f"codes/{slug}/{version}"
    meta = {"slug": slug, "error-correction": ec, "encoded": text[:200]}
    s3.put_object(Bucket=ASSETS_BUCKET, Key=f"{base}.svg", Body=svg, ContentType="image/svg+xml", Metadata=meta)
    s3.put_object(Bucket=ASSETS_BUCKET, Key=f"{base}.png", Body=png, ContentType="image/png", Metadata=meta)

    return _resp(200, {
        "slug": slug,
        "version": version,
        "encoded_text": text,
        "qr": qrrender.qr_info(text, ec),
        "svg_url": _presign(f"{base}.svg", f"qr-{slug}-{version}.svg"),
        "png_url": _presign(f"{base}.png", f"qr-{slug}-{version}.png"),
        "png_preview_url": _presign_inline(f"{base}.png"),
        "expires_in": URL_EXPIRY_SECONDS,
        "warnings": contrast_warnings(colors),
    })


def list_renders(event: dict, slug: str) -> dict:
    _get_code(slug)
    prefix = f"codes/{slug}/"
    res = s3.list_objects_v2(Bucket=ASSETS_BUCKET, Prefix=prefix, MaxKeys=200)
    versions: dict[str, dict] = {}
    for obj in res.get("Contents", []):
        name = obj["Key"][len(prefix):]
        version, _, ext = name.rpartition(".")
        if ext not in ("svg", "png") or "/" in version:
            continue
        entry = versions.setdefault(version, {"version": version, "rendered_at": obj["LastModified"]})
        entry[f"{ext}_url"] = _presign(obj["Key"], f"qr-{slug}-{version}.{ext}")
        entry["rendered_at"] = max(entry["rendered_at"], obj["LastModified"])
    out = sorted(versions.values(), key=lambda v: v["rendered_at"], reverse=True)
    return _resp(200, {"slug": slug, "renders": out, "expires_in": URL_EXPIRY_SECONDS})


ROUTES = {
    "GET /api/codes": lambda e, s: list_codes(e),
    "POST /api/codes": lambda e, s: create_code(e),
    "GET /api/codes/{slug}": get_code,
    "PUT /api/codes/{slug}": update_code,
    "DELETE /api/codes/{slug}": deactivate_code,
    "GET /api/codes/{slug}/stats": stats,
    "POST /api/codes/{slug}/render": render,
    "GET /api/codes/{slug}/renders": list_renders,
}


def handler(event: dict, context: object = None) -> dict:
    route = event.get("routeKey", "")
    fn = ROUTES.get(route)
    if fn is None:
        return _resp(404, {"error": "Not found."})
    try:
        _check_claims(event)
        slug = ""
        if "{slug}" in route:
            slug = normalize_slug((event.get("pathParameters") or {}).get("slug"))
            if not slug:
                raise HttpError(404, "No code with that slug.")
        return fn(event, slug)
    except HttpError as exc:
        return _resp(exc.status, {"error": exc.message})
    except ValidationError as exc:
        return _resp(400, {"error": str(exc)})
    except Exception:  # noqa: BLE001 - never leak internals to the browser
        log.exception("Unhandled error on %s", route)
        return _resp(500, {"error": "Something went wrong. Check the Lambda logs."})
