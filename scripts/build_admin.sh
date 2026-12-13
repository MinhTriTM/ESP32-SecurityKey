#!/usr/bin/env bash
# Biên dịch sketch cổng quản trị cho MỘT key cụ thể.
#
# SEC-2026-12-14-360: không còn bin dùng chung/mật khẩu mặc định. Bắt buộc đặt
# mật khẩu riêng cho key này qua biến môi trường, ví dụ:
#   ADMIN_AP_PASS='mat-khau-rieng-cua-key-nay' bash scripts/build_admin.sh
# Bin ra ở .tooling/admin-portal-out/ để nạp cục bộ, KHÔNG đưa vào web nạp
# (bin mang mật khẩu của key này, phát hành là lộ). In QR mật khẩu kèm key.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export ARDUINO_DIRECTORIES_DATA="$ROOT/.tooling/data"
BUILD="$ROOT/.tooling/build-admin"
HEADER="$ROOT/firmware/admin_portal/admin_pass.h"
# SHA-256 của mật khẩu mặc định cũ đã công khai: cấm dùng lại (chỉ lưu băm).
OLD_DEFAULT_SHA256="80d78223b5098747a66621b506b836f8b60e81ec7ec5db2af181d013e84e6d0d"

PASS="${ADMIN_AP_PASS:-}"
if [ "${#PASS}" -lt 12 ]; then
  echo "Thiếu ADMIN_AP_PASS (ít nhất 12 ký tự, riêng cho key này). Dừng lại." >&2
  exit 1
fi
case "$PASS" in
  *[!A-Za-z0-9._!@#%+=:-]*)
    echo "ADMIN_AP_PASS chỉ gồm chữ/số và . _ ! @ # % + = : - để nhúng an toàn." >&2
    exit 1 ;;
esac
GOT_SHA256="$(printf %s "$PASS" | python3 -c 'import hashlib,sys;print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())')"
if [ "$GOT_SHA256" = "$OLD_DEFAULT_SHA256" ]; then
  echo "ADMIN_AP_PASS trùng mật khẩu mặc định cũ đã công khai. Đổi mật khẩu khác." >&2
  exit 1
fi

cleanup() { rm -f "$HEADER"; }
trap cleanup EXIT
printf '#pragma once\n#define ADMIN_AP_PASS "%s"\n' "$PASS" > "$HEADER"
chmod 600 "$HEADER"

"$ROOT/.tooling/arduino-cli/arduino-cli" compile \
  --fqbn 'esp32:esp32:esp32s3:CDCOnBoot=cdc,USBMode=default,FlashMode=dio,PSRAM=opi' \
  --build-path "$BUILD" "$ROOT/firmware/admin_portal"

MERGED="$BUILD/admin_portal.ino.merged.bin"
[ -f "$MERGED" ] || { echo "Thiếu file gộp, dừng lại."; exit 1; }
python3 -c "import sys;d=open('$MERGED','rb').read(4);sys.exit(0 if d[:1]==b'\xe9' else 1)" \
  || { echo "Bin gộp thiếu bootloader (byte đầu không phải 0xE9)."; exit 1; }

OUT="$ROOT/.tooling/admin-portal-out"
mkdir -p "$OUT"
cp "$MERGED" "$OUT/admin_portal.ino.merged.bin"
echo "Xong cổng quản trị cho key này: $OUT/admin_portal.ino.merged.bin"
echo "Bin này mang mật khẩu riêng của key: nạp cục bộ, không phát hành qua web."
