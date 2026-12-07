#!/bin/bash
# Compiles every harness page against the fs_shim of the checkout this runs in.
#   build.sh <out folder> [--wasm] [dart compile flags...]
set -euo pipefail
dart_bin=${DART:-dart}
cd "$(dirname "${BASH_SOURCE[0]}")/../.."          # fs_browser
out=$1; shift
wasm=
if [[ "${1:-}" == --wasm ]]; then wasm=1; shift; fi
for main in tool/harness/main_*.dart; do
  name=$(basename "$main" .dart); name=${name#main_}
  mkdir -p "$out/$name"
  if [[ -n "$wasm" ]]; then
    "$dart_bin" compile wasm -O2 "$@" -o "$out/$name/main.wasm" "$main" >"$out/$name/compile.log" 2>&1 || { cat "$out/$name/compile.log"; exit 1; }
    cp tool/harness/index_wasm.html "$out/$name/index.html"
  else
    "$dart_bin" compile js -O2 "$@" -o "$out/$name/main.dart.js" "$main" >"$out/$name/compile.log" 2>&1 || { cat "$out/$name/compile.log"; exit 1; }
    cp tool/harness/index.html "$out/$name/"
  fi
done
echo "built $out"
