#!/bin/sh
# Muxify Extension for Claude Code.
#
# Reports this Agent and its Status on its own tmux Pane through the pane
# options @muxify_agent, @muxify_agent_status, @muxify_agent_conversation and
# @muxify_agent_transcript (docs/adr/0004), and @muxify_agent_launcher: the
# wrapper named in MUXIFY_AGENT_LAUNCHER, which Reopen resumes through.
# Claude Code runs this one script for every hook event it is registered for and passes the
# event as JSON on stdin. The script never prints anything (stdout of some hooks
# becomes model context) and always exits 0 (a failing Stop hook would keep the
# turn going), whatever tmux or jq do.
#
# Known gap: Claude Code fires no hook when a turn is interrupted with Esc or a
# permission prompt is denied, so the Status keeps its last value until the
# next event.

# Outside tmux there is no Pane to report on.
[ -n "${TMUX_PANE:-}" ] || exit 0

# Read the payload with one jq, the hook's main cost. Payloads carrying an agent_id come from
# subagents and yield an empty event, so only the main conversation drives the Status.
payload=$(cat)
fields=$(printf '%s' "$payload" | jq -r '
	(if (.agent_id // "") != "" then "" else (.hook_event_name // "") end),
	(.session_id // ""),
	(.transcript_path // "")' 2>/dev/null) || exit 0
{
	IFS= read -r event
	IFS= read -r conversation
	IFS= read -r transcript
} <<EOF
$fields
EOF
pane=$TMUX_PANE
launcher=${MUXIFY_AGENT_LAUNCHER:-}

# Writes only to the tmux server that started this Agent. $TMUX is
# "socket,server pid,session". A new server can take the socket path while the
# old server still runs this Agent, and there $TMUX_PANE is another Agent's
# Pane. Without a pid in $TMUX there is nothing to compare, so the write goes on.
case ${TMUX:-} in
*,*,*) server=${TMUX%,*} server=${server##*,} ;;
*) server= ;;
esac
ours() {
	[ -z "$server" ] || [ "$(tmux display -p -t "$pane" '#{pid}' 2>/dev/null)" = "$server" ]
}

case $event in
SessionStart)
	ours || exit 0
	# Name the Agent, but leave the Status alone: no turn has run yet.
	tmux set -p -t "$pane" @muxify_agent claude \; set -p -t "$pane" @muxify_agent_conversation "$conversation" \; set -p -t "$pane" @muxify_agent_transcript "$transcript" \; set -p -t "$pane" @muxify_agent_launcher "$launcher" >/dev/null 2>&1
	exit 0
	;;
SessionEnd)
	ours || exit 0
	tmux set -p -u -t "$pane" @muxify_agent \; set -p -u -t "$pane" @muxify_agent_status \; set -p -u -t "$pane" @muxify_agent_conversation \; set -p -u -t "$pane" @muxify_agent_transcript \; set -p -u -t "$pane" @muxify_agent_launcher >/dev/null 2>&1
	exit 0
	;;
UserPromptSubmit | PostToolUse | ElicitationResult)
	status=working
	;;
PermissionRequest | Elicitation | PreToolUse)
	# PreToolUse is registered only for AskUserQuestion|ExitPlanMode.
	status=blocked
	;;
Stop)
	status=done
	;;
StopFailure)
	status=failed
	;;
*)
	exit 0
	;;
esac

ours || exit 0

# Name the Agent with every Status, so an Extension installed in the middle of
# a conversation (after its SessionStart) still shows up.
tmux set -p -t "$pane" @muxify_agent claude \; set -p -t "$pane" @muxify_agent_status "$status" \; set -p -t "$pane" @muxify_agent_conversation "$conversation" \; set -p -t "$pane" @muxify_agent_transcript "$transcript" \; set -p -t "$pane" @muxify_agent_launcher "$launcher" >/dev/null 2>&1
exit 0
