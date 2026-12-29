"""Run the embedded engine through the public agent API without a live account."""
import json
import os
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path


class Go(BaseHTTPRequestHandler):
    def do_POST(self):
        request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        assert self.path == '/v1/chat/completions'
        assert request['model'] == 'deepseek-v4.1-flash'
        assert self.headers['Authorization'] == 'Bearer offline-smoke'
        sessions.append(self.headers['x-opencode-session'])
        if len(sessions) > 1:
            assert any(m.get('role') == 'assistant' and m['content'] == 'FIRST' for m in request['messages'])
        if len(sessions) == 3:
            self.send_response(429)
            self.send_header('Retry-After', '1')
            self.end_headers()
            return
        answer = 'FIRST' if len(sessions) == 1 else 'RESUMED'
        event = {'choices': [{'index': 0, 'delta': {'content': answer}, 'finish_reason': 'stop'}]}
        if len(sessions) == 2:
            args = {'action': 'run', 'command': 'echo first; sleep 0.1; echo last; printf x >> marker'}
            call = {'index': 0, 'id': 'call1', 'type': 'function',
                    'function': {'name': 'shell', 'arguments': json.dumps(args)}}
            event = {'choices': [{'index': 0, 'delta': {'tool_calls': [call]}, 'finish_reason': 'tool_calls'}]}
        if len(sessions) == 4:
            tool_results.append(json.loads(request['messages'][-1]['content']))
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        self.wfile.write(f'data: {json.dumps(event)}\n\ndata: [DONE]\n\n'.encode())


def run(**args):
    output = subprocess.check_output([binary, '--raw-json', '-c', 'agent_run', '-j', json.dumps(args)],
                                     cwd=work, env=env, timeout=20)
    result = json.loads(output)
    assert result['status'] == 'completed', result
    return result['session']


binary = Path(sys.argv[1]).resolve()
sessions = []
tool_results = []
with tempfile.TemporaryDirectory() as work, HTTPServer(('127.0.0.1', 0), Go) as server:
    # Fail if the provider resolves an external FX executable on PATH.
    (Path(work) / 'fx-blood').symlink_to('/usr/bin/false')
    env = dict(PATH=work + os.pathsep + os.environ['PATH'], HOME=work, REPOPROMPT_STATE_DIR=work + '/state',
               OPENCODE_API_KEY='offline-smoke', OPENCODE_GO_BASE_URL=f'http://127.0.0.1:{server.server_port}/v1')
    threading.Thread(target=server.serve_forever, daemon=True).start()
    first = run(op='start', model_id='fxBlood:opencode-go/deepseek-v4.1-flash', message='first', timeout=10)
    assert first['last_assistant_message'] == 'FIRST'
    second = run(op='steer', session_id=first['session_id'], message='next', wait=True, timeout_seconds=10)
    assert second['last_assistant_message'] == 'RESUMED'
    assert sessions == [first['session_id']] * 4, sessions
    assert (Path(work) / 'marker').read_text() == 'x'
    assert tool_results[0]['output_delta'] == 'first\nlast\n', tool_results
    server.shutdown()
