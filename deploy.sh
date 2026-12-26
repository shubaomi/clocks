#!/usr/bin/env bash

set -euo pipefail

# Use the original command and arguments; nested acceptance runs share the same transaction.
hr_ops="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/./ops" && pwd -P)"
if [[ "${1:-}" == --build-only ]]; then
  shift
  exec python3 -IB "$hr_ops/build_only.py" "$@"
fi
if [[ "${PROD_DIR:-/data/prod/clocks}" == /data/prod/clocks && -z "${HR_RELEASE_ID:-}" ]]; then
  exec python3 -IB "$hr_ops/recovery.py" run "${BASH_SOURCE[0]}" "$@"
fi


PROJECT_DIR="${PROJECT_DIR:-$PWD}"
SOURCE_DIR="${SOURCE_DIR:-$PROJECT_DIR/dist}"
PROD_DIR="${PROD_DIR:-/data/prod/clocks}"

if [[ ! -f "$PROJECT_DIR/package.json" ]]; then
  echo "Run this script from the clocks project directory." >&2
  exit 1
fi

command -v npm >/dev/null 2>&1 || {
  echo "npm is required to build the static site." >&2
  exit 1
}

# Only the canonical production tree may register or retire builds.
release_ticket=
if [[ "$PROD_DIR" == "/data/prod"/clocks ]]; then
  release_guard="$PROJECT_DIR/ops/release_guard.py"
  exec 7<"$(dirname "$release_guard")"
  flock -n 7 || { echo "Deployment guard busy" >&2; exit 1; }
  release_ticket="$(python3 -I "$release_guard" begin main)" || exit 1
  [[ -n "$release_ticket" ]] || exit 1
fi

echo "[1/3] Building static site"
cd "$PROJECT_DIR"
npm ci
npm run check

if [[ ! -f "$SOURCE_DIR/index.html" ]]; then
  echo "Build output not found: $SOURCE_DIR/index.html" >&2
  exit 1
fi

echo "[2/3] Preparing $PROD_DIR"
install -d -m 0755 "$PROD_DIR"

echo "[3/3] Installing generated files"
if [[ -n "${HR_RELEASE_ID:-}" ]]; then python3 -IB "$hr_ops/recovery.py" arm; fi
cp -a "$SOURCE_DIR/." "$PROD_DIR/"

if cmp -s "$SOURCE_DIR/index.html" "$PROD_DIR/index.html"; then
  if [[ -n "$release_ticket" ]]; then
    python3 -I "$release_guard" finish "$release_ticket" "$PROD_DIR" || exit $?
  fi
else
  echo "Installed HTML mismatch" >&2
  exit 1
fi
echo "Deployment complete: $PROD_DIR"
echo "Nginx was not modified, tested, restarted, or reloaded."
