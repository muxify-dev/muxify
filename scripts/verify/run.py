"""Runs verify suites side by side, judges each check, keeps the evidence, and runs the gate.

    python3 -m scripts.verify.run [--repeat N] [--seed N] [suite ...]

Without a suite it runs every suite in suites/. A run counts for the verify gate (run.json: `full`) when its selection
holds every suite that is not a perf suite, see counts_for_gate. Perf suites in the selection are allowed. Each suite runs in its own process
(run_suite.py) with its own Sandbox, at most JOBS at the same time, the longest first; set
MUXIFY_VERIFY_JOBS to change JOBS.

Only the checks that failed run again. Their rerun starts as soon as the parallel pass has started every
suite and at most RERUN_BESIDE suites still run, one suite's rerun at a time. A check that passes then is FLAKY.
A check that fails in a rerun that ran beside another suite runs once more, fully alone, after everything else;
only a check that fails alone is failed. A perf suite, whose name starts with PERF, holds speed limits; it and its
rerun run alone, after every other suite and rerun has ended, so they measure the app and not the load of the suites
beside them. A suite that stops making progress reaches its timeout, and the
check that ran gets the status timeout. --repeat N runs the selection N times.

Every run shuffles the order of the checks in each suite, so a check that passes only after another one fails in
some run. The run takes a new seed, prints it first and keeps it in run.json; round n uses seed + n - 1. --seed N
runs the same orders again. A rerun and an alone run use the seed of their round, and run each check again after the
checks of its class that ran before it (run_suite.py): a check that failed because of the order fails again, and only
a change in load or time can make it pass, which is FLAKY.

Each run keeps its evidence in RUNS/<run-id>/: per suite the output, results.json and the app logs.
Nothing deletes it. REPORTS/<run-id>.html shows it per check. The exit status is 1 when a check
fails, when a check is FLAKY and no known-flake record excuses it, and, for a full run, when the gate fails.

Each suite has a time limit in timing.json. When a suite passes in the parallel pass and takes longer than its limit,
the runner prints SLOW and keeps it in run.json (`slow`). This is only a warning: the exit status stays the same. When
the 1-minute load average at the suite's start or end is above JUDGE_LOAD, the runner does not judge the time.

A known-flake record (scripts/known_flakes.py) excuses a FLAKY check when the check's first failure shows the
record's symptom and the check passed within the record's reruns: 1, the rerun, or 2, the alone run too. For each
failed or FLAKY check the runner prints the records that apply to it: the check's own and each harness record whose
symptom the failure shows. A full run with a FLAKY check that no record excuses fails the gate.
"""

import json
import os
from typing import NamedTuple
import random
import signal
import subprocess
import sys
import time

from scripts import known_flakes
from scripts.verify import gate, report
from scripts.verify.budget import PERF, time_limits
from scripts.verify.run_suite import TIMEOUT_MARK, write_json
from scripts.verify.sandbox import EVIDENCE, REPO, new_run_id, scaled

SUITES = REPO/'scripts/verify/suites'
SUITES_PACKAGE = 'scripts.verify.suites.'
RUNS = gate.EVIDENCE/'runs'
REPORTS = gate.EVIDENCE/'reports'
TIMINGS = gate.EVIDENCE/'timings.json'
# Each suite runs its own app, and each app starts tmux every second. With all 30 suites at once on a
# 12-core Mac, a process start took 30 times longer and checks failed by chance; 10 at once was faster.
JOBS = 6
# A rerun that starts beside this many suites still running saves their tail time, and is nearly alone.
RERUN_BESIDE = 2
# Both scale with MUXIFY_VERIFY_TIME_SCALE, as the waits of the checks do, so a slow check does not look stuck.
PROGRESS_TIMEOUT = scaled(120)
STOP_GRACE = scaled(60)
FAILED = ('fail', 'error', 'timeout', 'stopped')
# Above one process for each core, processes wait for a core, and a suite's time measures the Mac, not the suite. The
# limits in timing.json come from full runs of 6 jobs, so the load of the run itself is already in them.
BUSY_LOAD = os.cpu_count()
# A suite's time is judged up to this load. The 6 jobs of a full run load the Mac to about 1 to 2 times its cores by
# themselves (14 to 24 on 12 cores, run 20261217-025546-3db5b9), and that load is in the limits. Above 3 times the
# cores, work outside the run loads the Mac, and the time shows that work, not the suite.
JUDGE_LOAD = 3 * os.cpu_count()
# While the load is above BUSY_LOAD, the next suite waits for it to fall, but no longer than this: other work on the Mac
# then shares it with fewer suites, and a busy Mac only makes the run slower. MUXIFY_VERIFY_ADMISSION=0 starts each
# suite at once, for a run that stresses the app on purpose.
ADMIT_WAIT = scaled(90) if os.environ.get('MUXIFY_VERIFY_ADMISSION', '1') != '0' else 0


class Job(NamedTuple):
    """One process of run_suite.py: a suite, or the ids of some of its checks, with its evidence in out. beside is how
    many other suites may run while it runs: JOBS - 1 in the parallel pass, 0 for a run that must be alone."""
    suite: str
    out: object
    ids: list
    seed: object
    beside: int


def results(out):
    """The check records of one suite process. Without results.json the process died before the end, and
    the id of the module stands for the whole suite."""
    try:
        return json.loads((out/'results.json').read_text())['checks']
    except (FileNotFoundError, ValueError):
        return [dict(check='scripts.verify.suites.' + out.name.split('.')[0], status='error', seconds=0,
                     error='no per-check results; read %s' % (out/'output.log'))]


def short(id):
    """test_name, or setUpClass (Class) for a fixture."""
    return id.split(' ')[0] + ' (%s)' % rerun_target(id).rsplit('.', 1)[-1] if id.endswith(')') else id.rsplit('.', 1)[-1]


def finish_timeout(state, now):
    out, frozen = state['out'], state['expired']
    records = dict(frozen['records'])
    phase = frozen['phase']
    id = phase['check'] or 'scripts.verify.suites.' + state['suite']
    try:
        last_records = list(json.loads((out/'progress.json').read_text())['records'].values())
    except (FileNotFoundError, ValueError):
        last_records = []
    detail = next((record['error'] for record in results(out) + last_records
                   if record['check'] == id and record['status'] == 'timeout'), None)
    records[id] = dict(check=id, status='timeout', seconds=round(state['stopped'] - phase['began'], 2),
                       error=detail or 'run.py stopped the suite after %g seconds without progress; read %s'
                       % (state['limit'], out/'output.log'))
    checks = [records.get(id) or dict(check=id, status='not-run', seconds=0, error=None)
              for id in frozen['expected']]
    checks += [record for id, record in records.items() if id not in frozen['expected']]
    write_json(out/'results.json', dict(suite=state['suite'], seconds=round(now - state['began'], 1),
                                       shuffle=frozen['shuffle'], checks=checks))


def alone(suite):
    """Whether the suite runs with no other suite beside it, in the parallel pass and in its rerun: a perf suite."""
    return suite.startswith(PERF)


def run_suites(starts, clock, *, then=lambda job, outcome: [], timeout=PROGRESS_TIMEOUT, stop_grace=STOP_GRACE,
               load=lambda: os.getloadavg()[0], admit_wait=ADMIT_WAIT):
    """Runs each Job. A job waits until it and every running job allow one more suite beside them; the jobs that allow
    the most go first, so a job that must be alone runs after the others, and a perf suite after every other job that
    must be alone. When a job ends, then(job, outcome) gives
    the jobs that follow it. Returns per out: dict(status, seconds, timeout, crowd), with status ok, failed or timeout
    and crowd the most other suites that ran beside it at one time. While a suite runs and the load is above BUSY_LOAD,
    the next one waits up to admit_wait; its outcome's waited says how long."""
    waiting, running, ended = list(starts), {}, {}
    held = None
    while waiting or running:
        waiting.sort(key=lambda job: (-job.beside, alone(job.suite)))
        while waiting and all(len(running) <= other.beside for other in [waiting[0]] + [state['job'] for state in running.values()]):
            now = time.monotonic()
            if running and load() > BUSY_LOAD and (held is None or now - held < admit_wait):
                if held is None:
                    held = now
                    print('load %.1f, above %d: %s waits up to %.0f s to start' % (load(), BUSY_LOAD, waiting[0].out.name,
                                                                                 admit_wait), flush=True)
                break
            waited, held = (now - held if held is not None else 0), None
            job = waiting.pop(0)
            job.out.mkdir(parents=True, exist_ok=True)
            command = [sys.executable, '-m', 'scripts.verify.run_suite', job.suite, str(job.out), *job.ids]
            if job.seed is not None:
                command += ['--shuffle', str(job.seed)]
            with open(job.out/'output.log', 'w') as handle:
                # A session of its own, so a suite that ignores the stop dies with all its children.
                process = subprocess.Popen(command, cwd=REPO, stdout=handle, stderr=subprocess.STDOUT,
                                           env=dict(os.environ, **{EVIDENCE: str(job.out)}), start_new_session=True)
            began = time.monotonic()
            checkpoint = dict(phase=dict(check=None, began=began), records={}, expected=[], shuffle=job.seed)
            running[process] = dict(job=job, suite=job.suite, out=job.out, began=began, limit=timeout, stopped=None,
                                    checkpoint=checkpoint, expired=None, crowd=0, load=load(), waited=waited)
        for state in running.values():
            state['crowd'] = max(state['crowd'], len(running) - 1)
        now = time.monotonic()
        for process, state in list(running.items()):
            if process.poll() is None:
                if state['stopped'] is None:
                    try:
                        state['checkpoint'] = json.loads((state['out']/'progress.json').read_text())
                    except (FileNotFoundError, ValueError):
                        pass
                    if now - state['checkpoint']['phase']['began'] > state['limit']:
                        state['expired'] = state['checkpoint']
                        state['stopped'] = now
                        # run_suite.py reads it to tell this SIGTERM from one that another process sent.
                        (state['out']/TIMEOUT_MARK).touch()
                        process.terminate()
                elif now - state['stopped'] > stop_grace:
                    os.killpg(process.pid, signal.SIGKILL)
                continue
            del running[process]
            seconds = now - state['began']
            status = 'timeout' if state['stopped'] is not None else 'ok' if process.returncode == 0 else 'failed'
            if state['stopped'] is not None:
                finish_timeout(state, now)
            outcome = ended[state['out']] = dict(status=status, seconds=seconds, timeout=state['limit'], crowd=state['crowd'],
                                                 load=[state['load'], load()], waited=state['waited'])
            bad = [short(record['check']) for record in results(state['out']) if record['status'] in FAILED]
            print('%-7s %-30s %5.1f s  (at %4.0f s)%s' % (status.upper() if status != 'ok' else 'ok', state['out'].name,
                  seconds, now - clock, '  %s' % ', '.join(bad) if bad else ''), flush=True)
            waiting += then(state['job'], outcome)
        time.sleep(.2)
    return ended


def pace(seconds, limit, load, busy):
    """How the time of a passed suite compares with its limit: 'SLOW' above it, 'within' at or below it, and 'busy'
    when the 1-minute load average at the suite's start or end was above busy, so its time is not judged. None for a
    suite with no limit."""
    if limit is None:
        return None
    if max(load) > busy:
        return 'busy'
    return 'SLOW' if seconds > limit else 'within'


def rerun_target(id):
    """A fixture error such as "setUpClass (scripts.verify.suites.x.Class)" reruns the class it names."""
    return id[id.index('(') + 1:-1] if id.endswith(')') else id


def covers(id, check):
    """Whether a rerun of id ran check: the id itself, a check in it, or a fixture of it."""
    inner = rerun_target(check)
    return inner == id or inner.startswith(id + '.')


def judged(record, again):
    """The verdict of one check from its parallel pass and the reruns of its suite.

    A check is judged by its own rerun record. The module id stands for a suite without per-check
    results, so every check of the rerun judges it. A class fixture that does not fail again passed
    when its class ran, and its checks have rows of their own."""
    id, status = record['check'], record['status']
    own = [other for other in again if other['check'] == id]
    covered = [other for other in again if covers(rerun_target(id), other['check'])]
    rerun = own if own or id.endswith(')') else covered
    if status not in FAILED + ('not-run',):
        verdict = status
    elif not covered or not all(other['status'] in ('pass', 'skip') for other in rerun):
        verdict = 'failed'
    else:
        verdict = 'pass' if status == 'not-run' else 'FLAKY'
    return dict(check=id, first=record, rerun=rerun, verdict=verdict)


def reruns_needed(id, outs):
    """How many reruns the check took to pass, the first in which it passed, from the records of each rerun in order;
    None when no rerun passed it."""
    for number, again in enumerate(outs, 1):
        own = [other for other in again if other['check'] == id]
        rerun = own if own or id.endswith(')') else [other for other in again if covers(rerun_target(id), other['check'])]
        if rerun and all(other['status'] in ('pass', 'skip') for other in rerun):
            return number
    return None


def suite_id(id):
    """The id of a check without its package, as a known-flake record names it: suite.Class.test_name."""
    return id.split(SUITES_PACKAGE, 1)[-1]


def known_flake(check, records):
    """The known-flake record that excuses a FLAKY check: its own record, or one of the harness, whose symptom its
    first failure shows, and whose reruns are as many as the check needed. None when no record excuses it."""
    message = check['first'].get('error') or ''
    for record in records:
        if (record['test'] in (None, suite_id(check['check'])) and known_flakes.matches(record, message)
                and check.get('reruns') is not None and check['reruns'] <= record['reruns']):
            return record
    return None


def unexcused(checks, records):
    """The FLAKY checks that fail the run: each that no known-flake record excuses in every round where it was FLAKY."""
    return sorted({check['check'] for check in checks if check['verdict'] == 'FLAKY' and not known_flake(check, records)})


def guidance(check, records, run_id):
    """The lines of each record that applies to a failed or FLAKY check: its own, and each harness record whose
    symptom the failure shows."""
    message = check['first'].get('error') or ''
    lines = []
    for record in records:
        if record['test'] == suite_id(check['check']) or record['test'] is None and known_flakes.matches(record, message):
            lines += known_flakes.describe(record, message, 'run ' + run_id)
    return lines


def failed_targets(records):
    """The checks of a run to run again: what failed or did not run, a fixture error as the class it names."""
    return sorted({rerun_target(record['check']) for record in records if record['status'] in FAILED + ('not-run',)})


def run_round(names, round_dir, jobs, seed, timings, limits):
    """One parallel pass over the suites, and the reruns of what failed. Returns the suite summaries."""
    clock = time.monotonic()
    paces = {}
    # Suites with no recorded time first: they may be long, and this run learns their time.
    order = sorted(names, key=lambda name: -timings.get(name, float('inf')))
    reruns = {name: [] for name in names}

    def then(job, outcome):
        # Only a whole suite that passed is judged: a rerun runs some of its checks, and a failed check waits out its
        # deadlines.
        if not job.ids and outcome['status'] == 'ok' and job.suite in limits:
            limit, load = scaled(limits[job.suite]), [round(value, 1) for value in outcome['load']]
            verdict = pace(outcome['seconds'], limit, load, JUDGE_LOAD)
            paces[job.suite] = dict(verdict=verdict, limit=limit, load=load)
            if verdict == 'SLOW':
                print('SLOW    %-30s %5.1f s, limit %g s (timing.json): a warning, the run does not fail'
                      % (job.suite, outcome['seconds'], limit), flush=True)
            elif verdict == 'busy':
                print('load too high to judge the time of %s: load %g, above %d' % (job.suite, max(load), JUDGE_LOAD),
                      flush=True)
        ids = failed_targets(results(job.out)) if outcome['status'] != 'ok' else []
        # A rerun also runs the checks before its targets; only a target that fails again, or a crash of the whole
        # suite, runs alone.
        ids = [id for id in ids if not job.ids or any(covers(target, id) or covers(id, target) for target in job.ids)]
        if not ids or (job.ids and outcome['crowd'] == 0):
            return []
        follow = Job(job.suite, round_dir/(job.suite + ('.alone' if job.ids else '.rerun')), ids, job.seed,
                     0 if job.ids or alone(job.suite) else RERUN_BESIDE)
        reruns[job.suite].append(follow.out)
        print('running again %s: %s (%d)' % ('beside at most %d' % follow.beside if follow.beside else 'alone',
                                             job.suite, len(ids)), flush=True)
        return [follow]

    ended = run_suites([Job(name, round_dir/name, [], seed, 0 if alone(name) else jobs - 1) for name in order], clock,
                       then=then)

    suites = []
    for name in order:
        outcome = ended[round_dir/name]
        # A later rerun judges the checks it ran; a check that passed in an earlier one keeps that pass.
        outs = [results(out) for out in reruns[name]]
        records = []
        for again in outs:
            records = [record for record in records if record['status'] in ('pass', 'skip')] + again
        checks = [dict(judged(record, records), reruns=reruns_needed(record['check'], outs))
                  for record in results(round_dir/name)]
        suites.append(dict(suite=name, status=outcome['status'], seconds=round(outcome['seconds'], 1),
                           timeout=outcome['timeout'], pace=paces.get(name), waited=round(outcome['waited'], 1),
                           load=[round(value, 1) for value in outcome['load']],
                           dir=str((round_dir/name).relative_to(gate.EVIDENCE)),
                           reruns=[dict(status=ended[out]['status'], beside=ended[out]['crowd'],
                                        dir=str(out.relative_to(gate.EVIDENCE))) for out in reruns[name]],
                           files=sorted(str(path.relative_to(gate.EVIDENCE)) for folder in [round_dir/name] + reruns[name]
                                        for path in folder.rglob('*') if path.is_file()),
                           checks=checks))
        if outcome['status'] == 'ok':
            timings[name] = round(outcome['seconds'], 1)
    return suites


def parse(argv):
    """The rounds, the seed of the first round (new for each run without --seed) and the suites."""
    repeat, seed, names = 1, random.randrange(1 << 30), []
    args = iter(argv)
    for arg in args:
        if arg == '--repeat':
            repeat = int(next(args))
        elif arg == '--seed':
            seed = int(next(args))
        else:
            names.append(arg)
    return repeat, seed, names


def counts_for_gate(names, every):
    """Whether a run of `names` counts for the gate: it holds every suite that is not a perf suite. The perf suites
    measure speed on an idle Mac, so the run before a merge may leave them out (make verify) and the full run of master
    holds them (make verify-all). A selection that misses one other suite proves nothing about it."""
    return {name for name in every if not name.startswith(PERF)} <= set(names)


def main(argv):
    repeat, seed, names = parse(argv)
    every = sorted(path.stem for path in SUITES.glob('*.py'))
    names = sorted(set(names or every))
    unknown = [name for name in names if name not in every]
    if unknown:
        sys.exit('no suite %s in %s' % (', '.join(unknown), SUITES))
    # The gate trusts only a run of every suite that is not a perf suite: a passing subset proves nothing about the others.
    full = counts_for_gate(names, every)
    perf = any(name.startswith(PERF) for name in names)

    # While the display sleeps the apps draw no frames, so hover labels never open and checks that wait for a
    # frame time out. The assertion ends with this process. -u wakes a display that already sleeps, and held for the
    # run it keeps a locked screen from turning the display off again: a locked screen does that about ten seconds
    # after each wake, and -d alone does not stop it.
    subprocess.Popen(['/usr/bin/caffeinate', '-d', '-i', '-u', '-w', str(os.getpid())])

    run_id = new_run_id()
    run_dir = RUNS/run_id
    jobs = int(os.environ.get('MUXIFY_VERIFY_JOBS') or JOBS)
    try:
        timings = json.loads(TIMINGS.read_text())
    except (FileNotFoundError, ValueError):
        timings = {}
    limits = time_limits()
    tree = gate.tree_state()
    clock, started = time.monotonic(), time.strftime(gate.TIME)
    print('run %s: %d suites%s, %d jobs, seed %d, evidence in %s' % (run_id, len(names), ' (full%s)' % ('' if perf else ', no perf suites') if full else '',
                                                                     jobs, seed, run_dir), flush=True)

    rounds = []
    for number in range(1, repeat + 1):
        if repeat > 1:
            print('round %d of %d, seed %d' % (number, repeat, seed + number - 1), flush=True)
        round_dir = run_dir/('round-%d' % number) if repeat > 1 else run_dir
        suites = run_round(names, round_dir, jobs, seed + number - 1, timings, limits)
        TIMINGS.write_text(json.dumps(timings, indent=2, sort_keys=True))
        rounds.append(dict(number=number, seed=seed + number - 1, suites=suites))

    judged_checks = [check for one in rounds for suite in one['suites'] for check in suite['checks']]
    failed = sorted({check['check'] for check in judged_checks if check['verdict'] == 'failed'})
    flaky = sorted({check['check'] for check in judged_checks if check['verdict'] == 'FLAKY'})
    slow = [dict(suite=suite['suite'], seconds=suite['seconds'], limit=suite['pace']['limit'],
                 load=suite['pace']['load'], round=one['number'])
            for one in rounds for suite in one['suites'] if suite['pace'] and suite['pace']['verdict'] == 'SLOW']
    records = [record for record, _ in known_flakes.e2e_records()]
    unknown = unexcused(judged_checks, records)
    if full:
        if gate.tree_state()['files'] == tree['files']:
            gate.record_full_run(run_id, tree, passed=not failed and not unknown)
        else:
            print('the tree changed during the run, so this run does not count for the gate')
    problems = gate.problems()

    summary = dict(run=run_id, started=started, seconds=round(time.monotonic() - clock), tree=tree, full=full, perf=perf,
                   jobs=jobs, repeat=repeat, seed=seed, rounds=rounds, failed=failed, flaky=flaky, unknown_flaky=unknown,
                   slow=slow,
                   gate=dict(problems=problems, counted=full))
    (run_dir/'run.json').write_text(json.dumps(summary, indent=2))
    REPORTS.mkdir(parents=True, exist_ok=True)
    page = REPORTS/(run_id + '.html')
    page.write_text(report.render(summary))

    told = set()
    for check in sorted((check for check in judged_checks if check['verdict'] in ('FLAKY', 'failed')),
                        key=lambda check: (check['verdict'] != 'FLAKY', check['check'])):
        if (check['verdict'], check['check']) in told:
            continue
        told.add((check['verdict'], check['check']))
        if check['verdict'] == 'FLAKY':
            print('FLAKY   %s%s' % (check['check'], '  (a known flake)' if check['check'] not in unknown
                                    else '  (no known-flake record excuses it: this fails the run)'))
        else:
            print('FAILED  %s' % check['check'])
        for line in guidance(check, records, run_id):
            print(line)
    print('%d suites in %.0f s: %s' % (len(names), time.monotonic() - clock, '; '.join(
        ['%d checks failed' % len(failed)] * bool(failed) + ['%d FLAKY' % len(flaky)] * bool(flaky)
        + ['%d of them with no known-flake record' % len(unknown)] * bool(unknown)) or 'all passed'))
    if slow:
        print('%d suites over their time limit in timing.json (a warning, the run does not fail): %s'
              % (len(slow), ', '.join('%s %.1f s of %g s' % (one['suite'], one['seconds'], one['limit']) for one in slow)))
    print('verify gate%s: %s' % ('' if full else ' (a subset run: not part of its status)',
                                 'FAILED\n' + '\n'.join('  - ' + problem for problem in problems) if problems else 'passed'))
    print('report: %s' % page)
    return 1 if failed or unknown or (full and problems) else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
