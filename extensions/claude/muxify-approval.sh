#!/bin/sh
# Muxify Extension for Claude Code: answers a tool permission from a Chat View.
#
# Claude Code runs this hook for PermissionRequest only and passes the event as
# JSON on stdin. The script hands that payload to `muxify agent approval`, which
# shows the Approval in the Chat View of the Pane, waits for an answer, and
# prints the hook's JSON decision (docs/adr/0107, docs/adr/0109).
#
# When there is no decision to give, the script prints nothing and exits 0, and
# the terminal dialog keeps the Approval. That covers: no `muxify` found, no
# Chat View showing the Pane, and a failed run. Output is printed only after a
# successful run, so a half-written answer never reaches Claude Code. The script
# does not read TMUX or TMUX_PANE: `muxify` finds the Pane itself.

# Seconds Claude Code waits for this hook. The installer reads this line and
# writes it as the hook timeout. After it, Claude Code ends the hook and the
# terminal dialog still works.
timeout=600

muxify=$(command -v muxify 2>/dev/null)
if [ -z "$muxify" ]; then
	for candidate in "$HOME/.local/bin/muxify" /Applications/Muxify.app/Contents/Resources/bin/muxify; do
		if [ -x "$candidate" ]; then
			muxify=$candidate
			break
		fi
	done
fi
[ -n "$muxify" ] || exit 0

decision=$("$muxify" agent approval --agent claude --timeout "$timeout" 2>/dev/null) || exit 0
printf '%s' "$decision"
exit 0
