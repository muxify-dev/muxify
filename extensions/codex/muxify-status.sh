#!/bin/sh
# Codex's daemon has no reliable Pane environment. Muxify joins these reports
# to the conversation identifier emitted by each TUI in its terminal title.

umask 077
payload=$(cat)
# The conversation, and the Transcript of a request that asks for an Approval. A
# sub-agent's payload has the conversation of its main Agent and its own Transcript.
fields=$(printf '%s' "$payload" | jq -sre '
	select(length == 1) | .[0]
	| select(type == "object")
	| select(.session_id | type == "string")
	| select(.session_id | length == 36)
	| select(.session_id | test("^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$"))
	| (.session_id | ascii_downcase),
		(if .hook_event_name == "PermissionRequest" and (.transcript_path | type) == "string" then .transcript_path else "" end)
' 2>/dev/null) || exit 0
{
	IFS= read -r conversation
	IFS= read -r asked
} <<EOF
$fields
EOF

# Under Auto-review Codex asks its own reviewer, so no person must answer. The payload does not say so, but the last
# turn context of the Transcript does. A policy of `untrusted` still asks the person.
review=false
if [ -f "$asked" ]; then
	review=$(LC_ALL=C grep -F '"type":"turn_context"' "$asked" 2>/dev/null | tail -n 1 |
		jq -r '.payload | .approvals_reviewer == "auto_review" and .approval_policy != "untrusted"' 2>/dev/null)
	[ "$review" = true ] || review=false
fi

# The daemon and Muxify can have different XDG_STATE_HOME values. Both use
# the account home so they always reach the same conversation reports.
reports=$HOME/.local/state/muxify/codex
report=$reports/$conversation.json

# `askers` are the sub-agents that wait for a person's answer, and `own` is the main conversation's Status under their
# `blocked`. `at` is the time of this event, and `event` is the one that set the Status, not each one that repeated it.
record=$(printf '%s' "$payload" | jq -ce --arg conversation "$conversation" --argjson review "$review" --arg last "$(cat "$report" 2>/dev/null)" '
	(($last | fromjson? | objects) // {}) as $last
	| ($last.askers // []) as $askers
	| (.agent_id // "") as $agent
	| .hook_event_name as $event
	| (.tool_name // "") as $tool
	| ($event == "PreToolUse" or $event == "PostToolUse") as $usesTool
	| (if $agent != "" then
			if $event == "PermissionRequest" and ($review | not) then
				$last + {status: "blocked", askers: ($askers - [$agent] + [$agent]), own: (if $askers == [] then $last.status // "working" else $last.own end)}
			elif $usesTool and ($askers | index([$agent])) then
				($askers - [$agent]) as $left
				| if $left == [] then ($last | del(.askers, .own)) + {status: $last.own} else $last + {askers: $left} end
			else empty end
		else
			(if $event == "SessionStart" or $event == "SessionEnd" then null
				elif $event == "PreToolUse" and ($tool == "request_user_input" or $tool == "request_user_input_async") then "blocked"
				elif $event == "PermissionRequest" then (if $review then "working" else "blocked" end)
				elif $event == "UserPromptSubmit" or $usesTool then "working"
				elif $event == "Stop" or $event == "Interrupt" then "done"
				else empty end) as $status
			| (if $status == "working" and $event != "UserPromptSubmit" and $askers != []
				then {status: "blocked", askers: $askers, own: "working"} else {status: $status} end)
				+ (if $status == "working" and $event == "PermissionRequest" then {review: true} else {} end)
				+ (if (.transcript_path | type) == "string" and (.transcript_path | length) > 0 then {transcript: .transcript_path} else {} end)
		end)
	| . + {version: 1, conversation: $conversation, at: now,
		event: (if .status == $last.status then $last.event // $event else $event end)}
' 2>/dev/null) || exit 0

mkdir -p "$reports" 2>/dev/null || exit 0
temporary=$(mktemp "$reports/.report.XXXXXXXX" 2>/dev/null) || exit 0
trap 'rm -f "$temporary" 2>/dev/null' EXIT HUP INT TERM
if printf '%s\n' "$record" >"$temporary" 2>/dev/null; then
	mv -f "$temporary" "$report" 2>/dev/null
fi
exit 0
