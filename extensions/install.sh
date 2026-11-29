#!/bin/sh
# Installs or updates the Muxify Extension of every Agent set up under $HOME.
#
# Muxify ▸ Install Extensions and `muxify extensions install` run this script inside the
# app; the Extension files are found next to it, so the bundled installer
# installs the bundled Extensions. An Agent counts as set up when its config
# directory exists (a Finder-launched app can't rely on PATH to find the
# Agents' binaries). Running it again updates the Extensions and adds nothing
# twice.
#
# Prints exactly one line per Agent:
#   <agent>: installed | updated | not found | failed (<reason>)
# followed, for Codex once installed or updated, by indented reminder lines;
# exits non-zero when any Agent failed.

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd) || exit 1
failed=0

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
			"PostToolUse", "Elicitation", "ElicitationResult", "Stop", "StopFailure",
			"SessionEnd") as $event ({};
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

	if [ -e "$claude_script" ]; then result=updated; else result=installed; fi
	if ! { mkdir -p "$claude_dir/hooks" &&
		cp "$here/claude/muxify-status.sh" "$claude_script" &&
		chmod 755 "$claude_script" &&
		cp "$here/claude/muxify-approval.sh" "$approval_script" &&
		chmod 755 "$approval_script"; }; then
		echo "claude: failed (could not copy the hook script)"
		return 1
	fi
	if ! add_hook_entries "$claude_dir/settings.json" "$claude_entries"; then
		echo "claude: failed (could not update settings.json)"
		return 1
	fi
	if ! install_skill "$claude_dir/skills"; then
		echo "claude: failed (could not copy the muxify skill)"
		return 1
	fi
	echo "claude: $result"
}

# Codex CLI: one hook script for every event, registered in hooks.json, and the
# muxify skill.
install_codex() {
	codex_dir=${CODEX_HOME:-$HOME/.codex}
	if [ ! -d "$codex_dir" ]; then
		echo "codex: not found"
		return 0
	fi
	for dependency in jq python3 codex; do
		if ! command -v "$dependency" >/dev/null 2>&1; then
			echo "codex: failed ($dependency not found)"
			return 1
		fi
	done
	codex_dir=$(CDPATH= cd -- "$codex_dir" && pwd) || return 1
	if ! python3 "$here/codex/install-title.py" "$codex_dir"; then
		echo "codex: failed (could not configure the conversation title)"
		return 1
	fi

	codex_script=$codex_dir/muxify-status.sh
	# Codex runs hook commands through the user's login shell (fish here), so
	# the command is a plain line every shell reads the same way; that shell
	# expands $HOME.
	codex_command='sh "$HOME/.codex/muxify-status.sh"'
	if [ -n "${CODEX_HOME:-}" ]; then
		codex_command=$(python3 - "$codex_script" <<'PY'
import re
import sys
print('sh "' + re.sub(r'([\\$`\"])', r'\\\1', sys.argv[1]) + '"')
PY
		) || return 1
	fi
	# No matcher (every tool), synchronous so events stay in order.
	codex_entries=$(jq -n --arg cmd "$codex_command" '
		reduce ("SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest",
			"PostToolUse", "Stop", "Interrupt", "SessionEnd") as $event ({};
			.[$event] = {hooks: [{type: "command", command: $cmd, timeout: 5}]})')

	if [ -e "$codex_script" ] || [ -L "$codex_script" ]; then result=updated; else result=installed; fi
	# Remove first, so a symlink in its place is replaced, not written through.
	if ! { rm -f "$codex_script" &&
		cp "$here/codex/muxify-status.sh" "$codex_script" &&
		chmod 755 "$codex_script"; }; then
		echo "codex: failed (could not copy the hook script)"
		return 1
	fi
	if ! add_hook_entries "$codex_dir/hooks.json" "$codex_entries"; then
		echo "codex: failed (could not update hooks.json)"
		return 1
	fi
	if ! install_skill "$codex_dir/skills"; then
		echo "codex: failed (could not copy the muxify skill)"
		return 1
	fi
	echo "codex: $result"
	echo "  Trust the new hooks once: run /hooks in Codex and approve them."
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

for agent in claude codex opencode pi; do
	"install_$agent" || failed=1
done
exit "$failed"
