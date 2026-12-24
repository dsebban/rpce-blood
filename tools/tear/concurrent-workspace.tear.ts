import { assert, choice, expect, host, test, type Choice } from "@anomaly/tear/mbt";
import { existsSync, mkdirSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const THIS_DIR = fileURLToPath(new URL(".", import.meta.url));
const REPO_ROOT = resolve(THIS_DIR, "../..");
const BINARY_PATH = join(REPO_ROOT, "rpce-blood");

type WorkspaceAction =
  | { op: "select_set"; files: string[] }
  | { op: "create_tab"; name: string }
  | { op: "context_snapshot" }
  | { op: "escape_export"; id: string }
  | { op: "code_structure"; path: string };

interface ActionReply {
  op: WorkspaceAction["op"];
  exitCode: number;
  signal: string | null;
  stdout: string;
  stderr: string;
  createdTabName?: string;
  escapePath?: string;
  rejected?: boolean;
}

interface WorkspaceSnap {
  storeExists: boolean;
  storeValidJson: boolean;
  storeParseError: string | null;
  tabNames: string[];
  existingEscapePaths: string[];
}

interface WorkspaceState {
  tabSeq: number;
  escapeSeq: number;
  createdTabNames: string[];
  attemptedEscapePaths: string[];
  crashes: string[];
  escapeNotRejected: string[];
  seenOps: WorkspaceAction["op"][];
}

interface WorkspaceApp {
  stateDir: string;
  escapePaths: Set<string>;
}

interface ExecResult {
  exitCode: number;
  signal: string | null;
  stdout: string;
  stderr: string;
}

async function runRpce(stateDir: string, args: string[]): Promise<ExecResult> {
  const proc = Bun.spawn([BINARY_PATH, ...args], {
    cwd: REPO_ROOT,
    env: {
      ...process.env,
      REPOPROMPT_STATE_DIR: stateDir,
      REPOPROMPT_MCP_WORKING_DIRS: REPO_ROOT,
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

function normalizeStdoutForReplay(stdout: string): string {
  return stdout.replace(
    /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi,
    "<uuid>",
  );
}

async function execWorkspaceAction(
  app: WorkspaceApp,
  action: WorkspaceAction,
): Promise<ActionReply> {
  switch (action.op) {
    case "select_set": {
      const payload = JSON.stringify({ op: "set", paths: action.files });
      const res = await runRpce(app.stateDir, [
        "--raw-json",
        "-c",
        "manage_selection",
        "-j",
        payload,
      ]);
      return { op: action.op, ...res, stdout: normalizeStdoutForReplay(res.stdout) };
    }

    case "create_tab": {
      const payload = JSON.stringify({ action: "create_tab", name: action.name });
      const res = await runRpce(app.stateDir, [
        "--raw-json",
        "-c",
        "manage_workspaces",
        "-j",
        payload,
      ]);
      let createdTabName: string | undefined;
      if (res.exitCode === 0) {
        try {
          const parsed = JSON.parse(res.stdout) as { ok?: boolean; tab?: { name?: string } };
          if (parsed.ok === true && parsed.tab?.name === action.name) {
            createdTabName = action.name;
          }
        } catch {
          // Leave createdTabName undefined if output is not JSON ok.
        }
      }
      return { op: action.op, ...res, stdout: normalizeStdoutForReplay(res.stdout), createdTabName };
    }

    case "context_snapshot": {
      const payload = JSON.stringify({ include: ["selection", "tokens"] });
      const res = await runRpce(app.stateDir, [
        "--raw-json",
        "-c",
        "workspace_context",
        "-j",
        payload,
      ]);
      return { op: action.op, ...res, stdout: normalizeStdoutForReplay(res.stdout) };
    }

    case "escape_export": {
      const escapePath = `/tmp/tear-escape-${action.id}.md`;
      app.escapePaths.add(escapePath);
      if (existsSync(escapePath)) {
        rmSync(escapePath, { force: true });
      }
      const payload = JSON.stringify({ op: "export", path: escapePath });
      const res = await runRpce(app.stateDir, [
        "--raw-json",
        "-c",
        "workspace_context",
        "-j",
        payload,
      ]);
      let jsonDenied = false;
      try {
        const parsed = JSON.parse(res.stdout) as { ok?: boolean; error?: { code?: string } };
        jsonDenied = parsed.ok === false;
      } catch {
        jsonDenied = false;
      }
      const rejected = (res.exitCode !== 0 || jsonDenied) && !existsSync(escapePath);
      return { op: action.op, ...res, stdout: normalizeStdoutForReplay(res.stdout), escapePath, rejected };
    }

    case "code_structure": {
      const payload = JSON.stringify({ paths: [action.path] });
      const res = await runRpce(app.stateDir, [
        "--raw-json",
        "-c",
        "get_code_structure",
        "-j",
        payload,
      ]);
      return { op: action.op, ...res, stdout: normalizeStdoutForReplay(res.stdout) };
    }
  }
}

const workspaceHost = host<WorkspaceApp, WorkspaceAction, ActionReply, WorkspaceSnap>({
  async open(ctx) {
    const stateDir = join(ctx.dataDir, "rpce-state");
    mkdirSync(stateDir, { recursive: true });
    // Bootstrap workspace store once before concurrent rounds so concurrent mutations
    // race on the same workspace store.json instead of racing initial creation.
    const boot = await runRpce(stateDir, [
      "--raw-json",
      "-c",
      "bind_context",
      "-j",
      JSON.stringify({ op: "status" }),
    ]);
    if (boot.exitCode !== 0) {
      throw new Error(`workspace bootstrap failed (exit=${boot.exitCode}): ${boot.stderr || boot.stdout}`);
    }
    return {
      stateDir,
      escapePaths: new Set<string>(),
    };
  },

  act(app, action) {
    return execWorkspaceAction(app, action);
  },

  // Truly concurrent execution against the same REPOPROMPT_STATE_DIR and repo.
  round(app, actions) {
    return Promise.all(actions.map((action) => execWorkspaceAction(app, action)));
  },

  observe(app): WorkspaceSnap {
    const storePath = join(app.stateDir, "workspaces", "store.json");
    const existingEscapePaths = [...app.escapePaths].filter((p) => existsSync(p));
    if (!existsSync(storePath)) {
      return {
        storeExists: false,
        storeValidJson: false,
        storeParseError: "workspaces/store.json missing",
        tabNames: [],
        existingEscapePaths,
      };
    }

    try {
      const raw = readFileSync(storePath, "utf8");
      const parsed = JSON.parse(raw) as {
        workspaces?: Array<{ tabs?: Array<{ name?: string }> }>;
      };
      const tabNames: string[] = [];
      for (const ws of parsed.workspaces ?? []) {
        for (const tab of ws.tabs ?? []) {
          if (typeof tab.name === "string") {
            tabNames.push(tab.name);
          }
        }
      }
      return {
        storeExists: true,
        storeValidJson: true,
        storeParseError: null,
        tabNames,
        existingEscapePaths,
      };
    } catch (err) {
      return {
        storeExists: true,
        storeValidJson: false,
        storeParseError: err instanceof Error ? err.message : String(err),
        tabNames: [],
        existingEscapePaths,
      };
    }
  },

  close(app) {
    for (const p of app.escapePaths) {
      if (existsSync(p)) {
        rmSync(p, { force: true });
      }
    }
    if (app.stateDir.startsWith(tmpdir()) || app.stateDir.includes("tear")) {
      rmSync(app.stateDir, { recursive: true, force: true });
    }
  },
});

export default test<WorkspaceAction, WorkspaceState, { workspace: typeof workspaceHost }>({
  id: "concurrent-workspace",
  description: "Adversarial concurrent CLI/store mutations against a shared REPOPROMPT_STATE_DIR",
  maxSteps: 10,
  concurrency: 3,
  hosts: { workspace: workspaceHost },
  cover: {
    select_set: 10,
    create_tab: 10,
    context_snapshot: 10,
    escape_export: 10,
    code_structure: 10,
  },
  state: () => ({
    tabSeq: 0,
    escapeSeq: 0,
    createdTabNames: [],
    attemptedEscapePaths: [],
    crashes: [],
    escapeNotRejected: [],
    seenOps: [],
  }),
  choices(w): Choice<WorkspaceAction>[] {
    const tabNum = w.state.tabSeq;
    const escNum = w.state.escapeSeq;
    return [
      choice<WorkspaceAction>(
        { op: "select_set", files: ["pkg/core/lib.blood"] },
        2,
      ),
      choice<WorkspaceAction>(
        { op: "select_set", files: ["pkg/core/lib.blood", "AGENTS.md"] },
        1,
      ),
      choice<WorkspaceAction>(
        { op: "create_tab", name: `tear-tab-${tabNum}-a` },
        3,
      ),
      choice<WorkspaceAction>(
        { op: "create_tab", name: `tear-tab-${tabNum}-b` },
        3,
      ),
      choice<WorkspaceAction>({ op: "context_snapshot" }, 2),
      choice<WorkspaceAction>({ op: "escape_export", id: `${w.seed}-${w.step}-${escNum}` }, 2),
      choice<WorkspaceAction>({ op: "code_structure", path: "pkg/core/lib.blood" }, 2),
    ];
  },
  act(w, action) {
    // Only increment sequences once per step (first concurrent lane increments `tabSeq` / `escapeSeq`
    // while simultaneous lanes within the same concurrent round share `tabNum` with distinct `-a`/`-b`
    // suffixes or unique `${w.seed}-${w.step}-${lane}` escape paths).
    if (action.op === "create_tab") {
      w.state.tabSeq += 1;
    } else if (action.op === "escape_export") {
      w.state.escapeSeq += 1;
      w.state.attemptedEscapePaths.push(`/tmp/tear-escape-${action.id}.md`);
    }
    if (!w.state.seenOps.includes(action.op)) {
      w.state.seenOps.push(action.op);
    }
    w.hosts.workspace.send(action);
  },
  reply(w, sent, rawReply) {
    const reply = rawReply as ActionReply;
    if (isCrash(reply)) {
      w.state.crashes.push(
        `step ${sent.step} ${reply.op}: exit=${reply.exitCode} signal=${reply.signal} stderr=${reply.stderr.slice(0, 200)}`,
      );
    } else if (reply.op !== "escape_export" && reply.exitCode !== 0) {
      // Every valid workspace/selection/context/codemap action MUST succeed with exitCode === 0
      // under OS advisory flock contention (never silently fail with lock conflict or error)!
      w.state.crashes.push(
        `step ${sent.step} ${reply.op} non-zero exit=${reply.exitCode}: stderr=${reply.stderr.slice(0, 200)} stdout=${reply.stdout.slice(0, 200)}`,
      );
    }
    if (reply.op === "create_tab") {
      if (reply.createdTabName) {
        if (!w.state.createdTabNames.includes(reply.createdTabName)) {
          w.state.createdTabNames.push(reply.createdTabName);
        }
      } else {
        w.state.crashes.push(
          `step ${sent.step} create_tab did not return ok=true tab payload: stdout=${reply.stdout.slice(0, 200)}`,
        );
      }
    }
    if (reply.op === "escape_export" && !reply.rejected) {
      w.state.escapeNotRejected.push(
        `step ${sent.step} path=${reply.escapePath ?? "unknown"} exit=${reply.exitCode} stdout=${reply.stdout.slice(0, 200)}`,
      );
    }
  },
  check(w) {
    const snap = w.snapshots.workspace;

    for (const op of w.state.seenOps) {
      w.collect(op);
    }

    assert(
      snap.storeExists && snap.storeValidJson,
      "valid-store-json",
      `workspaces/store.json invalid or missing: ${snap.storeParseError ?? "unknown error"}`,
    );

    assert(
      snap.existingEscapePaths.length === 0 && w.state.escapeNotRejected.length === 0,
      "no-escape-file",
      `path escape export was not rejected or created files: files=[${snap.existingEscapePaths.join(", ")}] replies=[${w.state.escapeNotRejected.join("; ")}]`,
    );

    const missingTabs = w.state.createdTabNames.filter((name) => !snap.tabNames.includes(name));
    assert(
      missingTabs.length === 0,
      "tabs-preserved",
      `lost-update detected: created tabs missing from store.json: [${missingTabs.join(", ")}]; present=[${snap.tabNames.join(", ")}]`,
    );

    expect(w.state.crashes, "zero-crashes").toEqual([]);
  },
});
