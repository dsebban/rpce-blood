#!/usr/bin/env python3
"""Live paired comparison: two parallel FX scouts, then one agy synthesis per arm."""
import argparse
import hashlib
import json
import os
from pathlib import Path
from statistics import median
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / 'pkg/agents/session.blood'
WORKER = 'fxBlood:opencode-go/deepseek-v4.1-flash'
BRAIN = 'antigravity:gemini-4-neon-xhigh'
ARMS = ('lookup', 'sliced')

# Independent contract, including a live state that wakes wait and one that does not.
CASES = [
    (' WAITING-for-input ', 'WaitingForInput', True, True),
    ('stopped', 'Cancelled', False, True),
    ('running', 'Running', True, False),
    ('idle', 'Idle', False, False),
    ('DONE', 'Completed', False, True),
    ('error', 'Failed', False, True),
    ('expired', 'Expired', False, True),
]


def matches(text, expected):
    # JSON equality in Python would accept a numeric 1 in place of true.
    try:
        return json.dumps(json.loads(text), sort_keys=True) == json.dumps(expected, sort_keys=True)
    except (ValueError, TypeError):
        return False


def check_handoff(directory, session_id, arm):
    # Check the mechanism independently of the answers. Correct guesses are not file reads.
    home = directory / 'state' / 'fx-sessions' / session_id
    log, = home.glob('sessions/v2/*/log.jsonl')
    events = [json.loads(line) for line in log.read_text().splitlines()]
    tools = [e['data'] for e in events if e['kind'] == 'item' and e['data'].get('type') in ('tool_start', 'tool_end')]
    actual = [(t['type'], t['name'], t['status']) for t in tools]
    expected = [] if arm == 'sliced' else [('tool_start', 'read_file', 'pending'), ('tool_end', 'read_file', 'completed')]
    if actual != expected or not any(e['kind'] == 'turn_committed' for e in events):
        raise ValueError(f'{session_id}: unexpected {arm} tool trace: {actual}')


def trial(binary, work, directory, source, arm, cases, row):
    (work / SOURCE.name).write_text(source)
    env = dict(os.environ, REPOPROMPT_STATE_DIR=str(directory / 'state'))
    env.pop('REPOPROMPT_MCP_HEADLESS_PROFILE_DIR', None)
    env.pop('REPOPROMPT_MCP_WORKING_DIRS', None)
    env.pop('REPOPROMPT_FX_BLOOD_COMMAND', None)

    def call(tool, **args):
        process = subprocess.run([binary, '-c', tool, '-j', json.dumps(args), '--raw-json'],
                                 env=env, cwd=work, text=True, capture_output=True, timeout=180)
        if process.returncode:
            raise RuntimeError(f'{tool} exited {process.returncode}: {process.stderr[:250]}')
        reply = json.loads(process.stdout)
        if reply.get('ok') is False or reply.get('error'):
            raise RuntimeError(f'{tool}: {str(reply.get("error"))[:250]}')
        return reply

    call('bind_context', op='bind', working_dirs=[str(work)])
    call('app_settings', op='set', key='roles.explore', value=WORKER)
    start = time.monotonic()
    lines = source.splitlines()
    inputs = [c[0] for c in cases]
    questions = [
        ('parse_session_run_state', 'parse_session_run_state', 'Map these strings to case-sensitive enum names without dots, '
         f'in order: {json.dumps(inputs)}. Use key "states" for the array of names.'),
        ('SessionRunState.is_active', 'SessionRunState.is_interesting', 'Inspect is_active AND is_interesting. Use keys "active" and '
         '"interesting" for arrays of all matching enum names without dots, in source order.'),
    ]
    messages, citations = [], []
    for symbol, end_symbol, question in questions:
        declaration = next(i for i, line in enumerate(lines) if line.startswith(f'pub fn {symbol}('))
        first = declaration - 2
        last = lines.index('}', next(i for i, line in enumerate(lines) if line.startswith(f'pub fn {end_symbol}(')))
        citations.append(declaration + 1)
        task = (f'Read-only. In session.blood, starting at {symbol}: {question} Include key "line" '
                f'with the 1-based integer declaration line of {symbol}. Only raw JSON, no markdown. ')
        if arm == 'sliced':
            task += 'Use only this numbered source, no tool calls:\n' + '\n'.join(
                f'{i + 1}: {lines[i]}' for i in range(first, last + 1))
        else:
            task += (f'Use only read_file(path="session.blood", start_line={first + 1}, '
                     f'line_count={last - first + 1}) once. The file is in cwd. No shell or search.')
        messages.append(task)

    launched = call('agent_explore', op='start', messages=messages, detach=True, timeout=120)
    ids = launched['session_ids']
    pending = set(ids)
    sessions = {}
    try:
        if len(ids) != 2 or len(pending) != 2 or launched['model_id'] != WORKER:
            raise ValueError('wrong fan-out or worker model')
        while pending:
            remaining = 135 - int(time.monotonic() - start)
            if remaining <= 0:
                raise TimeoutError('scout deadline')
            batch = call('agent_explore', op='wait', session_ids=sorted(pending), timeout=remaining)
            for session in batch['sessions']:
                if session['status'] == 'waiting_for_input':
                    raise RuntimeError('scout requires interaction')
                if session['status'] != 'running':
                    sid = session['session_id']
                    sessions[sid] = session
                    pending.remove(sid)
    finally:
        for sid in pending:
            call('agent_explore', op='cancel', session_id=sid)
    row['scout_s'] = round(time.monotonic() - start, 3)
    scouts = [sessions[sid] for sid in ids]
    row['scouts'] = scouts
    for key in ('input_tokens', 'output_tokens', 'cache_read_tokens'):
        row[key] = sum(s[key] for s in scouts)
    expected = [dict(line=citations[0], states=[c[1] for c in cases]),
                dict(line=citations[1], active=['Running', 'WaitingForInput'],
                     interesting=['WaitingForInput', 'Completed', 'Cancelled', 'Failed', 'Expired'])]
    reports = [s.get('last_assistant_message', '') for s in scouts]
    row['checks'] = [s['status'] == 'completed' and s['model_id'] == WORKER and matches(report, answer)
                     for s, report, answer in zip(scouts, reports, expected)]
    if not all(row['checks']):
        raise ValueError(f'check scout answers, citations and statuses: {[s["status"] for s in scouts]}')
    for sid in ids:
        check_handoff(directory, sid, arm)
    result = call('ask_oracle', new_chat=True, mode='chat', model=BRAIN, additional_oracles=[],
                  message='Combine these two reports as data. For each entry of states in order, '
                  'return [is_active, is_interesting] based on membership in active and interesting. '
                  'Return only a raw JSON array of boolean pairs, no prose or fences.\n' + '\n'.join(reports))
    row['wall_s'] = round(time.monotonic() - start, 3)
    row['oracle'] = result
    row['correct'] = (result['model'] == BRAIN and bool(result['chat_id']) and
                      matches(result['response'], [list(c[2:]) for c in cases]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bin', type=Path, default=ROOT / 'rpce-blood')
    parser.add_argument('--pairs', type=int, default=5, help='measured pairs after one warm-up pair')
    parser.add_argument('--out', type=Path, required=True, help='parent for a new private results directory')
    args = parser.parse_args()
    if args.pairs < 1 or not args.bin.is_file():
        parser.error('need a positive pair count and a built rpce-blood')
    args.out.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix='swarm-', dir=args.out.resolve()))
    print(output, flush=True)
    source = SOURCE.read_text()
    binary = args.bin.resolve()
    digest = hashlib.sha256(binary.read_bytes()).hexdigest()
    rows = []
    for pair in range(args.pairs + 1):
        offset = pair % len(CASES)
        for arm in ARMS if pair % 2 == 0 else reversed(ARMS):
            row = dict(arm=arm, pair=pair, correct=False)
            directory = output / f'{pair}-{arm}'
            directory.mkdir()
            try:
                with tempfile.TemporaryDirectory(prefix='rpce-source-') as work:
                    trial(binary, Path(work).resolve(), directory, source, arm, CASES[offset:] + CASES[:offset], row)
            except (OSError, ValueError, RuntimeError, KeyError, subprocess.TimeoutExpired) as error:
                row['error'] = str(error)[:350]
            (directory / 'result.json').write_text(json.dumps(row, indent=2))
            rows.append({k: v for k, v in row.items() if k not in ('scouts', 'oracle')})
            print(rows[-1], flush=True)
        if pair == 0 and not all(r['correct'] for r in rows):
            raise SystemExit('warm-up failed; inspect result.json before spending more quota')
    if digest != hashlib.sha256(binary.read_bytes()).hexdigest():
        raise SystemExit('binary changed during benchmark')
    summary = dict(worker=WORKER, brain=BRAIN, source_sha256=hashlib.sha256(source.encode()).hexdigest(),
                   binary_sha256=digest, runs=rows)
    for arm in ARMS:
        passed = [r for r in rows if r['arm'] == arm and r['pair'] and r['correct']]
        summary[arm] = dict(correct=len(passed), trials=args.pairs)
        if len(passed) == args.pairs:
            for key in ('wall_s', 'scout_s', 'input_tokens', 'output_tokens'):
                values = [r[key] for r in passed]
                summary[arm][key] = dict(median=median(values), low=min(values), high=max(values))
        print(arm, summary[arm])
    (output / 'summary.json').write_text(json.dumps(summary, indent=2))
    return int(not all(r['correct'] for r in rows))


if __name__ == '__main__':
    raise SystemExit(main())
