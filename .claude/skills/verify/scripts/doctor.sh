#!/bin/sh
# Read-only: tells whether this checkout is ready for a verify run. Exit 1 when it is not.
# It starts no app and no tmux server, and changes no file.
repo=$(cd "$(dirname "$0")/../../../.." && pwd)
status=0

if [ -n "${TMUX:-}${TMUX_PANE:-}" ]; then
  echo "NOT READY  TMUX or TMUX_PANE is set. Prefix each command with: env -u TMUX -u TMUX_PANE"
  status=1
else
  echo "ok         TMUX and TMUX_PANE are not set"
fi

if [ -d "$repo/build/Build/Products/Debug/Muxify.app" ]; then
  echo "ok         Debug app at build/Build/Products/Debug/Muxify.app (make verify builds it again)"
else
  echo "note       no Debug app yet: make verify builds it; python3 -m unittest needs make build first"
fi

runs=$(pgrep -f "scripts.verify.run" | wc -l | tr -d ' ')
if [ "$runs" != 0 ]; then
  echo "BUSY       $runs verify process(es) run now. Wait for them, or the Mac runs two loads:"
  pgrep -fl "scripts.verify.run"
  status=1
else
  echo "ok         no other verify run"
fi

helper=$(ls "$HOME/Library/Application Support/MuxifyVerify/" 2>/dev/null | grep '^ax-wake-' | tail -1)
echo "note       Accessibility helper: ${helper:-none compiled yet}. run.py stops with 'nothing ran:' when it has no permission"

last=$(ls -t "$repo/build/verify/runs" 2>/dev/null | head -1)
echo "note       latest run: ${last:-none}"
(cd "$repo" && python3 -m scripts.verify.gate | sed 's/^/note       /')
exit $status
