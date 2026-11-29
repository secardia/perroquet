#!/bin/bash
# Runs the three encoder precisions one after another, each in a fresh process, under the memory guard,
# with system-wide RAM sampled by sysmem.py. Results go to results/<run>/ (run name = first argument,
# default: timestamp). A precision that fails (e.g. int4 never loads on the ANE) does not stop the others.
# Usage: ./run.sh [run-name] [--limit N]
set -u
cd "$(dirname "$0")"
RUN="${1:-$(date +%Y%m%d-%H%M)}"
LIMIT=()
[ "${2:-}" = "--limit" ] && LIMIT=(--limit "$3")
OUT="results/$RUN"
mkdir -p "$OUT"
(cd runner && swift build -c release) || exit 1
BIN="$PWD/runner/.build/release/precisionbench"
for P in int8 int8-v2 int4; do
  SYSMEM_OUT="$OUT/sysmem.jsonl" python3 sysmem.py "$P" python3 guard.py "$BIN" --precision "$P" --manifest manifest.json --out "$OUT" ${LIMIT[@]+"${LIMIT[@]}"}
  sleep 10
done
echo ALL DONE
