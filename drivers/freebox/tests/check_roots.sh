#!/bin/sh
# Checks that src/root_cas.lua holds Free's two root certificates, unaltered: their SHA-256
# fingerprints must be the published ones (docs/protocols/freebox.md).
# Usage (from the driver directory): sh tests/check_roots.sh <scratch dir>
set -eu
d=$1
lua5.3 -e 'package.path = "src/?.lua;" .. package.path; io.write(require("root_cas").PEM)' > "$d/free.pem"
awk -v d="$d" '/BEGIN CERTIFICATE/ { n++ } n { print > (d "/free-" n ".pem") }' "$d/free.pem"
found=$(for c in "$d"/free-*; do openssl x509 -in "$c" -noout -fingerprint -sha256 | cut -d= -f2; done | sort)
expected=$(printf '%s\n' \
  23:CF:B7:26:36:BE:66:5D:BB:F2:FE:3E:05:27:90:47:71:A8:DF:F1:BA:CE:46:1D:8B:D6:9F:34:81:2C:24:44 \
  2B:D8:B5:BE:1A:99:0E:42:AD:1B:D7:9C:30:6E:B5:19:B6:37:EE:24:75:C0:D9:31:F2:57:53:56:10:E9:C3:E7 | sort)
if [ "$found" != "$expected" ]; then
  echo "FAIL root_cas: fingerprints differ:"; echo "$found"
  exit 1
fi
echo "ok root_cas: Free's 2 roots"
