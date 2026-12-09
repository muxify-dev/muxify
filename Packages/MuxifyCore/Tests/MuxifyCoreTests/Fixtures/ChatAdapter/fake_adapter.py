#!/usr/bin/env python3
"""A fake Chat Adapter for tests and scripts/verify: `fake_adapter.py [options] <conversation>`.

It keeps a conversation of numbered Entries, serves follow, unfollow, entries, answer and say as the Chat Adapter
protocol describes, and can break on purpose.

  --verbs say,answer,threads  the optional requests that the hello offers (default: say,answer,threads)
  --status STATUS             the Status of each head (default working)
  --entries N                 Entries that the conversation starts with (default 3)
  --state DIR                 a folder that survives restarts: `starts` counts them, `said.jsonl` keeps the Entries of say
  --approval                  one open Approval, `ap-1`, sent to each follow; the first answer wins
  --hello-delay SECONDS       wait before the hello
  --junk                      write a line that is not JSON after the hello
  --die-after-hello CODE      exit with CODE at once after the hello, with `boom` on standard error
  --die-on-say-once           the first start of all: a say adds its Entry, then the process exits with no reply
  --log FILE                  append each request line that arrives
  --activity                  Entry 1 is the tool call that starts Thread t1, and each follow of the conversation gets
                              t1's `thread_activity` after its Entries
"""
import json
import os
import sys
import time

args = sys.argv[1:]
conversation = args.pop()
options = {}
while args:
    key = args.pop(0)
    if key in ("--approval", "--junk", "--die-on-say-once", "--activity"):
        options[key] = True
    else:
        options[key] = args.pop(0)

verbs = [v for v in options.get("--verbs", "say,answer,threads").split(",") if v]
entries = [{"index": i, "role": "user" if i % 2 == 0 else "assistant", "text": "entry %d" % i, "turn": i // 2 + 1}
           for i in range(int(options.get("--entries", "3")))]
if len(entries) > 1:
    entries[1]["threads"] = [{"id": "t1", "kind": "fakeagent", "title": "Look around"}]
    if "--activity" in options:
        entries[1].update(role="tool_call", tool="spawn", call="call-1", text='{"subagent_type":"explorer"}')
state = options.get("--state")
starts = 1
if state:
    path = os.path.join(state, "starts")
    try:
        starts = int(open(path).read()) + 1
    except OSError:
        pass
    open(path, "w").write(str(starts))


saved = os.path.join(state, "said.jsonl") if state else None
if saved and os.path.exists(saved):
    entries += [json.loads(line) for line in open(saved)]


def write(obj):
    sys.stdout.write(json.dumps(obj, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def thread_entries(thread):
    return [{"index": i, "role": "assistant", "text": "%s entry %d" % (thread, i), "turn": 1} for i in range(2)]


def entries_of(thread):
    return thread_entries(thread) if thread else entries


if "--hello-delay" in options:
    time.sleep(float(options["--hello-delay"]))
write({"hello": {"protocol": 1, "agent": "fakeagent", "verbs": verbs}})
if "--die-after-hello" in options:
    sys.stderr.write("boom\n")
    sys.stderr.flush()
    sys.exit(int(options["--die-after-hello"]))
if "--junk" in options:
    sys.stdout.write("this is not json\n")
    sys.stdout.flush()

follows = {}  # follow id -> thread
answered = set()
approval = {"id": "ap-1", "kind": "tool", "title": "Run the thing", "body": "", "call": None, "thread": None, "terminal": "live",
            "options": [{"id": "allow", "label": "Allow", "style": "primary", "takes_text": False, "confirm": False,
                         "to_terminal": False, "effects": [], "description": ""}]}


def reply(request_id, **body):
    write({"reply": dict(body, id=request_id)})


def error(request_id, code, message):
    reply(request_id, error={"code": code, "message": message})


def push(entry, thread=None):
    for follow, followed in follows.items():
        if followed == thread:
            write(dict(entry=entry, of=follow))


for line in sys.stdin:
    if "--log" in options:
        with open(options["--log"], "a") as log:
            log.write(line)
    request = json.loads(line)
    request_id = request["id"]
    if "follow" in request:
        body = request["follow"]
        thread = body.get("thread")
        held = entries_of(thread)
        after = body.get("after")
        shown = [e for e in held if after is None or e["index"] > after]
        shown = shown[-body["count"]:]
        follows[request_id] = thread
        write({"of": request_id, "head": {"id": thread or conversation, "count": len(held), "status": options.get("--status", "working"), "approvals":
               ["ap-1"] if "--approval" in options and "ap-1" not in answered else []}})
        for entry in shown:
            write({"of": request_id, "entry": entry})
        if "--approval" in options and "ap-1" not in answered and not thread:
            write({"of": request_id, "approval": approval})
        if "--activity" in options and not thread:
            write({"of": request_id, "thread_activity": {"thread": "t1", "tools": 2, "now": {"tool": "Bash", "summary": "make test"}}})
    elif "unfollow" in request:
        follows.pop(request["unfollow"]["follow"], None)
        reply(request_id)
    elif "entries" in request:
        body = request["entries"]
        held = entries_of(body.get("thread"))
        reply(request_id, entries=[e for e in held if body["from"] <= e["index"] <= body["to"]])
    elif "answer" in request:
        if "answer" not in verbs:
            error(request_id, "unsupported", "no answer")
        elif request["answer"]["approval"] != "ap-1":
            reply(request_id, refusal="unknown")
        elif "ap-1" in answered:
            reply(request_id, refusal="stale")
        else:
            answered.add("ap-1")
            reply(request_id)
    elif "say" in request:
        if "say" not in verbs:
            error(request_id, "unsupported", "no say")
            continue
        entry = {"index": len(entries), "role": "user", "text": request["say"]["text"], "turn": 99}
        entries.append(entry)
        if saved:
            open(saved, "a").write(json.dumps(entry) + "\n")
        push(entry)
        if "--die-on-say-once" in options and starts == 1:
            sys.exit(1)
        reply(request_id, index=entry["index"])
    else:
        error(request_id, "unsupported", "unknown request")
