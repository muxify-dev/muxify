"""Cut a real local Transcript of each vendor to a short fixture, and scrub every free text value.

Usage: python3 -I scripts/make-transcript-fixtures.py Packages/MuxifyCore/Tests/MuxifyCoreTests/Fixtures <vendor>...

A vendor is claude, codex, pi or opencode:<session id>. A fixture that exists is overwritten, so name only the vendors
whose CLI version moved on: an older fixture proves that its format still decodes.

Each fixture keeps the records of the real format and the vendor version in its file name. Claude Code and Codex also
get the sub-agent files that the Entry fields need: `claude-<version>/subagents/agent-<id>.jsonl` with its
`.meta.json`, and `codex-<version>.child.jsonl`. The records that mark a compaction, an interrupt or an API error are
rare, so the script takes each from the newest Transcript that has it, at any version; the fixture is a cut of real records, not one
real session. Read the result before you commit it: the scrub replaces string values, but not the keys in KEEP.
"""
import glob, json, os, subprocess, sys, time

OUT = sys.argv[1]
# The keys that link a sub-agent or mark a record's kind. Their values are ids, enums and flags, not free text.
KEEP = {'type', 'role', 'name', 'tool', 'timestamp', 'id', 'call_id', 'tool_use_id', 'toolCallId', 'toolName', 'status',
        'uuid', 'parentUuid', 'parentId', 'sessionId', 'session_id', 'version', 'cli_version', 'phase', 'kind', 'created',
        'agentId', 'toolUseId', 'parent_thread_id', 'agent_path', 'task_name', 'subtype', 'isCompactSummary',
        'isApiErrorMessage', 'media_type', 'callID'}
# The text that Claude Code writes for an interrupt is fixed, and the decoder tells it by its start.
FIXED_TEXT = '[Request interrupted by user'
counter = [0]

def scrub(value, key=None):
    if isinstance(value, dict):
        return {k: scrub(v, k) for k, v in value.items()}
    if isinstance(value, list):
        return [scrub(v, key) for v in value]
    if isinstance(value, str) and key == 'arguments':
        try:
            return json.dumps(scrub(json.loads(value)), separators=(',', ':'))
        except ValueError:
            pass
    if isinstance(value, str) and value.startswith(FIXED_TEXT):
        return value
    if isinstance(value, str) and key not in KEEP:
        counter[0] += 1
        return 'scrubbed %d' % counter[0]
    return value

def jsonl(path, want, limit, keep_record):
    """Records from the start of `path` until each wanted shape was seen, at most `limit` records."""
    seen, out = set(), []
    for line in open(path):
        record = json.loads(line)
        shape = keep_record(record)
        if shape is None:
            continue
        if shape in seen and len(out) >= 4:
            continue
        seen.add(shape)
        out.append(record)
        if want <= seen or len(out) >= limit:
            break
    missing = want - seen
    if missing:
        raise SystemExit('%s lacks %s' % (path, missing))
    return out

def write(name, records):
    counter[0] = 0
    with open(os.path.join(OUT, name), 'w') as f:
        for r in records:
            f.write(json.dumps(scrub(r), separators=(',', ':')) + '\n')

def parts(content):
    return tuple(sorted({p.get('type') for p in content})) if isinstance(content, list) else type(content).__name__

def claude_shape(r):
    m = r.get('message') or {}
    t = r.get('type')
    if t in ('user', 'assistant'):
        return (t, parts(m.get('content')), bool(r.get('isMeta')))
    return ('other', t)

def records_of(path):
    return [json.loads(line) for line in open(path)]

def version_of(records):
    return next(r['version'] for r in records if r.get('version'))

def claude():
    want = {('user', 'str', False), ('assistant', ('text',), False), ('assistant', ('thinking',), False),
            ('assistant', ('tool_use',), False), ('user', ('tool_result',), False), ('user', ('text',), True),
            ('other', 'attachment')}
    # The newest Transcript, at least an hour old, that has a sub-agent whose parent call is in it.
    sessions = sorted(glob.glob(os.path.expanduser('~/.claude/projects/*/*.jsonl')), key=os.path.getmtime, reverse=True)
    parent = None
    for path in sessions:
        if time.time() - os.path.getmtime(path) < 3600:
            continue
        metas = glob.glob(path[:-len('.jsonl')] + '/subagents/agent-*.meta.json')
        for meta in metas:
            info = json.load(open(meta))
            if info.get('finished') and info.get('toolUseId') and ('"%s"' % info['toolUseId']) in open(path).read():
                parent = (path, meta, info)
                break
        if parent:
            break
    if not parent:
        raise SystemExit('no Claude Code Transcript with a sub-agent')
    path, meta, info = parent
    call = info['toolUseId']
    agent = os.path.basename(meta)[len('agent-'):-len('.meta.json')]
    records = records_of(path)
    version = version_of(records)

    def shape(r):
        content = (r.get('message') or {}).get('content')
        if r.get('type') == 'user' and isinstance(content, list) and any(p.get('tool_use_id') == call for p in content):
            return ('agent-result',)
        if r.get('type') == 'assistant' and isinstance(content, list) and any(p.get('id') == call for p in content):
            return ('agent-call',)
        return claude_shape(r)
    cut = jsonl(path, want | {('agent-call',), ('agent-result',)}, 80, shape)
    # A real run keeps the Agent call and its result next to each other in the fixture.
    # The rare records come from the newest Transcripts that have them.
    rare = {
        'compact boundary': lambda r: r.get('subtype') == 'compact_boundary',
        'compact summary': lambda r: r.get('isCompactSummary') is True,
        'interrupt': lambda r: r.get('type') == 'user' and FIXED_TEXT in json.dumps(r.get('message')) and 'tool_result' not in json.dumps(r.get('message')),
        'api error message': lambda r: r.get('isApiErrorMessage') is True,
        'api error retry': lambda r: r.get('subtype') == 'api_error',
    }
    extra = {}
    for other in sessions:
        if len(extra) == len(rare):
            break
        if other == path or time.time() - os.path.getmtime(other) < 3600:
            continue
        for line in open(other):
            if not any(k in line for k in ('compact_boundary', 'isCompactSummary', FIXED_TEXT, 'isApiErrorMessage', '"api_error"')):
                continue
            r = json.loads(line)
            for name, test in rare.items():
                if name not in extra and test(r):
                    extra[name] = r
    missing = set(rare) - set(extra)
    if missing:
        raise SystemExit('no %s record' % sorted(missing))
    write('claude-%s.jsonl' % version, cut + [extra[name] for name in rare])
    folder = os.path.join(OUT, 'claude-%s' % version, 'subagents')
    os.makedirs(folder, exist_ok=True)
    child = records_of(path[:-len('.jsonl')] + '/subagents/agent-%s.jsonl' % agent)[:6]
    counter[0] = 0
    with open(os.path.join(folder, 'agent-%s.jsonl' % agent), 'w') as f:
        for r in child:
            f.write(json.dumps(scrub(r), separators=(',', ':')) + '\n')
    with open(os.path.join(folder, 'agent-%s.meta.json' % agent), 'w') as f:
        json.dump(scrub(info), f)
        f.write('\n')

def codex():
    def shape(r):
        p = r.get('payload') or {}
        item = p.get('item') if isinstance(p.get('item'), dict) else {}
        return (r.get('type'), p.get('type'), p.get('role'), item.get('type'))
    want = {('event_msg', 'item_completed', None, 'UserMessage'), ('event_msg', 'item_completed', None, 'AgentMessage'),
            ('response_item', 'message', 'assistant', None), ('response_item', 'custom_tool_call', None, None),
            ('response_item', 'custom_tool_call_output', None, None), ('response_item', 'function_call', None, None),
            ('response_item', 'function_call_output', None, None), ('response_item', 'reasoning', None, None),
            ('event_msg', 'task_started', None, None)}
    files = sorted(glob.glob(os.path.expanduser('~/.codex/sessions/**/*.jsonl'), recursive=True), key=os.path.getmtime, reverse=True)
    metas = {}
    for path in files:
        with open(path) as f:
            metas[path] = json.loads(f.readline())['payload']
    # A parent rollout, at least an hour old, whose spawn_agent call has a child rollout.
    parent = None
    for path in files:
        if time.time() - os.path.getmtime(path) < 3600:
            continue
        for child, meta in metas.items():
            if meta.get('parent_thread_id') == metas[path].get('id') and meta.get('agent_path') and meta.get('thread_source') == 'subagent':
                records = records_of(path)
                name = meta['agent_path'].split('/')[-1]
                for r in records:
                    p = r.get('payload') or {}
                    if p.get('name') == 'spawn_agent' and json.loads(p['arguments']).get('task_name') == name:
                        parent = (path, child, p['call_id'], records)
                        break
            if parent:
                break
        if parent:
            break
    if not parent:
        raise SystemExit('no Codex rollout with a spawn_agent child')
    path, child, spawn_id, records = parent
    version = metas[path]['cli_version']

    def with_spawn(r):
        p = r.get('payload') or {}
        if p.get('call_id') == spawn_id or (p.get('type') == 'function_call' and p.get('name') == 'spawn_agent'):
            return ('spawn', p.get('type'))
        return shape(r)
    cut = jsonl(path, want | {('spawn', 'function_call'), ('spawn', 'function_call_output')}, 80, with_spawn)
    rare = {
        'compacted': lambda r: r.get('type') == 'compacted',
        'turn_aborted': lambda r: (r.get('payload') or {}).get('type') == 'turn_aborted',
    }
    extra = {}
    for other in files:
        if len(extra) == len(rare):
            break
        if other == path or time.time() - os.path.getmtime(other) < 3600:
            continue
        for line in open(other):
            if '"compacted"' not in line and 'turn_aborted' not in line:
                continue
            r = json.loads(line)
            for name, test in rare.items():
                if name not in extra and test(r):
                    extra[name] = r
    missing = set(rare) - set(extra)
    if missing:
        raise SystemExit('no %s record' % sorted(missing))
    # A compaction record holds the whole replaced history, which the decoder never reads.
    extra['compacted'] = {**extra['compacted'], 'payload': {'message': extra['compacted']['payload'].get('message', '')}}
    write('codex-%s.jsonl' % version, cut + [extra[name] for name in rare])
    write('codex-%s.child.jsonl' % version, jsonl(child, {('event_msg', 'task_started', None, None), ('event_msg', 'item_completed', None, 'AgentMessage')}, 30, shape))

def pi():
    def shape(r):
        m = r.get('message') or {}
        return (r.get('type'), m.get('role'), parts(m.get('content')) if m else None)
    want = {('message', 'user', ('text',)), ('message', 'assistant', ('thinking', 'toolCall')),
            ('message', 'toolResult', ('text',)), ('message', 'assistant', ('text', 'thinking'))}
    for path in glob.glob(os.path.expanduser('~/.pi/agent/sessions/**/*.jsonl'), recursive=True):
        try:
            records = jsonl(path, want, 20, shape)
        except SystemExit:
            continue
        version = next(r['version'] for r in records if r.get('type') == 'session')
        write('pi-v%s.jsonl' % version, records)
        return

def opencode(session):
    version = subprocess.run(['opencode', '--version'], capture_output=True, text=True).stdout.strip()
    data = json.loads(subprocess.run(['opencode', 'export', session], capture_output=True, text=True).stdout)
    counter[0] = 0
    with open(os.path.join(OUT, 'opencode-%s-export.json' % version), 'w') as f:
        json.dump(scrub(data), f, indent=1)
        f.write('\n')

for vendor in sys.argv[2:]:
    if vendor.startswith('opencode:'):
        opencode(vendor.split(':', 1)[1])
    else:
        {'claude': claude, 'codex': codex, 'pi': pi}[vendor]()
print(sorted(os.listdir(OUT)))
