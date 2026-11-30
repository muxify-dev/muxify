#!/bin/sh
# Muxify Extension for Codex: answers a command Approval from a Chat View.
#
# Codex runs this hook for PermissionRequest only and passes the event as JSON
# on stdin. The script hands that payload to `muxify agent approval`, which
# shows the Approval in the Chat View of the conversation's Pane, waits for an
# answer, and prints the hook's JSON decision (docs/adr/0107, docs/adr/0109).
# While it waits, the Codex terminal shows "Running hooks" and no dialog.
#
# When there is no decision to give, the script prints nothing and exits 0, and
# Codex shows its own dialog. That covers: no `muxify` found, no Chat View
# showing the conversation, "Answer here" or "Answer in Terminal", and a failed
# run. Output is printed only after a successful run, so a half-written answer
# never reaches Codex. The script reads no tmux variable: a Codex hook can run
# in the Codex daemon, whose Pane is another one, so `muxify` finds the Pane
# from the conversation.

# Seconds Codex waits for this hook. The installer reads this line and writes it
# as the hook timeout. After it, Codex ends the hook and shows its dialog.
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

decision=$("$muxify" agent approval --agent codex --timeout "$timeout" 2>/dev/null) || exit 0
printf '%s' "$decision"
exit 0
