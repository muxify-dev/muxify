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

# A background session has no Pane: Claude Code's daemon runs it, and CLAUDE_JOB_DIR names its job. It reports in a file,
# and Muxify finds the Pane that shows the job (docs/adr/0148). Outside both there is nothing to report on.
job=
if [ -z "${TMUX_PANE:-}" ]; then
	job=${CLAUDE_JOB_DIR:-}
	job=${job##*/}
	case $job in
	'' | *[!0-9a-f]*) exit 0 ;;
	esac
fi

# Read the payload with one jq, the hook's main cost. Payloads carrying an agent_id come from
# subagents and yield an empty event, so only the main conversation drives the Status.
payload=$(cat)
fields=$(printf '%s' "$payload" | jq -r '
	(if (.agent_id // "") != "" then "" else (.hook_event_name // "") end),
	(.session_id // ""),
	(.transcript_path // ""),
	(.source // .reason // "")' 2>/dev/null) || exit 0
{
	IFS= read -r event
	IFS= read -r conversation
	IFS= read -r transcript
	IFS= read -r why
} <<EOF
$fields
EOF
pane=${TMUX_PANE:-}
launcher=${MUXIFY_AGENT_LAUNCHER:-}

# Writes the job's report with the Status $1, or without one. A reader never sees half a report. The folder is in the
# account's home, where Muxify looks, whatever XDG_STATE_HOME the daemon has.
reports=$HOME/.local/state/muxify/claude
report_job() {
	umask 077
	mkdir -p "$reports" 2>/dev/null || return
	temporary=$(mktemp "$reports/.report.XXXXXXXX" 2>/dev/null) || return
	jq -nc --arg job "$job" --arg conversation "$conversation" --arg transcript "$transcript" --arg launcher "$launcher" --arg status "$1" '
		{version: 1, job: $job, conversation: $conversation, status: (if $status == "" then null else $status end),
			transcript: $transcript, launcher: $launcher}' >"$temporary" 2>/dev/null &&
		mv -f "$temporary" "$reports/$job.json" 2>/dev/null || rm -f "$temporary" 2>/dev/null
}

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

# The Window follows the conversation's title, as `/rename` or Claude Code sets it (docs/adr/0146). tmux renames the
# Window itself: by the active Pane's title without Claude Code's glyph, or by the Pane's command when that Pane shows
# no Claude Code or no title. A name that somebody gave stays, because tmux then turned automatic-rename off for the
# Window. Reopen turns it off too, so it comes back on for a name that Reopen marked, and for a version or a shell.
shell='^-?(ba|da|fi|k|z)?sh$'
titled="#{==:#{@muxify_agent}#{m/r:$shell,#{pane_current_command}}#{==:#{pane_title},#{host}},claude00}"
name_format="#{?$titled,#{s/^[✳✢✶✻✽·⠀-⣿] +//:pane_title},#{pane_current_command}}"
frozen="#{||:#{m/r:^[0-9]+\.[0-9]+\.[0-9]+$|$shell,#{window_name}},#{==:#{@muxify_automatic_name},#{window_name}}}"
name_window() {
	tmux set -w -t "$pane" automatic-rename-format "$name_format" \; if -F -t "$pane" "$frozen" "set -wu -t $pane automatic-rename ; set -wqu -t $pane @muxify_automatic_name" >/dev/null 2>&1
}

case $event in
SessionStart)
	if [ -n "$job" ]; then
		# Claude Code keeps a spare session ready, which starts and shows nowhere until someone writes in it.
		[ "$why" = startup ] || report_job ""
		exit 0
	fi
	ours || exit 0
	name_window
	# Name the Agent, but leave the Status alone: no turn has run yet.
	tmux set -p -t "$pane" @muxify_agent claude \; set -p -t "$pane" @muxify_agent_conversation "$conversation" \; set -p -t "$pane" @muxify_agent_transcript "$transcript" \; set -p -t "$pane" @muxify_agent_launcher "$launcher" \; set -p -t "$pane" @muxify_agent_started "$(date +%s)" >/dev/null 2>&1
	exit 0
	;;
SessionEnd)
	if [ -n "$job" ]; then
		# After /clear the job goes on with another conversation, and its SessionStart reports that one.
		[ "$why" = clear ] || rm -f "$reports/$job.json" 2>/dev/null
		exit 0
	fi
	ours || exit 0
	tmux set -p -u -t "$pane" @muxify_agent \; set -p -u -t "$pane" @muxify_agent_status \; set -p -u -t "$pane" @muxify_agent_conversation \; set -p -u -t "$pane" @muxify_agent_transcript \; set -p -u -t "$pane" @muxify_agent_launcher \; set -p -u -t "$pane" @muxify_agent_started \; set -w -u -t "$pane" automatic-rename-format >/dev/null 2>&1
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

if [ -n "$job" ]; then
	report_job "$status"
	exit 0
fi

ours || exit 0

# Also for an Extension installed in the middle of a conversation. Not on every tool call, which would only repeat it.
[ "$event" != UserPromptSubmit ] || name_window

# Name the Agent with every Status, so an Extension installed in the middle of
# a conversation (after its SessionStart) still shows up. The start keeps its first time (-o).
tmux set -p -t "$pane" @muxify_agent claude \; set -p -t "$pane" @muxify_agent_status "$status" \; set -p -t "$pane" @muxify_agent_conversation "$conversation" \; set -p -t "$pane" @muxify_agent_transcript "$transcript" \; set -p -t "$pane" @muxify_agent_launcher "$launcher" \; set -p -oq -t "$pane" @muxify_agent_started "$(date +%s)" >/dev/null 2>&1
exit 0
