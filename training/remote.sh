#!/bin/bash
# Run an ara training command on a CUDA machine over SSH, detached (survives the SSH session), then fetch the results.
#   ARA_HOST=user@host training/remote.sh push              copy code, cache/formatted (base weights, prepared data)
#                                                           and output/ without the CoreML exports
#   ARA_HOST=user@host training/remote.sh run cv ara-2      start `ara cv ara-2` there (log: cache/logs/)
#   ARA_HOST=user@host training/remote.sh night ara-3 ara-2 in a row: cv ara-3, final ara-3, eval ara-2 and ara-3,
#                                                           compare them with Oriloq
#   ARA_HOST=user@host training/remote.sh log               follow the log
#   ARA_HOST=user@host training/remote.sh pull              fetch output/ back
# The remote side mirrors this repo's layout under ~/perroquet and needs uv in ~/.local/bin.
set -euo pipefail
: "${ARA_HOST:?set ARA_HOST=user@host}"
cd "$(dirname "$0")/.."
DEST=perroquet
sync() { rsync -a --exclude .venv --exclude __pycache__ "$@"; }

case "${1:-}" in
  push)
    ssh "$ARA_HOST" "mkdir -p $DEST/cache/formatted $DEST/output"
    sync training/pyproject.toml training/uv.lock training/ara "$ARA_HOST:$DEST/training/"
    sync cache/formatted/ "$ARA_HOST:$DEST/cache/formatted/" --exclude splice-todo.json
    sync output/ "$ARA_HOST:$DEST/output/" --exclude coreml
    ;;
  run)
    shift
    ssh "$ARA_HOST" "cd $DEST/training && mkdir -p ../cache/logs && \
      (nohup setsid env PATH=\$HOME/.local/bin:\$PATH uv run ara $* > ../cache/logs/remote.log 2>&1 < /dev/null &)"
    echo "started: ara $*"
    ;;
  night)
    new=${2:?new model name} prev=${3:?previous model name}
    ssh "$ARA_HOST" "cd $DEST/training && mkdir -p ../cache/logs && \
      (nohup setsid env PATH=\$HOME/.local/bin:\$PATH bash -c 'set -e; uv run ara cv $new; \
      uv run ara final $new; uv run ara eval $prev; uv run ara eval $new; \
      uv run ara compare $new $prev-final $new-final' > ../cache/logs/remote.log 2>&1 < /dev/null &)"
    echo "started: cv $new, final $new, eval $prev and $new, compare"
    ;;
  log) ssh "$ARA_HOST" "tail -f $DEST/cache/logs/remote.log" ;;
  pull) sync "$ARA_HOST:$DEST/output/" output/ ;;
  *) sed -n 2,10p "$0"; exit 1 ;;
esac
