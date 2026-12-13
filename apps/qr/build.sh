#!/usr/bin/env bash
# Builds everything apps/qr/infra deploys:
#   apps/qr/dist/redirect.zip   redirect Lambda (redirect_handler.py + qrcore rules)
#   apps/qr/dist/api.zip        admin API Lambda (admin_api.py + qrcore + segno)
#   apps/qr/web/dist/           admin web app (Vite, base /admin/)
#
#   ./apps/qr/build.sh              build all
#   ./apps/qr/build.sh --test       run the Python tests first (and web unit tests), then build
#   ./apps/qr/build.sh --no-web     Lambda zips only
#
# The zips are byte-for-byte repeatable (sorted entries, fixed timestamps), so Terraform only
# redeploys a Lambda when its code actually changed. segno is pure Python, so pip installing it
# here works for the arm64 Lambda from any machine. No AWS calls are made.
set -euo pipefail
QR="$(cd "$(dirname "$0")" && pwd)"
BUILD="$QR/.build"
DIST="$QR/dist"
PY="${PYTHON:-python3}"
RUN_TESTS=0
BUILD_WEB=1
for arg in "$@"; do
  case "$arg" in
    --test) RUN_TESTS=1 ;;
    --no-web) BUILD_WEB=0 ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

if [ "$RUN_TESTS" = 1 ]; then
  echo "== Python tests"
  VENV="$QR/.venv"
  [ -x "$VENV/bin/python" ] || "$PY" -m venv "$VENV"
  "$VENV/bin/pip" install -q -r "$QR/api/requirements-dev.txt"
  (cd "$QR" && "$VENV/bin/python" -m pytest -q api/tests redirect/tests)
fi

rm -rf "$BUILD" && mkdir -p "$BUILD/redirect/qrcore" "$BUILD/api" "$DIST"

echo "== redirect.zip"
cp "$QR/redirect/redirect_handler.py" "$BUILD/redirect/"
cp "$QR/api/qrcore/__init__.py" "$QR/api/qrcore/validation.py" "$QR/api/qrcore/reserved_slugs.json" "$BUILD/redirect/qrcore/"

echo "== api.zip"
cp "$QR/api/admin_api.py" "$BUILD/api/"
cp -R "$QR/api/qrcore" "$BUILD/api/qrcore"
"$PY" -m pip install -q --disable-pip-version-check --no-deps --no-compile \
  --only-binary=:all: --target "$BUILD/api" -r "$QR/api/requirements.txt"
find "$BUILD" -name __pycache__ -type d -prune -exec rm -rf {} +
rm -rf "$BUILD/api/bin" "$BUILD/api/share"  # segno CLI script and man page; not needed in Lambda

"$PY" - "$BUILD" "$DIST" <<'PYZIP'
import os, sys, zipfile
build, dist = sys.argv[1], sys.argv[2]
for name in ("redirect", "api"):
    root = os.path.join(build, name)
    files = []
    for d, _, fs in os.walk(root):
        for f in fs:
            full = os.path.join(d, f)
            files.append((os.path.relpath(full, root).replace(os.sep, "/"), full))
    out = os.path.join(dist, f"{name}.zip")
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for arc, full in sorted(files):
            info = zipfile.ZipInfo(arc, date_time=(1980, 1, 1, 0, 0, 0))
            info.external_attr = 0o644 << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            with open(full, "rb") as fh:
                z.writestr(info, fh.read())
    print(f"   {out} ({os.path.getsize(out) // 1024} KB, {len(files)} files)")
PYZIP

if [ "$BUILD_WEB" = 1 ]; then
  echo "== admin web"
  cd "$QR/web"
  if [ -f package-lock.json ]; then npm ci --no-audit --no-fund; else npm install --no-audit --no-fund; fi
  [ "$RUN_TESTS" = 1 ] && npm test
  npm run build
  echo "   $QR/web/dist"
fi
echo "Built. Next: terraform -chdir=apps/qr/infra plan"
