"""The Extensions' Approval hooks as Claude Code and Codex run them, for the suites that hold an Approval: the
payloads they send, and a run of the hook with the payload on stdin. `perf_approval`, `agent_hooks` and
`topics_unread` share them.

No Agent CLI runs: a check runs the checkout's hook itself. The hook finds the Debug app's own `muxify` on its PATH
(`CLI_FOLDER`), with the app's state folder, so it never reaches the user's.
"""

import json
import subprocess
import time
import uuid

from scripts.verify.sandbox import DEBUG_APP, REPO, scaled

FIXTURE = REPO/'Packages/MuxifyCore/Tests/MuxifyCoreTests/Fixtures/claude-2.1.332.jsonl'
CONVERSATION = '6556aa6c-7edd-4a18-9ec2-72926dd97a52'
HOOK = REPO/'extensions/claude/muxify-approval.sh'
CLI_FOLDER = DEBUG_APP/'Contents/Resources/bin'
ICON = 'toggle-chat-view'
ALLOW = '{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}'
CODEX_FIXTURE = REPO/'Packages/MuxifyCore/Tests/MuxifyCoreTests/Fixtures/codex-0.170.0.jsonl'
CODEX_CONVERSATION = '01a21254-f04b-76e3-9ccf-4dce1499c4e0'
CODEX_HOOK = REPO/'extensions/codex/muxify-approval.sh'
CODEX_STATUS = REPO/'extensions/codex/muxify-status.sh'


def payload(command, transcript, cwd):
    """A `PermissionRequest` payload in the shape that Claude Code 2.1 sends, for a Bash command."""
    return dict(session_id=CONVERSATION, transcript_path=str(transcript), cwd=str(cwd), permission_mode='default',
                hook_event_name='PermissionRequest', tool_name='Bash',
                tool_input=dict(command=command, description='Make a file for the check'),
                permission_suggestions=[dict(type='addRules', rules=[dict(toolName='Bash', ruleContent=command)],
                                             behavior='allow', destination='localSettings')])


def plan_payload(transcript, cwd, plan):
    """An `ExitPlanMode` payload in the shape that Claude Code 2.1.332 sends: it puts the plan file's text in."""
    return dict(session_id=CONVERSATION, transcript_path=str(transcript), cwd=str(cwd), permission_mode='plan',
                hook_event_name='PermissionRequest', tool_name='ExitPlanMode',
                tool_input=dict(plan=plan, planFilePath=str(cwd/'plan.md')))


def codex_payload(command, transcript, cwd):
    """A `PermissionRequest` payload in the shape that Codex 0.170.0 sent in the probe of desktop issue 09, for a shell
    command."""
    return dict(session_id=CODEX_CONVERSATION, turn_id=str(uuid.uuid4()), transcript_path=str(transcript), cwd=str(cwd),
                hook_event_name='PermissionRequest', model='gpt-6-luna', permission_mode='default', tool_name='Bash',
                tool_input=dict(command=command, description='May I make a file for the check?'))


def start_hook(env, body):
    """Runs the Extension's hook as Claude Code does: the payload on stdin, then stdin closes."""
    process = subprocess.Popen(['/bin/sh', str(HOOK)], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, env=env)
    process.stdin.write(json.dumps(body).encode())
    process.stdin.close()
    return process


def finish(process, seconds):
    """The hook's output and how long it took to exit from now. Fails when it runs past `seconds`."""
    started = time.monotonic()
    try:
        process.wait(timeout=scaled(seconds))
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
        raise AssertionError('the hook did not exit within %.1f s' % seconds)
    return process.stdout.read().decode(), time.monotonic() - started
