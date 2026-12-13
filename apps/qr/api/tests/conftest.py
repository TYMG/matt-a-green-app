import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))  # apps/qr/api (qrcore, admin_api)

os.environ.setdefault("AWS_DEFAULT_REGION", "us-east-1")
os.environ.setdefault("AWS_REGION", "us-east-1")
os.environ.setdefault("AWS_ACCESS_KEY_ID", "testing")
os.environ.setdefault("AWS_SECRET_ACCESS_KEY", "testing")
os.environ.setdefault("CODES_TABLE", "qr-codes-test")
os.environ.setdefault("SCANS_TABLE", "qr-scans-test")
os.environ.setdefault("ASSETS_BUCKET", "qr-assets-test")
os.environ.setdefault("USER_POOL_CLIENT_ID", "client-123")
