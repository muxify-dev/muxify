"""Repeat the records of a Transcript fixture, with new uuids and call ids, until the file has a given size.

Usage: python3 -I scripts/make-big-transcript.py <fixture> <out file> <size in MB>

It makes the 11 MB Claude Code file and the 5 MB Codex file that the perf checks of the Chat View plan decode. Each
copy of the fixture's records keeps its shape, so the Entries, turns and Markers of one copy repeat in the big file. A
copy changes every uuid and every call id it holds, so no two tool calls share an id.
"""
import json, re, sys, uuid

fixture, out, megabytes = sys.argv[1], sys.argv[2], float(sys.argv[3])
UUID = re.compile(r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')
IDS = re.compile(r'toolu_[A-Za-z0-9]+|call_[0-9a-f]+')
lines = [line.rstrip('\n') for line in open(fixture) if line.strip()]
target = int(megabytes * 1000 * 1000)
written, copy = 0, 0
with open(out, 'w') as f:
    while written < target:
        # One fresh name for each id of this copy, the same name wherever the copy repeats it.
        names = {}
        def rename(match):
            return names.setdefault(match.group(0), match.group(0)[:6] + uuid.uuid4().hex[:len(match.group(0)) - 6])
        for line in lines:
            if copy:
                line = IDS.sub(rename, UUID.sub(lambda m: names.setdefault(m.group(0), str(uuid.uuid4())), line))
            f.write(line + '\n')
            written += len(line) + 1
        copy += 1
print('%s: %d bytes, %d copies of %d records' % (out, written, copy, len(lines)))
