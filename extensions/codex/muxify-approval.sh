#!/bin/sh
# Muxify Extension for Codex: answers a command Approval from a Chat View.
#
# Codex runs this hook for PermissionRequest only and passes the event as JSON
# on stdin. The script hands that payload to `muxify agent approval`, which
# shows the Approval in the Chat View of the conversation's Pane, waits for an
# answer, and prints the hook's JSON decision (docs/adr/0110, docs/adr/0112).
# While it waits, the Codex terminal shows "Running hooks" and no dialog.
#
# When there is no decision to give, the script prints nothing and exits 0, and
# Codex shows its own dialog. That covers: no `muxify` found, no `muxify` new
# enough for Codex, no Chat View showing the conversation, "Answer here" or
# "Answer in Terminal", and a failed run. Output is printed only after a
# successful run, so a half-written answer never reaches Codex. The script reads
# no tmux variable: a Codex hook can run in the Codex daemon, whose Pane is
# another one, so `muxify` finds the Pane from the conversation.

# Seconds Codex waits for this hook. The installer reads this line and writes it
# as the hook timeout. After it, Codex ends the hook and shows its dialog.
timeout=600

payload=$(cat)

# Under Auto-review Codex asks its own reviewer once this hook gives no decision, so no person must answer
# (docs/adr/0110). The status hook reads the Transcript the same way.
transcript=$(printf '%s' "$payload" | jq -r '.transcript_path | strings' 2>/dev/null)
if [ -f "$transcript" ] && [ "$(LC_ALL=C grep -F '"type":"turn_context"' "$transcript" 2>/dev/null | tail -n 1 |
	jq -r '.payload | .approvals_reviewer == "auto_review" and .approval_policy != "untrusted"' 2>/dev/null)" = true ]; then
	exit 0
fi

# An older muxify takes only `--agent claude`: it refuses codex as a usage
# error, exit 2, before it reads the payload. The next muxify, such as the
# app's own, then gets the payload. Any other result is the answer.
for muxify in "$(command -v muxify 2>/dev/null)" "$HOME/.local/bin/muxify" /Applications/Muxify.app/Contents/Resources/bin/muxify; do
	[ -n "$muxify" ] && [ -x "$muxify" ] || continue
	decision=$(printf '%s\n' "$payload" | "$muxify" agent approval --agent codex --timeout "$timeout" 2>/dev/null)
	code=$?
	[ "$code" -eq 2 ] && continue
	[ "$code" -eq 0 ] && printf '%s' "$decision"
	exit 0
done
exit 0
