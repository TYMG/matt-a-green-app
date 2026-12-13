import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
QR = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(QR, "redirect"))
sys.path.insert(0, os.path.join(QR, "api"))  # qrcore lives here; build.sh copies it into the zip

os.environ.setdefault("AWS_DEFAULT_REGION", "us-east-1")
os.environ.setdefault("AWS_ACCESS_KEY_ID", "testing")
os.environ.setdefault("AWS_SECRET_ACCESS_KEY", "testing")
os.environ.setdefault("CODES_TABLE", "qr-codes-test")
os.environ.setdefault("SCANS_TABLE", "qr-scans-test")
