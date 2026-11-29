"""A program for a Pane that records the bytes typed into it, as an Agent's terminal gets them: it asks for bracketed
paste, as Claude Code and Codex do, and takes each byte raw, so a check sees the paste's brackets and each Enter as a
carriage return. It appends what it reads to its output file, which a check can empty between two sends.

    pane = sandbox.tmux('new-session', '-d', '-P', '-F', '#{pane_id}', '-s', name, start(sandbox.root, output, ready))
    wait(ready.exists, 'the recorder did not start')
"""

import shlex
import sys

SCRIPT = '''import os, pathlib, sys, tty
output, ready = map(pathlib.Path, sys.argv[1:])
tty.setraw(0)
os.write(1, b'\\x1b[?2004h')
ready.touch()
while True:
    chunk = os.read(0, 4096)
    if not chunk:
        break
    with output.open('ab') as file:
        file.write(chunk)
'''


def start(root, output, ready):
    """The command line of a Pane that records into `output` and touches `ready` once it asked for bracketed paste."""
    script = root/'pane_recorder.py'
    script.write_text(SCRIPT)
    return shlex.join([sys.executable, '-I', str(script), str(output), str(ready)])
