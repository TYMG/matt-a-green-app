"""Seeds scan rows the way the redirect writes them (for stats tests)."""
from datetime import datetime, timezone

import boto3


def seed(table, slug):
    ddb = boto3.client("dynamodb", region_name="us-east-1")
    ts = datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")
    rows = [("ios", "Washington", "US"), ("ios", "Washington", "US"), ("android", "Arlington", "US")]
    for i, (device, city, country) in enumerate(rows):
        ddb.put_item(TableName=table, Item={
            "slug": {"S": slug}, "sk": {"S": f"{ts}#{i}"}, "ts": {"S": ts},
            "device": {"S": device}, "city": {"S": city}, "country": {"S": country},
            "expires_at": {"N": "9999999999"},
        })
