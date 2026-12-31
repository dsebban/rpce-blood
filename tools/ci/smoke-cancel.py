#!/usr/bin/env python3
"""Cancelled MCP tool calls stop, get no reply, and do not block later requests.

usage: tools/ci/smoke-cancel.py [<rpce-blood-bin>]
"""
import json
import os
import pathlib
import queue
import subprocess
import sys
import tempfile
import threading
import time

BIN = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "./rpce-blood")
SLOW_SECONDS = 20
PROMPT_SECONDS = 5


def fail(message):
    sys.exit(f"  [FAIL] cancel: {message}")


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def wait_for(what, check, seconds=PROMPT_SECONDS):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        value = check()
        if value:
            return value
        time.sleep(0.02)
    fail(f"timed out waiting for {what}")


class Server:
    def __init__(self, root):
        self.pid_file = root / "slow.pid"
        slow = root / "slow-cli"
        # Records its PID, then hangs like a model CLI that is still thinking.
        slow.write_text(f'#!/bin/sh\necho $$ > "{self.pid_file}"\nexec sleep {SLOW_SECONDS}\n')
        slow.chmod(0o755)
        repo = root / "repo"
        repo.mkdir()
        (repo / "a.txt").write_text("hello\n")
        env = {k: v for k, v in os.environ.items() if not k.startswith("REPOPROMPT_")}
        env.update(
            REPOPROMPT_STATE_DIR=str(root / "state"),
            REPOPROMPT_MCP_WORKING_DIRS=str(repo),
            REPOPROMPT_CLAUDE_COMMAND=str(slow),
            REPOPROMPT_HEMO_COMMAND=str(slow),
        )
        self.proc = subprocess.Popen(
            [BIN, "--backend", "headless"], cwd=repo, env=env, text=True, bufsize=1,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        self.replies = queue.Queue()
        self.seen = []
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.proc.stdout:
            self.replies.put(json.loads(line))

    def send(self, method, params=None, id=None):
        message = {"jsonrpc": "2.0", "method": method, "params": params or {}}
        if id is not None:
            message["id"] = id
        self.proc.stdin.write(json.dumps(message) + "\n")

    def call(self, id, tool, **arguments):
        self.send("tools/call", {"name": tool, "arguments": arguments}, id)

    def cancel(self, id):
        self.send("notifications/cancelled", {"requestId": id, "reason": "smoke"})

    def reply(self, id, seconds=PROMPT_SECONDS):
        deadline = time.monotonic() + seconds
        while True:
            try:
                got = self.replies.get(timeout=max(0.01, deadline - time.monotonic()))
            except queue.Empty:
                fail(f"no reply to request {id!r} within {seconds}s")
            self.seen.append(got.get("id"))
            if got.get("id") == id:
                return got

    def slow_pid(self):
        def read():
            text = self.pid_file.read_text().strip() if self.pid_file.exists() else ""
            return int(text) if text else None

        pid = wait_for("the slow CLI to start", read)
        self.pid_file.unlink()
        return pid


def main():
    with tempfile.TemporaryDirectory() as tmp:
        server = Server(pathlib.Path(tmp).resolve())
        try:
            server.send(
                "initialize",
                {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "smoke-cancel", "version": "1.0"}},
                id=0,
            )
            server.reply(0)
            server.send("notifications/initialized")

            # A running call: its child dies, and the next request is answered promptly.
            server.call(1, "ask_oracle", message="hi", model="claudeCode:slow", new_chat=True)
            pid = server.slow_pid()
            server.cancel(1)
            server.send("ping", id=2)
            server.reply(2)
            wait_for("the cancelled CLI to exit", lambda: not alive(pid))

            # The surf browser is stopped the same way.
            server.call(20, "ask_oracle", message="hi", model="surf/gemini-4-neon-high", new_chat=True)
            pid = server.slow_pid()
            server.cancel(20)
            wait_for("the cancelled browser to exit", lambda: not alive(pid))

            # A queued call never starts. A string id is not the integer id with the same digits.
            server.call(3, "ask_oracle", message="hi", model="claudeCode:slow", new_chat=True)
            pid = server.slow_pid()
            server.call(4, "file_actions", action="create", path="queued.txt", content="x")
            server.call("4", "read_file", path="a.txt")
            server.cancel(4)
            server.cancel(3)
            if "hello" not in json.dumps(server.reply("4")):
                fail("the request after a cancelled one returned the wrong result")
            wait_for("the second cancelled CLI to exit", lambda: not alive(pid))
            if (pathlib.Path(tmp) / "repo" / "queued.txt").exists():
                fail("a call cancelled while queued still ran")

            # Waiting on an agent stops too. Late and unknown cancellations change nothing.
            server.call(5, "agent_run", op="start", message="hi", model_id="claudeCode:slow", detach=True)
            session = json.loads(server.reply(5)["result"]["content"][0]["text"])["session_id"]
            pid = server.slow_pid()
            server.call(6, "agent_run", op="wait", session_id=session, timeout=SLOW_SECONDS)
            time.sleep(0.3)
            server.cancel(6)
            server.cancel(5)
            server.cancel("unknown")
            server.call(7, "agent_run", op="poll", session_id=session)
            if '"running"' not in server.reply(7)["result"]["content"][0]["text"].replace("\\", ""):
                fail("cancelling a wait stopped the agent it was waiting for")
            server.call(8, "agent_run", op="cancel", session_id=session)
            server.reply(8, seconds=10)

            answered = [id for id in server.seen if id in (1, 3, 4, 6)]
            if answered:
                fail(f"cancelled requests were answered: {answered}")
            server.proc.stdin.close()
            if server.proc.wait(timeout=PROMPT_SECONDS) != 0:
                fail("the server did not exit cleanly on EOF")
        finally:
            server.proc.kill()
    print("  [OK] cancelled MCP calls stop and do not block later requests")


main()
