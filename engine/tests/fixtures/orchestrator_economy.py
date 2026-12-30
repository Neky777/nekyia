"""Offline comparison of local waits. No agents or provider calls.
Run from engine with python3 tests/fixtures/orchestrator_economy.py [bin-dir].
Use --baseline for pre-sprint binaries. Compare observed tool replies and
payload sizes, never infer inference cost from the size of JSON.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time
import uuid

COUNT = 7
MODES = ('coordinate', 'develop')


def lead_cases():
    """Return every harness/mode advertised as a lead in harnesses.json."""
    harnesses = Path(__file__).resolve().parents[2] / 'harnesses.json'
    rows = json.loads(harnesses.read_text())
    cases = [(row['kind'], mode) for row in rows for mode in MODES
             if mode in row.get('lead', [])]
    assert cases
    return cases


def lead_wait(binaries, base, env, baseline, harness, mode):
    """Stagger the same seven private fixture reports for each bridge."""
    state = base / 'team'
    state.mkdir(mode=0o700)
    leader = str(uuid.uuid4())
    cfg = dict(root=str(base), state=str(state), leader=leader, mode=mode,
               harness=harness, profiles={'agentastic': '/usr/bin/false'}, isolated=False)
    ids = [f'{i:024x}' for i in range(1, COUNT + 1)]
    process = subprocess.Popen([binaries / 'nekyia-team', 'stdio', json.dumps(cfg)],
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE, cwd=base, env=env)
    counter = 0

    def rpc(method, params):
        nonlocal counter
        counter += 1
        msg = dict(jsonrpc='2.0', id=counter, method=method, params=params)
        process.stdin.write(json.dumps(msg).encode() + b'\n')
        process.stdin.flush()
        response = json.loads(process.stdout.readline())
        assert response['id'] == counter and 'error' not in response
        return response['result']

    def save(worker, done):
        record = dict(id=worker, leader=leader, status='idle' if done else 'running',
                      task='never include private task', report='x' * 1024 if done else '')
        staged = state / '.tmp'
        staged.write_text(json.dumps(record))
        staged.replace(state / (worker + '.json'))

    def complete():
        for worker in ids:
            time.sleep(0.48)
            save(worker, True)

    try:
        rpc('initialize', {})
        for worker in ids:
            save(worker, False)
        thread = threading.Thread(target=complete)
        thread.start()
        pending = set(ids)
        replies = size = 0
        args = {'timeout_ms': 8000}
        if not baseline:
            args['until'] = 'decision'
        while pending:
            args['ids'] = sorted(pending)
            result = rpc('tools/call', dict(name='sleep_until_update', arguments=args))
            payload = result['content'][0]['text']
            assert not result.get('isError') and 'never include' not in payload
            size += len(payload.encode())
            replies += 1
            reply = json.loads(payload)
            assert reply['reason'] == 'event' and reply['events']
            for event in reply['events']:
                assert event['status'] == 'idle' and event['truncated']
                pending.remove(event['id'])
            args['cursor'] = reply['cursor']
        thread.join()
        return {'wait_replies': replies, 'tool_text_bytes': size}
    finally:
        process.stdin.close()
        process.wait(timeout=5)


def shift(binaries, base, env):
    """Execute the real scheduler with one synthetic six-hour wave."""
    jobs = [dict(id=f'job{i}', paths=[f'file{i}'], timeout_secs=22000,
                 executor=dict(kind='simulate', outcomes=[dict(kind='success', after_secs=21600)]))
            for i in range(COUNT)]
    plan = dict(version=1, run_id='economy', task='offline wait', project_root=str(base),
                deadline_after_secs=28800, concurrency=COUNT, work_limit=COUNT, jobs=jobs,
                git=dict(isolated=False, integrate=False))
    plan_file = base / 'plan.json'
    plan_file.write_text(json.dumps(plan))
    target = base / 'state'
    subprocess.run([binaries / 'nekyia-night-shift', 'run', '--plan', plan_file,
                    '--state', target, '--now', '1000'], cwd=base, env=env,
                   stdout=subprocess.DEVNULL, timeout=40, check=True)
    state = json.loads((target / 'run.json').read_text())
    stats = state['stats']
    assert state['phase'] == 'completed' and state['finished_at'] == 22600
    assert stats['dispatches'] == COUNT and stats['peak_concurrency'] == COUNT
    assert stats['model_turns'] == 0
    return {'local_wakeups': stats['idle_wakeups_without_model'], 'simulated_jobs': COUNT}


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('bin_dir', type=Path, nargs='?', default=Path('target/debug'))
    parser.add_argument('--baseline', action='store_true')
    options = parser.parse_args()
    bins = options.bin_dir.resolve()
    os.umask(0o077)
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory).resolve()
        environment = dict(HOME=str(root), TMPDIR=str(root), PATH='/usr/bin:/bin')
        cases = lead_cases()
        leads = {}
        wait_replies = tool_text_bytes = 0
        for harness, mode in cases:
            case_root = root / f'{harness}-{mode}'
            case_root.mkdir(mode=0o700)
            measured = lead_wait(bins, case_root, environment, options.baseline,
                                 harness, mode)
            wait_replies += measured['wait_replies']
            tool_text_bytes += measured['tool_text_bytes']
            leads.setdefault(harness, {})[mode] = dict(
                harness=harness, mode=mode, **measured)
        synthetic = shift(bins, root, environment)
        reference = leads['codex']['coordinate']
        measurements = {'leads': leads,
                        'wait_replies': reference['wait_replies'],
                        'tool_text_bytes': reference['tool_text_bytes'],
                        'total_wait_replies': wait_replies,
                        'total_tool_text_bytes': tool_text_bytes,
                        **synthetic}
        print(json.dumps(measurements))
        if not options.baseline:
            for modes in leads.values():
                for measured in modes.values():
                    assert measured['wait_replies'] == 1
            assert synthetic['local_wakeups'] == 1
            assert synthetic['simulated_jobs'] == COUNT
