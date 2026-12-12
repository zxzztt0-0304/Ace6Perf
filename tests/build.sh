#!/bin/bash
# Build the flashable zip into <outdir> (default: build). The zip root is the
# module root, exactly as KernelSU expects.
set -euo pipefail
cd "$(dirname "$0")/.."
out="${1:-build}"; mkdir -p "$out"
ver="$(grep -m1 '^version=' module.prop | cut -d= -f2)"      # v2.5-ace6
name="Ace6Perf-${ver%-ace6}.zip"
rm -f "$out/$name"
chmod 0755 ./*.sh script/*.sh bin/uperf
zip -qr -X "$out/$name" . -x '.git/*' '.github/*' 'tests/*' 'build/*' '*.zip' '.gitignore' 'update.json'
echo "built $out/$name"; unzip -l "$out/$name" | tail -1
