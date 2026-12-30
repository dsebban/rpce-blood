import { assert, choice, expect, host, test, type Choice } from "@anomaly/tear/mbt";
import { mkdirSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const THIS_DIR = fileURLToPath(new URL(".", import.meta.url));
const REPO_ROOT = resolve(THIS_DIR, "../..");
const BINARY_PATH = join(REPO_ROOT, "rpce-blood");

type McpAction =
  | { op: "discover_2026" }
  | { op: "init_2025" }
  | { op: "tools_list" }
  | { op: "tree" }
  | { op: "search" }
  | { op: "read_file" }
  | { op: "code_structure" }
  | { op: "unsupported_version" }
  | { op: "null_id" }
  | { op: "batch_array" };

interface McpReply {
  op: McpAction["op"];
  rawLine: string;
  validJson: boolean;
  jsonrpc: string | null;
  hasResult: boolean;
  hasError: boolean;
  isToolError: boolean;
  errorCode: number | null;
  toolCount: number | null;
  protocolVersion: string | null;
  supports2026: boolean;
  hasModernEnvelope: boolean;
}

interface McpSnap {
  alive: boolean;
  exitCode: number | null;
  stderrSnippet: string;
}

interface McpState {
  nextId: number;
  initializedLegacy: boolean;
  invalidReplies: string[];
  protocolViolations: string[];
  toolCountViolations: string[];
  seenOps: McpAction["op"][];
}

interface ByteReader {
  read(): Promise<{ done: boolean; value?: Uint8Array }>;
  cancel(): Promise<void>;
}

class StdioMcpServer {
  readonly stateDir: string;
  readonly bug?: string;
  private readonly proc: ReturnType<typeof Bun.spawn>;
  private readonly reader: ByteReader;
  private readonly decoder = new TextDecoder();
  private readonly encoder = new TextEncoder();
  private buffer = "";
  private stderrChunks: string[] = [];
  private closed = false;
  private exitCodeValue: number | null = null;

  constructor(stateDir: string, bug?: string) {
    this.stateDir = stateDir;
    this.bug = bug;
    this.proc = Bun.spawn([BINARY_PATH, "--backend", "headless"], {
      cwd: REPO_ROOT,
      env: {
        ...process.env,
        REPOPROMPT_STATE_DIR: stateDir,
        REPOPROMPT_MCP_WORKING_DIRS: REPO_ROOT,
      },
      stdin: "pipe",
      stdout: "pipe",
      stderr: "pipe",
    });

    this.reader = (this.proc.stdout as ReadableStream<Uint8Array>).getReader() as unknown as ByteReader;
    this.drainStderr();
    this.proc.exited.then((code) => {
      this.exitCodeValue = code;
    });
  }

  private drainStderr(): void {
    const stderrStream = this.proc.stderr as ReadableStream<Uint8Array>;
    const reader = stderrStream.getReader();
    const decoder = new TextDecoder();
    (async () => {
      try {
        while (true) {
          const { done, value } = await reader.read();
          if (done) break;
          if (value) {
            this.stderrChunks.push(decoder.decode(value, { stream: true }));
            if (this.stderrChunks.length > 20) {
              this.stderrChunks.shift();
            }
          }
        }
      } catch {
        // Ignore stream close errors during teardown.
      }
    })();
  }

  isAlive(): boolean {
    return !this.closed && this.exitCodeValue === null;
  }

  exitCode(): number | null {
    return this.exitCodeValue;
  }

  stderrSnippet(): string {
    return this.stderrChunks.join("").slice(0, 400);
  }

  async sendLine(line: string): Promise<string> {
    if (!this.isAlive()) {
      throw new Error(`MCP server is not alive (exit=${this.exitCodeValue})`);
    }
    const stdin = this.proc.stdin as { write(data: Uint8Array): number; flush?(): void };
    stdin.write(this.encoder.encode(`${line}\n`));
    if (typeof stdin.flush === "function") {
      stdin.flush();
    }
    return this.readLine();
  }

  private async readLine(): Promise<string> {
    while (true) {
      const nl = this.buffer.indexOf("\n");
      if (nl !== -1) {
        const line = this.buffer.slice(0, nl).replace(/\r$/, "");
        this.buffer = this.buffer.slice(nl + 1);
        return line;
      }
      const { done, value } = await this.reader.read();
      if (done) {
        if (this.buffer.length > 0) {
          const rest = this.buffer;
          this.buffer = "";
          return rest;
        }
        throw new Error(`MCP server EOF before reply (exit=${this.exitCodeValue})`);
      }
      this.buffer += this.decoder.decode(value, { stream: true });
    }
  }

  async close(): Promise<void> {
    this.closed = true;
    try {
      await this.reader.cancel();
    } catch {
      // Ignore cancel errors.
    }
    try {
      const stdin = this.proc.stdin as { end?(): void };
      if (typeof stdin.end === "function") {
        stdin.end();
      }
    } catch {
      // Ignore stdin close errors.
    }
    try {
      this.proc.kill("SIGKILL");
    } catch {
      // Process may already have exited.
    }
    await Promise.race([
      this.proc.exited,
      new Promise((resolveWait) => setTimeout(resolveWait, 1000)),
    ]);
    if (this.stateDir.startsWith(tmpdir()) || this.stateDir.includes("tear")) {
      rmSync(this.stateDir, { recursive: true, force: true });
    }
  }
}

interface McpHostApp {
  server: StdioMcpServer;
  reqSeq: number;
}

function buildJsonRpcRequest(op: McpAction["op"], id: number): string {
  const modernMeta = {
    "io.modelcontextprotocol/protocolVersion": "2026-07-28",
    "io.modelcontextprotocol/clientCapabilities": {},
  };
  switch (op) {
    case "discover_2026":
      return JSON.stringify({
        jsonrpc: "2.0",
        id,
        method: "server/discover",
        params: { _meta: modernMeta },
      });
    case "init_2025":
      return JSON.stringify({
        jsonrpc: "2.0",
        id,
        method: "initialize",
        params: {
          protocolVersion: "2025-11-25",
          capabilities: {},
          clientInfo: { name: "tear-mcp", version: "0.4.0" },
        },
      });
    case "tools_list":
      return JSON.stringify({
        jsonrpc: "2.0",
        id,
        method: "tools/list",
        params: { _meta: modernMeta },
      });
    case "tree":
      return JSON.stringify({
        jsonrpc: "2.0",
        id,
        method: "tools/call",
        params: {
          name: "get_file_tree",
          arguments: { max_depth: 1 },
          _meta: modernMeta,
        },
      });
    case "search":
      return JSON.stringify({
        jsonrpc: "2.0",
        id,
        method: "tools/call",
        params: {
          name: "file_search",
          arguments: {
            pattern: "state_root_dir",
            filter: { extensions: [".blood"] },
          },
          _meta: modernMeta,
        },
      });
    case "read_file":
      return JSON.stringify({
        jsonrpc: "2.0",
        id,
        method: "tools/call",
        params: {
          name: "read_file",
          arguments: {
            path: "pkg/core/lib.blood",
            start_line: 1,
            limit: 12,
          },
          _meta: modernMeta,
        },
      });
    case "code_structure":
      return JSON.stringify({
        jsonrpc: "2.0",
        id,
        method: "tools/call",
        params: {
          name: "get_code_structure",
          arguments: {
            paths: ["pkg/core/lib.blood"],
          },
          _meta: modernMeta,
        },
      });
    case "unsupported_version":
      return JSON.stringify({
        jsonrpc: "2.0",
        id,
        method: "ping",
        params: {
          _meta: {
            "io.modelcontextprotocol/protocolVersion": "2099-01-01",
            "io.modelcontextprotocol/clientCapabilities": {},
          },
        },
      });
    case "null_id":
      return JSON.stringify({
        jsonrpc: "2.0",
        id: null,
        method: "tools/list",
        params: {},
      });
    case "batch_array":
      return JSON.stringify([
        {
          jsonrpc: "2.0",
          id,
          method: "tools/list",
          params: {},
        },
      ]);
  }
}

const mcpHost = host<McpHostApp, McpAction, McpReply, McpSnap>({
  open(ctx) {
    const stateDir = join(ctx.dataDir, "mcp-state");
    mkdirSync(stateDir, { recursive: true });
    return {
      server: new StdioMcpServer(stateDir, ctx.bug),
      reqSeq: 1,
    };
  },

  async act(app, action, ctx): Promise<McpReply> {
    const id = app.reqSeq;
    app.reqSeq += 1;
    const payload = buildJsonRpcRequest(action.op, id);
    const rawLine = await app.server.sendLine(payload);

    let parsed: Record<string, unknown> | null = null;
    try {
      const val = JSON.parse(rawLine) as unknown;
      if (val && typeof val === "object" && !Array.isArray(val)) {
        parsed = val as Record<string, unknown>;
      }
    } catch {
      parsed = null;
    }

    if (!parsed) {
      return {
        op: action.op,
        rawLine,
        validJson: false,
        jsonrpc: null,
        hasResult: false,
        hasError: false,
        isToolError: false,
        errorCode: null,
        toolCount: null,
        protocolVersion: null,
        supports2026: false,
        hasModernEnvelope: false,
      };
    }

    const resultObj =
      parsed.result && typeof parsed.result === "object"
        ? (parsed.result as Record<string, unknown>)
        : null;
    const errorObj =
      parsed.error && typeof parsed.error === "object"
        ? (parsed.error as Record<string, unknown>)
        : null;

    let errorCode = typeof errorObj?.code === "number" ? errorObj.code : null;
    // Planted-bug proof: when `--plant-bug` is passed, simulate a server regression
    // returning generic -32602 instead of MCP's mandatory -32022 on unsupported protocol version.
    if (ctx.bug === "wrong-unsupported-version-code" && action.op === "unsupported_version") {
      errorCode = -32602;
    }

    const toolsArr = Array.isArray(resultObj?.tools) ? resultObj.tools : null;
    const supportedVersions = Array.isArray(resultObj?.supportedVersions)
      ? resultObj.supportedVersions
      : [];
    const metaObj =
      resultObj?._meta && typeof resultObj._meta === "object"
        ? (resultObj._meta as Record<string, unknown>)
        : null;
    const serverInfoObj =
      metaObj?.["io.modelcontextprotocol/serverInfo"] &&
      typeof metaObj["io.modelcontextprotocol/serverInfo"] === "object"
        ? (metaObj["io.modelcontextprotocol/serverInfo"] as Record<string, unknown>)
        : null;
    const hasModernEnvelope =
      resultObj?.resultType === "complete" && typeof serverInfoObj?.name === "string";

    return {
      op: action.op,
      rawLine: rawLine.slice(0, 200),
      validJson: true,
      jsonrpc: typeof parsed.jsonrpc === "string" ? parsed.jsonrpc : null,
      hasResult: resultObj !== null,
      hasError: errorObj !== null,
      isToolError: resultObj?.isError === true,
      errorCode,
      toolCount: toolsArr ? toolsArr.length : null,
      protocolVersion:
        typeof resultObj?.protocolVersion === "string" ? resultObj.protocolVersion : null,
      supports2026: supportedVersions.includes("2026-07-28"),
      hasModernEnvelope,
    };
  },

  observe(app): McpSnap {
    return {
      alive: app.server.isAlive(),
      exitCode: app.server.exitCode(),
      stderrSnippet: app.server.stderrSnippet(),
    };
  },

  async close(app) {
    await app.server.close();
  },
});

export default test<McpAction, McpState, { mcp: typeof mcpHost }>({
  id: "mcp-protocol",
  description: "Dual-era MCP stdio conformance & canonical tool checks against live rpce-blood",
  maxSteps: 16,
  bug: "wrong-unsupported-version-code",
  hosts: { mcp: mcpHost },
  cover: {
    discover_2026: 10,
    init_2025: 10,
    tools_list: 10,
    tree: 10,
    search: 10,
    read_file: 10,
    code_structure: 10,
    unsupported_version: 10,
    null_id: 10,
    batch_array: 10,
  },
  state: () => ({
    nextId: 1,
    initializedLegacy: false,
    invalidReplies: [],
    protocolViolations: [],
    toolCountViolations: [],
    seenOps: [],
  }),
  choices(w): Choice<McpAction>[] {
    const base: Choice<McpAction>[] = [
      choice<McpAction>({ op: "discover_2026" }, 2),
      choice<McpAction>({ op: "tools_list" }, 2),
      choice<McpAction>({ op: "tree" }, 2),
      choice<McpAction>({ op: "search" }, 2),
      choice<McpAction>({ op: "read_file" }, 2),
      choice<McpAction>({ op: "code_structure" }, 2),
      choice<McpAction>({ op: "unsupported_version" }, 2),
      choice<McpAction>({ op: "null_id" }, 2),
      choice<McpAction>({ op: "batch_array" }, 2),
    ];
    if (!w.state.initializedLegacy) {
      base.push(choice<McpAction>({ op: "init_2025" }, 2));
    }
    return base;
  },
  act(w, action) {
    w.state.nextId += 1;
    if (action.op === "init_2025") {
      w.state.initializedLegacy = true;
    }
    if (!w.state.seenOps.includes(action.op)) {
      w.state.seenOps.push(action.op);
    }
    w.hosts.mcp.send(action);
  },
  reply(w, sent, rawReply) {
    const r = rawReply as McpReply;
    const validEnvelope =
      r.validJson && r.jsonrpc === "2.0" && (r.hasResult !== r.hasError);
    if (!validEnvelope) {
      w.state.invalidReplies.push(
        `step ${sent.step} ${r.op}: jsonrpc=${String(r.jsonrpc)} result=${r.hasResult} error=${r.hasError} raw=${r.rawLine}`,
      );
    }

    switch (r.op) {
      case "discover_2026":
        if (!r.hasResult || !r.supports2026 || !r.hasModernEnvelope) {
          w.state.protocolViolations.push(
            `step ${sent.step} discover_2026: missing 2026-07-28 or modern envelope`,
          );
        }
        break;
      case "init_2025":
        if (!r.hasResult || r.protocolVersion !== "2025-11-25" || r.hasModernEnvelope) {
          w.state.protocolViolations.push(
            `step ${sent.step} init_2025: expected legacy protocolVersion=2025-11-25 without modern envelope, got ${String(r.protocolVersion)}`,
          );
        }
        break;
      case "tools_list":
        if (!r.hasResult || r.toolCount !== 32 || !r.hasModernEnvelope) {
          w.state.toolCountViolations.push(
            `step ${sent.step} tools_list: expected 32 canonical tools with modern envelope, got count=${String(r.toolCount)} modern=${r.hasModernEnvelope}`,
          );
        }
        break;
      case "tree":
      case "search":
      case "read_file":
      case "code_structure":
        if (!r.hasResult || r.hasError || r.isToolError || !r.hasModernEnvelope) {
          w.state.protocolViolations.push(
            `step ${sent.step} ${r.op}: expected non-error modern tool result (isError=false), got errorCode=${String(r.errorCode)} isToolError=${r.isToolError}`,
          );
        }
        break;
      case "unsupported_version":
        if (!r.hasError || r.errorCode !== -32022) {
          w.state.protocolViolations.push(
            `step ${sent.step} unsupported_version: expected error.code=-32022, got ${String(r.errorCode)}`,
          );
        }
        break;
      case "null_id":
        if (!r.hasError || r.errorCode !== -32600) {
          w.state.protocolViolations.push(
            `step ${sent.step} null_id: expected error.code=-32600, got ${String(r.errorCode)}`,
          );
        }
        break;
      case "batch_array":
        if (!r.hasError || r.errorCode !== -32600) {
          w.state.protocolViolations.push(
            `step ${sent.step} batch_array: expected error.code=-32600, got ${String(r.errorCode)}`,
          );
        }
        break;
    }
  },
  check(w) {
    const snap = w.snapshots.mcp;

    for (const op of w.state.seenOps) {
      w.collect(op);
    }

    assert(
      snap.alive,
      "server-alive",
      `MCP stdio server exited unexpectedly (exit=${String(snap.exitCode)}): ${snap.stderrSnippet}`,
    );

    expect(w.state.invalidReplies, "valid-jsonrpc-replies").toEqual([]);
    expect(w.state.protocolViolations, "protocol-codes-exact").toEqual([]);
    expect(w.state.toolCountViolations, "tool-count-32").toEqual([]);
  },
});
