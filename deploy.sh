#!/usr/bin/env bash

set -euo pipefail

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
# Source before replacing program files. Keep one private pre-deploy archive.
# A failed attempt leaves pending intact for the next retry.
retention_prepare() {
  local app='clocks' mode=${RELEASE_RETENTION:-apply}
  local -a inputs=(index.html assets favicon.svg) files=()
  local name size free tmp
  ROLLBACK_SLOT=''
  if [[ "$PROD_DIR" != "/data/prod/$app" || "$mode" == off ]]; then
    echo "[retention] disabled or custom production path; skipping"
    return 0
  fi
  [[ "$(realpath -e "$PROD_DIR")" == "$PROD_DIR" ]] || return 1
  exec 8<"$PROD_DIR"
  flock -n 8 || { echo "Cannot acquire deployment lock" >&2; return 1; }
  local slot="/var/lib/hongrun-runtime-v1/$app"
  [[ "$(realpath -m "$slot")" == "$slot" ]] || return 1
  if [[ "$mode" == dry-run ]]; then
    echo "[retention] would snapshot ${inputs[*]} into $slot"
    return 0
  fi
  [[ "$mode" == apply ]] || return 1
  for name in /var/lib/hongrun-runtime-v1 "$slot"; do
    if [[ ! -e "$name" ]]; then mkdir -m 700 -- "$name"; fi
    [[ -d "$name" && ! -L "$name" && "$(stat -c '%u:%a' "$name")" == "$EUID:700" ]] || return 1
  done
  for name in "$slot/previous.tar.gz" "$slot/pending.tar.gz"; do
    [[ ! -L "$name" && ( ! -e "$name" || -f "$name" ) ]] || return 1
  done
  if [[ -f "$slot/pending.tar.gz" ]]; then
    tar -tzf "$slot/pending.tar.gz" >/dev/null
    echo "[retention] keeping pending recovery snapshot from interrupted deploy"
    ROLLBACK_SLOT="$slot"
    return 0
  fi
  if [[ ! -e "$PROD_DIR/${inputs[0]}" ]]; then
    echo "[retention] no previous build to capture"
    return 0
  fi
  # Only back up previously generated detail pages, not the web root.
  for name in "$PROD_DIR"/*/index.html; do
    if [[ -f "$name" && ! -L "${name%/*}" ]]; then inputs+=("${name#"$PROD_DIR/"}"); fi
  done
  for name in "${inputs[@]}"; do
    if [[ -e "$PROD_DIR/$name" ]]; then files+=("$name"); fi
  done
  # Reserve at least 1 GiB besides the estimated uncompressed archive.
  size="$(cd "$PROD_DIR" && du -scB1 --apparent-size -- "${files[@]}" | tail -1 | cut -f1)"
  free="$(df -B1 --output=avail "$slot" | tail -1)"
  if (( free < 1073741824 + size * 2 )); then
    echo "[retention] insufficient room for rollback; stopping before replacement" >&2
    return 1
  fi
  tmp="$(mktemp "$slot/.snapshot.XXXXXXXX")"
  if ! tar --one-file-system --exclude='.env*' --exclude='.next/cache' \
      --exclude='public/audio' --exclude='uploads' --exclude='*.sqlite*' --exclude='*.db' \
      --exclude='logs' --exclude='backups' --exclude='*.log' \
      -czf "$tmp" -C "$PROD_DIR" -- "${files[@]}" || ! tar -tzf "$tmp" >/dev/null; then
    rm -f -- "$tmp"
    echo "[retention] cannot verify rollback archive; stopping before replacement" >&2
    return 1
  fi
  mv -T -- "$tmp" "$slot/pending.tar.gz"
  ROLLBACK_SLOT="$slot"
  echo "[retention] rollback staged: $slot/pending.tar.gz"
}

retention_accept() {
  [[ -n "$ROLLBACK_SLOT" ]] || return 0
  if [[ "$(realpath -e "$ROLLBACK_SLOT")" == "$ROLLBACK_SLOT" &&
        ! -L "$ROLLBACK_SLOT/pending.tar.gz" && -f "$ROLLBACK_SLOT/pending.tar.gz" ]] &&
      mv -T -- "$ROLLBACK_SLOT/pending.tar.gz" "$ROLLBACK_SLOT/previous.tar.gz"; then
    echo "[retention] rollback: $ROLLBACK_SLOT/previous.tar.gz"
  else
    echo "[retention] cannot rotate snapshot; inspect $ROLLBACK_SLOT" >&2
  fi
}
retention_prepare
cp -a "$SOURCE_DIR/." "$PROD_DIR/"

if cmp -s "$SOURCE_DIR/index.html" "$PROD_DIR/index.html"; then
  if [[ -n "$release_ticket" ]]; then
    python3 -I "$release_guard" finish "$release_ticket" "$PROD_DIR" || exit $?
  fi
  retention_accept
else
  echo "Installed HTML mismatch" >&2
  exit 1
fi
echo "Deployment complete: $PROD_DIR"
echo "Nginx was not modified, tested, restarted, or reloaded."
