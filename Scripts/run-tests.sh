#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p /tmp/engram-mc /tmp/engram-spm
TMPDIR=/tmp CLANG_MODULE_CACHE_PATH=/tmp/engram-mc swift test \
  --disable-sandbox \
  --cache-path /tmp/engram-spm \
  --config-path /tmp/engram-spm \
  --security-path /tmp/engram-spm \
  -Xswiftc -module-cache-path -Xswiftc /tmp/engram-mc "$@"
