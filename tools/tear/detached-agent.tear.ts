import { assert, choice, expect, host, test, type Choice } from "@anomaly/tear/mbt";
import { chmodSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const THIS_DIR = fileURLToPath(new URL(".", import.meta.url));
const REPO_ROOT = resolve(THIS_DIR, "../..");
const BINARY_PATH = join(REPO_ROOT, "rpce-blood");

type AgentAction =
  | { op: "start_fast"; slot: number }
  | { op: "start_slow"; slot: number }
  | { op: "steer_detached"; slot: number }
  | { op: "cancel"; slot: number }
  | { op: "poll"; slot: number }
  | { op: "wait_short"; slot: number };

interface AgentReply {
  op: AgentAction["op"];
  slot: number;
  exitCode: number;
  signal: string | null;
  status: string | null;
  sessionId: string | null;
  rawSessionId: string | null;
  stdout: string;
  stderr: string;
}

interface AgentSnap {
  indexValidJson: boolean;
  indexError: string | null;
  sessionsValidJson: boolean;
  sessionsError: string | null;
  statusesBySlot: Record<number, string>;
  statusesBySid: Record<string, string>;
  cancelLeakFiles: string[];
}

interface AgentState {
  startedSlots: number[];
  /** Sessions cancelled in a round that did NOT also contain a concurrent `steer_detached` on the same session. */
  cancelledSids: string[];
  /** Step in which each session was cancelled. */
  cancelledAt: Record<string, number>;
  crashes: string[];
  cancelResurrections: { sid: string; step: number; status: string }[];
  seenOps: AgentAction["op"][];
  stepSteeredSlots: number[];
  lastStep: number;
}

interface AgentApp {
  stateDir: string;
  binDir: string;
  shimPath: string;
  markerDir: string;
  slotToSid: Map<number, string>;
  cancelMarkers: Map<number, string>;
}

interface ExecResult {
  exitCode: number;
  signal: string | null;
  stdout: string;
  stderr: string;
}

async function runRpce(app: AgentApp, args: string[]): Promise<ExecResult> {
  const proc = Bun.spawn([BINARY_PATH, ...args], {
    cwd: REPO_ROOT,
    env: {
      ...process.env,
      REPOPROMPT_STATE_DIR: app.stateDir,
      REPOPROMPT_MCP_WORKING_DIRS: REPO_ROOT,
      REPOPROMPT_CODEX_COMMAND: app.shimPath,
      PATH: `${app.binDir}:${process.env.PATH ?? ""}`,
    },
    stdin: "ignore",
    stdout: "pipe",
    stderr: "pipe",
  });

  const [stdout, stderr, exitCode] = await Promise.all([
    new Response(proc.stdout).text(),
    new Response(proc.stderr).text(),
    proc.exited,
  ]);

  return {
    exitCode,
    signal: proc.signalCode !== null && proc.signalCode !== undefined ? String(proc.signalCode) : null,
    stdout,
    stderr,
  };
}

function isCrash(res: ExecResult): boolean {
  if (res.signal !== null) return true;
  if (res.exitCode >= 128 || res.exitCode < 0) return true;
  const combined = `${res.stdout}\n${res.stderr}`.toLowerCase();
  return (
    combined.includes("panic") ||
    combined.includes("segmentation fault") ||
    combined.includes("abort")
  );
}

function parseJsonStatus(raw: string): { status: string | null; sessionId: string | null } {
  try {
    const obj = JSON.parse(raw) as { status?: string; session_id?: string };
    return {
      status: typeof obj.status === "string" ? obj.status : null,
      sessionId: typeof obj.session_id === "string" ? obj.session_id : null,
    };
  } catch {
    return { status: null, sessionId: null };
  }
}

async function execAgentAction(app: AgentApp, action: AgentAction): Promise<AgentReply> {
  const existingSid = app.slotToSid.get(action.slot);
  switch (action.op) {
    case "start_fast": {
      const payload = JSON.stringify({
        op: "start",
        model_id: "codexExec:gpt-5.3-codex",
        session_name: `tear-fast-${action.slot}`,
        message: `FAST_TASK:${action.slot}`,
        detach: true,
        timeout: 15,
      });
      const res = await runRpce(app, ["--raw-json", "-c", "agent_run", "-j", payload]);
      const parsed = parseJsonStatus(res.stdout);
      if (parsed.sessionId) {
        app.slotToSid.set(action.slot, parsed.sessionId);
      }
      return {
        op: action.op,
        slot: action.slot,
        ...res,
        status: parsed.status,
        sessionId: parsed.sessionId ? "<uuid>" : null,
        rawSessionId: parsed.sessionId,
        stdout: res.stdout.slice(0, 160),
      };
    }

    case "start_slow": {
      const leakPath = join(app.markerDir, `cancel-leak-slot-${action.slot}.txt`);
      if (existsSync(leakPath)) {
        rmSync(leakPath, { force: true });
      }
      app.cancelMarkers.set(action.slot, leakPath);
      const payload = JSON.stringify({
        op: "start",
        model_id: "codexExec:gpt-5.3-codex",
        session_name: `tear-slow-${action.slot}`,
        message: `SLOW_TASK:${leakPath}`,
        detach: true,
        timeout: 15,
      });
      const res = await runRpce(app, ["--raw-json", "-c", "agent_run", "-j", payload]);
      const parsed = parseJsonStatus(res.stdout);
      if (parsed.sessionId) {
        app.slotToSid.set(action.slot, parsed.sessionId);
      }
      return {
        op: action.op,
        slot: action.slot,
        ...res,
        status: parsed.status,
        sessionId: parsed.sessionId ? "<uuid>" : null,
        rawSessionId: parsed.sessionId,
        stdout: res.stdout.slice(0, 160),
      };
    }

    case "steer_detached": {
      if (!existingSid) {
        return {
          op: action.op,
          slot: action.slot,
          exitCode: 0,
          signal: null,
          status: "skipped",
          sessionId: null,
          rawSessionId: null,
          stdout: "",
          stderr: "",
        };
      }
      const payload = JSON.stringify({
        op: "steer",
        session_id: existingSid,
        message: `FAST_TASK:steer-${action.slot}`,
        wait: false,
      });
      const res = await runRpce(app, ["--raw-json", "-c", "agent_run", "-j", payload]);
      const parsed = parseJsonStatus(res.stdout);
      return {
        op: action.op,
        slot: action.slot,
        ...res,
        status: parsed.status,
        sessionId: parsed.sessionId ? "<uuid>" : null,
        rawSessionId: parsed.sessionId ?? existingSid,
        stdout: res.stdout.slice(0, 160),
      };
    }

    case "cancel": {
      if (!existingSid) {
        return {
          op: action.op,
          slot: action.slot,
          exitCode: 0,
          signal: null,
          status: "skipped",
          sessionId: null,
          rawSessionId: null,
          stdout: "",
          stderr: "",
        };
      }
      const payload = JSON.stringify({
        op: "cancel",
        session_id: existingSid,
      });
      const res = await runRpce(app, ["--raw-json", "-c", "agent_run", "-j", payload]);
      const parsed = parseJsonStatus(res.stdout);
      return {
        op: action.op,
        slot: action.slot,
        ...res,
        status: parsed.status,
        sessionId: parsed.sessionId ? "<uuid>" : null,
        rawSessionId: parsed.sessionId ?? existingSid,
        stdout: res.stdout.slice(0, 160),
      };
    }

    case "poll": {
      if (!existingSid) {
        return {
          op: action.op,
          slot: action.slot,
          exitCode: 0,
          signal: null,
          status: "skipped",
          sessionId: null,
          rawSessionId: null,
          stdout: "",
          stderr: "",
        };
      }
      const payload = JSON.stringify({
        op: "poll",
        session_id: existingSid,
      });
      const res = await runRpce(app, ["--raw-json", "-c", "agent_run", "-j", payload]);
      const parsed = parseJsonStatus(res.stdout);
      return {
        op: action.op,
        slot: action.slot,
        ...res,
        status: parsed.status,
        sessionId: parsed.sessionId ? "<uuid>" : null,
        rawSessionId: parsed.sessionId ?? existingSid,
        stdout: res.stdout.slice(0, 160),
      };
    }

    case "wait_short": {
      if (!existingSid) {
        return {
          op: action.op,
          slot: action.slot,
          exitCode: 0,
          signal: null,
          status: "skipped",
          sessionId: null,
          rawSessionId: null,
          stdout: "",
          stderr: "",
        };
      }
      const payload = JSON.stringify({
        op: "wait",
        session_id: existingSid,
        timeout: 1,
      });
      const res = await runRpce(app, ["--raw-json", "-c", "agent_run", "-j", payload]);
      const parsed = parseJsonStatus(res.stdout);
      return {
        op: action.op,
        slot: action.slot,
        ...res,
        status: parsed.status,
        sessionId: parsed.sessionId ? "<uuid>" : null,
        rawSessionId: parsed.sessionId ?? existingSid,
        stdout: res.stdout.slice(0, 160),
      };
    }
  }
}

const agentHost = host<AgentApp, AgentAction, AgentReply, AgentSnap>({
  open(ctx) {
    const stateDir = join(ctx.dataDir, "rpce-agent-state");
    const binDir = join(ctx.dataDir, "bin");
    const markerDir = join(ctx.dataDir, "markers");
    mkdirSync(stateDir, { recursive: true });
    mkdirSync(binDir, { recursive: true });
    mkdirSync(markerDir, { recursive: true });

    const shimPath = join(binDir, "codex");
    writeFileSync(
      shimPath,
      [
        "#!/usr/bin/env python3",
        "import json, sys, time",
        "prompt = sys.stdin.read().strip()",
        "if prompt.startswith('SLOW_TASK:'):",
        "    target = prompt.split(':', 1)[1].strip()",
        "    time.sleep(0.9)",
        "    with open(target, 'a') as f:",
        "        f.write('done\\n')",
        "    print(json.dumps({'thread_id': 'tear-slow', 'type': 'item.completed', 'item': {'type': 'agent_message', 'text': 'SLOW_OK'}}))",
        "else:",
        "    time.sleep(0.15)",
        "    print(json.dumps({'thread_id': 'tear-fast', 'type': 'item.completed', 'item': {'type': 'agent_message', 'text': 'FAST_OK'}}))",
        "",
      ].join("\n"),
      "utf8",
    );
    chmodSync(shimPath, 0o755);

    return {
      stateDir,
      binDir,
      shimPath,
      markerDir,
      slotToSid: new Map<number, string>(),
      cancelMarkers: new Map<number, string>(),
    };
  },

  act(app, action) {
    return execAgentAction(app, action);
  },

  round(app, actions) {
    return Promise.all(actions.map((action) => execAgentAction(app, action)));
  },

  observe(app): AgentSnap {
    const indexPath = join(app.stateDir, "agents", "index.json");
    let indexValidJson = true;
    let indexError: string | null = null;
    if (existsSync(indexPath)) {
      try {
        JSON.parse(readFileSync(indexPath, "utf8"));
      } catch (err) {
        indexValidJson = false;
        indexError = err instanceof Error ? err.message : String(err);
      }
    }

    let sessionsValidJson = true;
    let sessionsError: string | null = null;
    const statusesBySlot: Record<number, string> = {};
    const statusesBySid: Record<string, string> = {};
    for (const [slot, sid] of app.slotToSid.entries()) {
      const sp = join(app.stateDir, "agents", "sessions", `${sid}.json`);
      if (!existsSync(sp)) {
        sessionsValidJson = false;
        sessionsError = `missing session file ${sid}.json`;
        continue;
      }
      try {
        const parsed = JSON.parse(readFileSync(sp, "utf8")) as { status?: string };
        const st = typeof parsed.status === "string" ? parsed.status : "unknown";
        statusesBySlot[slot] = st;
        statusesBySid[sid] = st;
      } catch (err) {
        sessionsValidJson = false;
        sessionsError = err instanceof Error ? err.message : String(err);
      }
    }

    const cancelLeakFiles: string[] = [];
    for (const [, p] of app.cancelMarkers.entries()) {
      if (existsSync(p)) {
        cancelLeakFiles.push(p);
      }
    }

    return {
      indexValidJson,
      indexError,
      sessionsValidJson,
      sessionsError,
      statusesBySlot,
      statusesBySid,
      cancelLeakFiles,
    };
  },

  async close(app) {
    // Clean up any still-running background workers before removing temp state.
    for (const sid of app.slotToSid.values()) {
      await runRpce(app, [
        "--raw-json",
        "-c",
        "agent_run",
        "-j",
        JSON.stringify({ op: "cancel", session_id: sid }),
      ]);
    }
    if (app.stateDir.startsWith(tmpdir()) || app.stateDir.includes("tear")) {
      rmSync(app.stateDir, { recursive: true, force: true });
      rmSync(app.binDir, { recursive: true, force: true });
      rmSync(app.markerDir, { recursive: true, force: true });
    }
  },
});

export default test<AgentAction, AgentState, { agent: typeof agentHost }>({
  id: "detached-agent-lifecycle",
  description: "Concurrent detached agent_run start, steer, poll, wait, and cancel races against shared state",
  maxSteps: 8,
  concurrency: 2,
  hosts: { agent: agentHost },
  cover: {
    start_fast: 5,
    start_slow: 5,
    steer_detached: 5,
    cancel: 5,
    poll: 5,
    wait_short: 5,
  },
  state: () => ({
    startedSlots: [],
    cancelledSids: [],
    cancelledAt: {},
    crashes: [],
    cancelResurrections: [],
    seenOps: [],
    stepSteeredSlots: [],
    lastStep: -1,
  }),
  choices(w): Choice<AgentAction>[] {
    const out: Choice<AgentAction>[] = [
      choice<AgentAction>({ op: "start_fast", slot: 0 }, 3),
      choice<AgentAction>({ op: "start_slow", slot: 1 }, 3),
    ];
    if (w.state.startedSlots.includes(0)) {
      out.push(choice<AgentAction>({ op: "steer_detached", slot: 0 }, 3));
      out.push(choice<AgentAction>({ op: "poll", slot: 0 }, 3));
      out.push(choice<AgentAction>({ op: "wait_short", slot: 0 }, 3));
      out.push(choice<AgentAction>({ op: "cancel", slot: 0 }, 2));
    }
    if (w.state.startedSlots.includes(1)) {
      out.push(choice<AgentAction>({ op: "cancel", slot: 1 }, 4));
      out.push(choice<AgentAction>({ op: "poll", slot: 1 }, 3));
      out.push(choice<AgentAction>({ op: "wait_short", slot: 1 }, 2));
    }
    return out;
  },
  act(w, action) {
    if (w.step !== w.state.lastStep) {
      w.state.lastStep = w.step;
      w.state.stepSteeredSlots = [];
    }
    if (!w.state.seenOps.includes(action.op)) {
      w.state.seenOps.push(action.op);
    }
    if (action.op === "start_fast" || action.op === "start_slow") {
      if (!w.state.startedSlots.includes(action.slot)) {
        w.state.startedSlots.push(action.slot);
      }
    }
    if (action.op === "steer_detached") {
      if (!w.state.stepSteeredSlots.includes(action.slot)) {
        w.state.stepSteeredSlots.push(action.slot);
      }
    }
    w.hosts.agent.send(action);
  },
  reply(w, sent, rawReply) {
    const reply = rawReply as AgentReply;
    if (isCrash(reply)) {
      w.state.crashes.push(
        `step ${sent.step} ${reply.op}: exit=${reply.exitCode} signal=${reply.signal} stderr=${reply.stderr.slice(0, 200)}`,
      );
    }
    const sid = reply.rawSessionId;
    if (reply.op === "steer_detached" && reply.exitCode === 0 && sid) {
      // Explicit steer reactivates a session by design; clear any prior cancelled record for this exact sid.
      w.state.cancelledSids = w.state.cancelledSids.filter((s) => s !== sid);
      // A concurrent poll may observe the new turn before the successful steer reply arrives.
      w.state.cancelResurrections = w.state.cancelResurrections.filter(
        (event) => event.sid !== sid || event.step !== sent.step,
      );
    }
    if (
      reply.op === "cancel" &&
      reply.exitCode === 0 &&
      reply.status === "cancelled" &&
      sid &&
      !w.state.stepSteeredSlots.includes(reply.slot)
    ) {
      if (!w.state.cancelledSids.includes(sid)) {
        w.state.cancelledSids.push(sid);
        w.state.cancelledAt[sid] = sent.step;
      }
    }
    if (
      (reply.op === "poll" || reply.op === "wait_short") &&
      sid &&
      w.state.cancelledSids.includes(sid) &&
      // A poll that ran at the same time as the cancel may have read the status just before it.
      (w.state.cancelledAt[sid] ?? sent.step) < sent.step &&
      reply.status !== null &&
      reply.status !== "cancelled" &&
      reply.status !== "skipped"
    ) {
      w.state.cancelResurrections.push({ sid, step: sent.step, status: reply.status });
    }
  },
  check(w) {
    const snap = w.snapshots.agent;

    for (const op of w.state.seenOps) {
      w.collect(op);
    }

    assert(
      snap.indexValidJson,
      "valid-agent-index-json",
      `agents/index.json corrupted: ${snap.indexError ?? "unknown"}`,
    );

    assert(
      snap.sessionsValidJson,
      "valid-agent-sessions-json",
      `agents/sessions/*.json corrupted: ${snap.sessionsError ?? "unknown"}`,
    );

    const resurrections = w.state.cancelResurrections.map(
      ({ step, status }) => `step ${step} sid=<uuid> resurrected after cancel to status=${status}`,
    );
    expect(resurrections, "cancelled-never-resurrected").toEqual([]);
    expect(w.state.crashes, "zero-crashes").toEqual([]);
  },
});
