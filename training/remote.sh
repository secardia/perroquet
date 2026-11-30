#!/bin/bash
# Run an ara training command on a CUDA machine over SSH, detached (survives the SSH session), then fetch the results.
#   ARA_HOST=user@host training/remote.sh push              copy code, base weights and prepared data
#   ARA_HOST=user@host training/remote.sh run cv ara-2      start `ara cv ara-2` there (log: build/training/logs/)
#   ARA_HOST=user@host training/remote.sh night ara-2 ara-1 in a row: cv ara-2, eval ara-1 (folds and final),
#                                                           final ara-2, eval ara-2, compare the four with Oriloq
#   ARA_HOST=user@host training/remote.sh log               follow the log
#   ARA_HOST=user@host training/remote.sh pull              fetch build/training/runs back
# The remote side mirrors this repo's layout under ~/perroquet and needs uv in ~/.local/bin.
set -euo pipefail
: "${ARA_HOST:?set ARA_HOST=user@host}"
cd "$(dirname "$0")/.."
DEST=perroquet
sync() { rsync -a --exclude .venv --exclude __pycache__ "$@"; }

case "${1:-}" in
  push)
    ssh "$ARA_HOST" "mkdir -p $DEST/build/training"
    sync training/pyproject.toml training/uv.lock training/ara "$ARA_HOST:$DEST/training/"
    sync build/training/base/oriloq-hf build/training/data "$ARA_HOST:$DEST/build/training/" --exclude splice-todo.json
    ;;
  run)
    shift
    ssh "$ARA_HOST" "cd $DEST/training && mkdir -p ../build/training/logs && \
      (nohup setsid env PATH=\$HOME/.local/bin:\$PATH uv run ara $* > ../build/training/logs/remote.log 2>&1 < /dev/null &)"
    echo "started: ara $*"
    ;;
  night)
    new=${2:?new model name} prev=${3:?previous model name}
    ssh "$ARA_HOST" "cd $DEST/training && mkdir -p ../build/training/logs && \
      (nohup setsid env PATH=\$HOME/.local/bin:\$PATH bash -c 'set -e; uv run ara cv $new; \
      uv run ara eval $prev --cv; uv run ara eval $prev; uv run ara final $new; uv run ara eval $new; \
      uv run ara compare $prev-cv $new $prev-final $new-final' > ../build/training/logs/remote.log 2>&1 < /dev/null &)"
    echo "started: cv $new, eval $prev (folds, final), final $new, eval $new, compare"
    ;;
  log) ssh "$ARA_HOST" "tail -f $DEST/build/training/logs/remote.log" ;;
  pull) sync "$ARA_HOST:$DEST/build/training/runs/" build/training/runs/ ;;
  *) sed -n 2,9p "$0"; exit 1 ;;
esac
