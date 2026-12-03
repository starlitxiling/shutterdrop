#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APK_PATH="${1:-app/build/app/outputs/flutter-apk/app-release.apk}"
MAX_APK_MB="${MAX_APK_MB:-15}"

if [[ ! -f "$APK_PATH" ]]; then
  echo "ERROR: APK not found: $APK_PATH" >&2
  exit 1
fi

if stat -f%z "$APK_PATH" >/dev/null 2>&1; then
  APK_BYTES="$(stat -f%z "$APK_PATH")"
else
  APK_BYTES="$(stat -c%s "$APK_PATH")"
fi

MAX_BYTES=$((MAX_APK_MB * 1024 * 1024))
APK_MIB="$(awk "BEGIN { printf \"%.2f\", $APK_BYTES / (1024 * 1024) }")"

echo "==> Auditing APK: $APK_PATH (${APK_MIB} MiB / ${APK_BYTES} B, limit ${MAX_APK_MB} MiB)"
if (( APK_BYTES > MAX_BYTES )); then
  echo "ERROR: APK size ${APK_MIB} MiB exceeds ${MAX_APK_MB} MiB budget!" >&2
  exit 1
fi

UNZIP_OUT="$(unzip -v "$APK_PATH")"
for entry in "classes.dex" "lib/arm64-v8a/libapp.so" "lib/arm64-v8a/libflutter.so"; do
  LINE="$(echo "$UNZIP_OUT" | grep -F "$entry" || true)"
  if [[ -z "$LINE" ]]; then
    echo "ERROR: Missing expected APK entry: $entry" >&2
    exit 1
  fi
  if ! echo "$LINE" | grep -q "Defl:N"; then
    echo "ERROR: APK entry is not deflated (Defl:N): $LINE" >&2
    exit 1
  fi
  echo "  OK compressed: $LINE"
done

TMP_DIR="$(mktemp -d "$ROOT_DIR/.audit_apk_tmp.XXXXXX")"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

echo "==> Extracting ARM64 native libraries from $APK_PATH..."
unzip -q -o "$APK_PATH" "lib/arm64-v8a/libflutter.so" "lib/arm64-v8a/libapp.so" -d "$TMP_DIR"

FLUTTER_SO="$TMP_DIR/lib/arm64-v8a/libflutter.so"
APP_SO="$TMP_DIR/lib/arm64-v8a/libapp.so"
if [[ ! -f "$FLUTTER_SO" || ! -f "$APP_SO" ]]; then
  echo "ERROR: Failed to extract libflutter.so / libapp.so from $APK_PATH" >&2
  exit 1
fi

echo "==> Auditing stripped ARM64 ELF sections & dynamic symbols from extracted APK libs..."
if command -v readelf >/dev/null 2>&1 && readelf -S "$FLUTTER_SO" >/dev/null 2>&1; then
  if readelf -S "$FLUTTER_SO" | grep -q "\.debug_"; then
    echo "ERROR: libflutter.so still contains .debug_* sections!" >&2
    exit 1
  fi
  readelf --dyn-syms "$FLUTTER_SO" | grep -q "JNI_OnLoad" || {
    echo "ERROR: libflutter.so missing JNI_OnLoad in .dynsym!" >&2
    exit 1
  }
  readelf --dyn-syms "$APP_SO" | grep -q "_kDartVmSnapshotData" || {
    echo "ERROR: libapp.so missing _kDartVmSnapshotData in .dynsym!" >&2
    exit 1
  }
  echo "  OK ELF: zero .debug_* sections in libflutter.so; .dynsym intact (JNI_OnLoad, _kDartVmSnapshotData)"
else
  TMP_BASENAME="$(basename "$TMP_DIR")"
  ELF_CMD='
    set -e
    FLUTTER_SO="/workspace/'"$TMP_BASENAME"'/lib/arm64-v8a/libflutter.so"
    APP_SO="/workspace/'"$TMP_BASENAME"'/lib/arm64-v8a/libapp.so"
    if readelf -S "$FLUTTER_SO" | grep -q "\.debug_"; then
      echo "ERROR: libflutter.so still contains .debug_* sections!" >&2
      exit 1
    fi
    readelf --dyn-syms "$FLUTTER_SO" | grep -q "JNI_OnLoad" || {
      echo "ERROR: libflutter.so missing JNI_OnLoad in .dynsym!" >&2
      exit 1
    }
    readelf --dyn-syms "$APP_SO" | grep -q "_kDartVmSnapshotData" || {
      echo "ERROR: libapp.so missing _kDartVmSnapshotData in .dynsym!" >&2
      exit 1
    }
    echo "  OK ELF: zero .debug_* sections in libflutter.so; .dynsym intact (JNI_OnLoad, _kDartVmSnapshotData)"
  '
  docker compose -f docker-compose.yml run --rm dev sh -lc "$ELF_CMD"
fi

echo "==> APK audit PASSED (${APK_MIB} MiB)"
