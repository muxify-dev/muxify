#!/bin/sh
# Installs or updates the Muxify Extension of every Agent set up under $HOME.
#
# Muxify ▸ Install Extensions and `muxify extensions install` run this script inside the
# app; the Extension files are found next to it, so the bundled installer
# installs the bundled Extensions. An Agent counts as set up when its config
# directory exists (a Finder-launched app can't rely on PATH to find the
# Agents' binaries). Codex also needs the `codex` CLI on PATH: the ChatGPT app
# makes ~/.codex too, and the install runs the CLI. Running it again updates
# the Extensions and adds nothing twice.
#
# Prints exactly one line per Agent:
#   <agent>: installed | updated | not found | failed (<reason>)
# followed, for Codex once installed or updated, by indented reminder lines;
# the line about trust shows only when a Codex hook was added or changed;
# exits non-zero when any Agent failed.
#
# With --check the script is a dry run: it writes nothing, and runs the same
# steps to compare what an install would write with what is on disk. It prints
# exactly one line per Agent:
#   <agent>: current | outdated (<part>, <part>...) | not installed | not found | failed (<reason>)
# "not installed" is an Agent whose config directory has no Muxify part at all.
# Codex's conversation title setting is not checked.
# It exits 0 when no Agent is outdated or failed, 3 when one is outdated and
# none failed, 1 when one failed.

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd) || exit 1
failed=0
check=0
outdated_any=0
# The state of the Agent being checked: whether any Muxify part is on disk, and
# the parts that differ from the bundled copy.
present=0
outdated_parts=

case ${1:-} in
--check) check=1 ;;
"") ;;
*)
	echo "usage: install.sh [--check]" >&2
	exit 2
	;;
esac
# What a failed step of an Agent says it could not do.
if [ "$check" = 1 ]; then action=read; else action=update; fi

# check_begin: starts the report of one Agent.
check_begin() {
	present=0
	outdated_parts=
}

# check_part <part name> <bundled path> <installed path>
#
# Records that the installed file or directory differs from the bundled one,
# byte for byte, or is missing.
check_part() {
	if [ -e "$3" ] || [ -L "$3" ]; then present=1; fi
	diff -rq "$2" "$3" >/dev/null 2>&1 || note_outdated "$1"
}

note_outdated() {
	outdated_parts=${outdated_parts:+$outdated_parts, }$1
}

# check_report <agent>: prints the one line of the Agent.
check_report() {
	if [ "$present" = 0 ]; then
		echo "$1: not installed"
	elif [ -n "$outdated_parts" ]; then
		echo "$1: outdated ($outdated_parts)"
		outdated_any=1
	else
		echo "$1: current"
	fi
}

# add_hook_entries <file> <entries>
#
# <entries> is a JSON object {"<Event>": <entry>, ...} (an array of entries
# for an event is allowed too), each entry in the hooks-file shape {"matcher"?: "...", "hooks": [{"type": "command",
# "command": "...", ...}]}. Appends each entry to the file's .hooks.<Event>
# list unless that event already has a hook running the identical command; a
# hook that already runs it gets the new entry's "timeout", so a changed timeout
# reaches users who installed before.
# Other entries, their order and every other key are left as they are. When
# something changes, the file is first copied to <file>.bak; when nothing
# changes, neither file is written. A missing or empty file counts as {}.
#
# With --check nothing is written: a merge that would change the file records
# the part named by $3, and a hook of <entries> already in the file marks the
# Agent as installed.
add_hook_entries() {
	hooks_file=$1
	merged=$(
		{ if [ -s "$hooks_file" ]; then cat "$hooks_file"; else echo '{}'; fi; } |
			jq --argjson add "$2" '
				. as $doc
				| def runs($cmd): any((.hooks // [])[]; .command == $cmd);
				def settimeout($cmd; $t):
					map(if has("hooks") then .hooks |= map(if .command == $cmd and $t != null then .timeout = $t else . end) else . end);
				reduce ($add | to_entries[] | .key as $event | (.value | if type == "array" then . else [.] end)[] | {event: $event, entry: .}) as $e (.;
					$e.entry.hooks[0] as $h
					| if any((.hooks[$e.event] // [])[]; runs($h.command))
					then .hooks[$e.event] |= settimeout($h.command; $h.timeout)
					else .hooks[$e.event] = (.hooks[$e.event] // []) + [$e.entry]
					end)
				| if . == $doc then empty else . end'
	) || return 1
	if [ "$check" = 1 ]; then
		[ -z "$merged" ] || note_outdated "$3"
		found=$(
			{ if [ -s "$hooks_file" ]; then cat "$hooks_file"; else echo '{}'; fi; } |
				jq --argjson add "$2" '
					[$add | to_entries[].value | (if type == "array" then . else [.] end)[] | .hooks[0].command] as $cmds
					| [(.hooks // {})[]? | .[]? | (.hooks // [])[]? | .command]
					| any(. as $c | $cmds | any(. == $c))'
		) || return 1
		if [ "$found" = true ]; then present=1; fi
		return 0
	fi
	[ -n "$merged" ] || return 0
	if [ -e "$hooks_file" ]; then
		cp -p "$hooks_file" "$hooks_file.bak" || return 1
	fi
	printf '%s\n' "$merged" >"$hooks_file"
}

# install_skill <skills directory>
#
# Replaces the muxify skill there with the bundled copy, so files dropped from
# the skill don't linger. The skill teaches the Agent the `muxify` commands.
# muxify-browser is its old name; removing it keeps two skills from answering
# the same task.
install_skill() {
	if [ "$check" = 1 ]; then
		check_part "muxify skill" "$here/skills/muxify" "$1/muxify"
		return 0
	fi
	mkdir -p "$1" &&
		rm -rf "$1/muxify-browser" "$1/muxify" &&
		cp -R "$here/skills/muxify" "$1/muxify"
}

# Claude Code: one status hook script for every event and one approval hook
# script for PermissionRequest, registered in settings.json, and the muxify
# skill.
install_claude() {
	claude_dir=$HOME/.claude
	if [ ! -d "$claude_dir" ]; then
		echo "claude: not found"
		return 0
	fi
	if ! command -v jq >/dev/null 2>&1; then
		echo "claude: failed (jq not found)"
		return 1
	fi

	claude_script=$claude_dir/hooks/muxify-status.sh
	# $HOME stays literal: Claude Code expands it when it runs the hook.
	claude_command='sh "$HOME/.claude/hooks/muxify-status.sh"'
	# Synchronous (no "async") so events stay in order.
	claude_entries=$(jq -n --arg cmd "$claude_command" '
		reduce ("SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest",
			"PermissionDenied", "PostToolUse", "SubagentStop", "Elicitation", "ElicitationResult",
			"Stop", "StopFailure", "Interrupt", "SessionEnd") as $event ({};
			.[$event] =
				(if $event == "PreToolUse" then {matcher: "AskUserQuestion|ExitPlanMode"} else {} end)
				+ {hooks: [{type: "command", command: $cmd, timeout: 5}]})')

	approval_script=$claude_dir/hooks/muxify-approval.sh
	approval_command='sh "$HOME/.claude/hooks/muxify-approval.sh"'
	# The approval script's timeout= line is the one source of its hook timeout.
	approval_timeout=$(sed -n 's/^timeout=\([0-9][0-9]*\)$/\1/p' "$here/claude/muxify-approval.sh")
	if [ -z "$approval_timeout" ]; then
		echo "claude: failed (no timeout in the approval hook script)"
		return 1
	fi
	# PermissionRequest already has the status entry, so its value becomes a list.
	claude_entries=$(printf '%s' "$claude_entries" | jq --arg cmd "$approval_command" --argjson timeout "$approval_timeout" '
		.PermissionRequest = [.PermissionRequest, {hooks: [{type: "command", command: $cmd, timeout: $timeout}]}]')

	if [ "$check" = 1 ]; then
		check_begin
		check_part "status hook" "$here/claude/muxify-status.sh" "$claude_script"
		check_part "approval hook" "$here/claude/muxify-approval.sh" "$approval_script"
	else
		if [ -e "$claude_script" ]; then result=updated; else result=installed; fi
		if ! { mkdir -p "$claude_dir/hooks" &&
			cp "$here/claude/muxify-status.sh" "$claude_script" &&
			chmod 755 "$claude_script" &&
			cp "$here/claude/muxify-approval.sh" "$approval_script" &&
			chmod 755 "$approval_script"; }; then
			echo "claude: failed (could not copy the hook script)"
			return 1
		fi
	fi
	if ! add_hook_entries "$claude_dir/settings.json" "$claude_entries" "settings.json entries"; then
		echo "claude: failed (could not $action settings.json)"
		return 1
	fi
	if ! install_skill "$claude_dir/skills"; then
		echo "claude: failed (could not copy the muxify skill)"
		return 1
	fi
	if [ "$check" = 1 ]; then
		check_report claude
		return 0
	fi
	echo "claude: $result"
}

# Codex CLI: one status hook script for every event and one approval hook
# script for PermissionRequest, registered in hooks.json, and the muxify skill.
install_codex() {
	codex_dir=${CODEX_HOME:-$HOME/.codex}
	# The ChatGPT app makes ~/.codex without the codex CLI, and the install runs
	# the CLI to set the conversation title. Without it Codex is not set up, in
	# the check too, so the check never asks for an install that must fail.
	if [ ! -d "$codex_dir" ] || ! command -v codex >/dev/null 2>&1; then
		echo "codex: not found"
		return 0
	fi
	# The check skips the conversation title, so it needs no python3, unless
	# python3 writes a custom CODEX_HOME into the hook command.
	if [ "$check" = 1 ]; then
		dependencies=jq
		[ -z "${CODEX_HOME:-}" ] || dependencies="jq python3"
	else
		dependencies="jq python3"
	fi
	for dependency in $dependencies; do
		if ! command -v "$dependency" >/dev/null 2>&1; then
			echo "codex: failed ($dependency not found)"
			return 1
		fi
	done
	codex_dir=$(CDPATH= cd -- "$codex_dir" && pwd) || return 1
	if [ "$check" = 0 ] && ! python3 "$here/codex/install-title.py" "$codex_dir"; then
		echo "codex: failed (could not configure the conversation title)"
		return 1
	fi

	codex_script=$codex_dir/muxify-status.sh
	codex_command=$(codex_hook_command muxify-status.sh) || return 1
	# No matcher (every tool), synchronous so events stay in order.
	codex_entries=$(jq -n --arg cmd "$codex_command" '
		reduce ("SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest",
			"PostToolUse", "Stop", "Interrupt", "SessionEnd") as $event ({};
			.[$event] = {hooks: [{type: "command", command: $cmd, timeout: 5}]})')

	approval_script=$codex_dir/muxify-approval.sh
	approval_command=$(codex_hook_command muxify-approval.sh) || return 1
	# The approval script's timeout= line is the one source of its hook timeout.
	approval_timeout=$(sed -n 's/^timeout=\([0-9][0-9]*\)$/\1/p' "$here/codex/muxify-approval.sh")
	if [ -z "$approval_timeout" ]; then
		echo "codex: failed (no timeout in the approval hook script)"
		return 1
	fi
	# PermissionRequest already has the status entry, so its value becomes a list.
	codex_entries=$(printf '%s' "$codex_entries" | jq --arg cmd "$approval_command" --argjson timeout "$approval_timeout" '
		.PermissionRequest = [.PermissionRequest, {hooks: [{type: "command", command: $cmd, timeout: $timeout}]}]')

	if [ "$check" = 1 ]; then
		check_begin
		check_part "status hook" "$here/codex/muxify-status.sh" "$codex_script"
		check_part "approval hook" "$here/codex/muxify-approval.sh" "$approval_script"
		if ! add_hook_entries "$codex_dir/hooks.json" "$codex_entries" "hooks.json entries"; then
			echo "codex: failed (could not read hooks.json)"
			return 1
		fi
		if ! install_skill "$codex_dir/skills"; then
			echo "codex: failed (could not read the muxify skill)"
			return 1
		fi
		check_report codex
		return 0
	fi
	if [ -e "$codex_script" ] || [ -L "$codex_script" ]; then result=updated; else result=installed; fi
	# Codex runs a new or changed hook only after the user trusts it in /hooks,
	# so the installer says so when it adds or changes one: a hook entry, or a
	# script that a hook runs.
	changed=0
	for name in muxify-status.sh muxify-approval.sh; do
		cmp -s "$here/codex/$name" "$codex_dir/$name" || changed=1
	done
	hooks_before=$(cat "$codex_dir/hooks.json" 2>/dev/null)
	# Remove first, so a symlink in its place is replaced, not written through.
	if ! { rm -f "$codex_script" "$approval_script" &&
		cp "$here/codex/muxify-status.sh" "$codex_script" &&
		chmod 755 "$codex_script" &&
		cp "$here/codex/muxify-approval.sh" "$approval_script" &&
		chmod 755 "$approval_script"; }; then
		echo "codex: failed (could not copy the hook script)"
		return 1
	fi
	if ! add_hook_entries "$codex_dir/hooks.json" "$codex_entries" "hooks.json entries"; then
		echo "codex: failed (could not update hooks.json)"
		return 1
	fi
	[ "$(cat "$codex_dir/hooks.json" 2>/dev/null)" = "$hooks_before" ] || changed=1
	if ! install_skill "$codex_dir/skills"; then
		echo "codex: failed (could not copy the muxify skill)"
		return 1
	fi
	echo "codex: $result"
	if [ "$changed" = 1 ]; then
		echo "  Trust the new or changed hooks: run /hooks in Codex and approve them."
	fi
	echo "  Restart running Codex TUIs to load the conversation title. Default daemon mode is supported."
}

# OpenCode 2: a TUI plugin directory, which OpenCode discovers in its plugins
# folder by itself, so no config file is edited.
install_opencode() {
	opencode_dir=$HOME/.config/opencode
	if [ ! -d "$opencode_dir" ]; then
		echo "opencode: not found"
		return 0
	fi

	opencode_plugin=$opencode_dir/plugins/muxify-status
	if [ "$check" = 1 ]; then
		check_begin
		check_part "plugin" "$here/opencode/muxify-status" "$opencode_plugin"
		check_report opencode
		return 0
	fi
	if [ -e "$opencode_plugin" ] || [ -L "$opencode_plugin" ]; then result=updated; else result=installed; fi
	# Replace the whole directory, so files dropped from the plugin don't linger.
	if ! { mkdir -p "$opencode_dir/plugins" &&
		rm -rf "$opencode_plugin" &&
		cp -R "$here/opencode/muxify-status" "$opencode_plugin"; }; then
		echo "opencode: failed (could not copy the plugin)"
		return 1
	fi
	echo "opencode: $result"
}

# Pi: a single TypeScript file, which Pi loads from its extensions folder by
# itself, so no config file is edited.
install_pi() {
	pi_dir=$HOME/.pi/agent
	if [ ! -d "$pi_dir" ]; then
		echo "pi: not found"
		return 0
	fi

	pi_extension=$pi_dir/extensions/muxify-status.ts
	if [ "$check" = 1 ]; then
		check_begin
		check_part "extension" "$here/pi/muxify-status.ts" "$pi_extension"
		check_report pi
		return 0
	fi
	if [ -e "$pi_extension" ] || [ -L "$pi_extension" ]; then result=updated; else result=installed; fi
	# Remove first, so a symlink in its place is replaced, not written through.
	if ! { mkdir -p "$pi_dir/extensions" &&
		rm -f "$pi_extension" &&
		cp "$here/pi/muxify-status.ts" "$pi_extension"; }; then
		echo "pi: failed (could not copy the extension)"
		return 1
	fi
	echo "pi: $result"
}

# codex_hook_command <script name>
#
# The hook command that runs the script in the Codex folder. Codex runs hook
# commands through the user's login shell (fish here), so the command is a
# plain line every shell reads the same way; that shell expands $HOME. With
# CODEX_HOME set, the command names the script's whole path, quoted.
codex_hook_command() {
	if [ -z "${CODEX_HOME:-}" ]; then
		printf 'sh "$HOME/.codex/%s"\n' "$1"
		return 0
	fi
	python3 - "$codex_dir/$1" <<'PY'
import re
import sys
print('sh "' + re.sub(r'([\\$`\"])', r'\\\1', sys.argv[1]) + '"')
PY
}

for agent in claude codex opencode pi; do
	"install_$agent" || failed=1
done
[ "$failed" = 0 ] || exit 1
[ "$outdated_any" = 0 ] || exit 3
exit 0
