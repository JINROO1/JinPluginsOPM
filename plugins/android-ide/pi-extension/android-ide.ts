import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Type } from "typebox";
import { spawn } from "node:child_process";
import { existsSync, mkdirSync, openSync, readdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { Socket } from "node:net";

const CS_PID_FILE = "/tmp/om-code-server.pid";
const CS_LOG_FILE = "/tmp/om-code-server.log";
const CADDY_PID_FILE = "/tmp/om-caddy.pid";
const CADDY_LOG_FILE = "/tmp/om-caddy.log";
const CF_PID_FILE = "/tmp/om-cloudflared.pid";
const CF_LOG_FILE = "/tmp/om-cloudflared.log";
const PI_AGENT_DIR = "/root/.pi/agent";
const BANSOS_STATE_FILE = join(PI_AGENT_DIR, "pi-bansos-relay-state.json");
const BANSOS_MODELS_FILE = join(PI_AGENT_DIR, "bansos-models.json");
const DEFAULT_ADB_TARGET = process.env.ANDROID_ADB_TARGET || "127.0.0.1:5555";
const MAX_OUTPUT = 12_000;

function buildEnv(): NodeJS.ProcessEnv {
  const extraPaths = [
    "/root/.cargo/bin",
    "/opt/go/bin",
    "/root/go/bin",
    "/root/.local/bin",
    "/opt/jadx/bin",
    "/root/.blood/bin",
    "/opt/node/bin",
    "/opt/gradle/bin",
    "/opt/kotlin/bin",
    "/opt/code-server/bin",
    "/opt/hermes",
    "/opt/android-sdk/platform-tools",
    "/opt/android-sdk/cmdline-tools/latest/bin",
  ];
  const current = (process.env.PATH || "").split(":").filter(Boolean);
  const merged = [...new Set([...extraPaths, ...current])].join(":");
  return {
    ...process.env,
    HOME: process.env.HOME || "/root",
    GOPATH: process.env.GOPATH || "/root/go",
    CARGO_HOME: process.env.CARGO_HOME || "/root/.cargo",
    RUSTUP_HOME: process.env.RUSTUP_HOME || "/root/.rustup",
    BLOOD_HOME: process.env.BLOOD_HOME || "/root/.blood",
    ANDROID_HOME: process.env.ANDROID_HOME || "/opt/android-sdk",
    ANDROID_SDK_ROOT: process.env.ANDROID_SDK_ROOT || "/opt/android-sdk",
    ANDROID_ADB_TARGET: process.env.ANDROID_ADB_TARGET || DEFAULT_ADB_TARGET,
    GRADLE_HOME: process.env.GRADLE_HOME || "/opt/gradle",
    KOTLIN_HOME: process.env.KOTLIN_HOME || "/opt/kotlin",
    PATH: merged,
  };
}

function isTcpPortOpen(target: string, timeoutMs = 600): Promise<boolean> {
  const idx = target.lastIndexOf(":");
  if (idx <= 0) return Promise.resolve(false);
  const host = target.slice(0, idx);
  const port = Number(target.slice(idx + 1));
  if (!Number.isInteger(port) || port <= 0 || port > 65535) return Promise.resolve(false);
  return new Promise((done) => {
    const sock = new Socket();
    let settled = false;
    const finish = (ok: boolean) => {
      if (settled) return;
      settled = true;
      sock.destroy();
      done(ok);
    };
    sock.setTimeout(timeoutMs);
    sock.once("connect", () => finish(true));
    sock.once("timeout", () => finish(false));
    sock.once("error", () => finish(false));
    sock.connect(port, host);
  });
}

function shellQuote(arg: string): string {
  return `'${arg.replace(/'/g, `'\\''`)}'`;
}

async function hasConnectedAdbDevice(cwd: string): Promise<boolean> {
  const res = await runCmd("adb", ["devices"], cwd, 10_000);
  if (res.code !== 0) return false;
  return res.output
    .split(/\r?\n/)
    .slice(1)
    .some((line) => line.trim().split(/\s+/)[1] === "device");
}

async function ensureAdbConnected(cwd: string, target?: string): Promise<boolean> {
  if (await hasConnectedAdbDevice(cwd)) return true;
  const addr = (target || process.env.ANDROID_ADB_TARGET || DEFAULT_ADB_TARGET).trim();
  if (await isTcpPortOpen(addr)) {
    await runCmd("adb", ["connect", addr], cwd, 15_000);
    return hasConnectedAdbDevice(cwd);
  }
  return false;
}

interface BansosState {
  enabled?: boolean;
  url?: string;
  relays?: Array<{ url: string; label?: string; auth?: string; addedAt?: string }>;
  statusBar?: "shown" | "hidden";
  warp?: {
    enabled?: boolean;
    autoHop?: boolean;
    proactive?: boolean;
    proxyUrl?: string;
    maxHops?: number;
  };
  [key: string]: unknown;
}

function readBansosState(): BansosState {
  try {
    if (existsSync(BANSOS_STATE_FILE)) {
      return JSON.parse(readFileSync(BANSOS_STATE_FILE, "utf8")) as BansosState;
    }
  } catch {
    // ignore corrupt state
  }
  return {};
}

function updateBansosState(mutate: (s: BansosState) => BansosState): BansosState {
  const next = mutate(readBansosState());
  mkdirSync(PI_AGENT_DIR, { recursive: true });
  const tmp = `${BANSOS_STATE_FILE}.tmp`;
  writeFileSync(tmp, JSON.stringify(next, null, 2) + "\n", { mode: 0o600 });
  renameSync(tmp, BANSOS_STATE_FILE);
  return next;
}

function formatBansosState(s: BansosState): string {
  const w = s.warp || {};
  const relayLabel = s.enabled ? `ON${s.url ? ` (${s.url})` : " (no URL yet — set in settings or /bansos deploy)"}` : "OFF";
  const warpLabel = w.enabled
    ? `ON (autoHop=${w.autoHop !== false ? "ON" : "OFF"}, proactive=${w.proactive !== false ? "ON" : "OFF"})`
    : "OFF";
  return `pi-bansos: relay=${relayLabel} | warp=${warpLabel}`;
}

function trimOutput(text: string, fromEnd = true): string {
  if (text.length <= MAX_OUTPUT) return text;
  return fromEnd
    ? `...[truncated ${text.length - MAX_OUTPUT} chars]...\n` + text.slice(-MAX_OUTPUT)
    : text.slice(0, MAX_OUTPUT) + `\n...[truncated ${text.length - MAX_OUTPUT} chars]...`;
}

function runCmd(
  bin: string,
  args: string[],
  cwd: string,
  timeoutMs = 120_000,
): Promise<{ code: number; output: string }> {
  return new Promise((resolvePromise) => {
    const child = spawn(bin, args, {
      cwd,
      env: buildEnv(),
      stdio: ["ignore", "pipe", "pipe"],
    });
    let out = "";
    const onData = (chunk: Buffer) => {
      out += chunk.toString("utf8");
      if (out.length > MAX_OUTPUT * 4) out = out.slice(-MAX_OUTPUT * 2);
    };
    child.stdout.on("data", onData);
    child.stderr.on("data", onData);
    const timer = setTimeout(() => {
      child.kill("SIGTERM");
      resolvePromise({ code: 124, output: trimOutput(out + "\n[Timed out]") });
    }, timeoutMs);
    child.on("error", (err) => {
      clearTimeout(timer);
      resolvePromise({ code: 127, output: String(err) });
    });
    child.on("close", (code) => {
      clearTimeout(timer);
      resolvePromise({ code: code ?? 1, output: trimOutput(out.trim()) });
    });
  });
}

function findArtifacts(dir: string, exts: string[], depth = 0, acc: string[] = []): string[] {
  if (depth > 6 || !existsSync(dir)) return acc;
  try {
    for (const ent of readdirSync(dir, { withFileTypes: true })) {
      if (ent.name === ".gradle" || ent.name === "node_modules" || ent.name === ".git") continue;
      const full = join(dir, ent.name);
      if (ent.isDirectory()) findArtifacts(full, exts, depth + 1, acc);
      else if (exts.some((ext) => ent.name.toLowerCase().endsWith(ext))) acc.push(full);
    }
  } catch {
    // ignore unreadable directories
  }
  return acc;
}

function isPidAlive(pid: number): boolean {
  try {
    process.kill(pid, 0);
    return true;
  } catch {
    return false;
  }
}

function getCodeServerStatus(): { running: boolean; pid?: number } {
  if (!existsSync(CS_PID_FILE)) return { running: false };
  const pid = Number(readFileSync(CS_PID_FILE, "utf8").trim());
  if (Number.isFinite(pid) && pid > 0 && isPidAlive(pid)) return { running: true, pid };
  try {
    unlinkSync(CS_PID_FILE);
  } catch {
    // ignore
  }
  return { running: false };
}

function startCodeServer(dir: string, port: number, auth: "none" | "password"): string {
  const st = getCodeServerStatus();
  if (st.running) return `code-server already running (pid=${st.pid}) on http://127.0.0.1:${port}`;
  if (!existsSync("/opt/code-server/bin/code-server")) {
    return "code-server is not installed (enable install_ide in plugin settings).";
  }
  const outFd = openSync(CS_LOG_FILE, "a");
  const child = spawn(
    "/opt/code-server/bin/code-server",
    ["--bind-addr", `127.0.0.1:${port}`, "--auth", auth, dir],
    {
      cwd: dir,
      env: { ...process.env, HOME: "/root" },
      detached: true,
      stdio: ["ignore", outFd, outFd],
    },
  );
  child.unref();
  if (child.pid) writeFileSync(CS_PID_FILE, String(child.pid));
  return `Started code-server (pid=${child.pid}) at http://127.0.0.1:${port} (folder: ${dir}, log: ${CS_LOG_FILE})`;
}

function stopCodeServer(): string {
  const st = getCodeServerStatus();
  if (!st.running || !st.pid) return "code-server is not running.";
  try {
    process.kill(st.pid, "SIGTERM");
  } catch {
    // ignore
  }
  try {
    unlinkSync(CS_PID_FILE);
  } catch {
    // ignore
  }
  return `Stopped code-server (pid=${st.pid}).`;
}

export default function (pi: ExtensionAPI) {
  pi.on("session_start", async (_event, ctx) => {
    const cs = getCodeServerStatus();
    ctx.ui.notify(
      `Android IDE ready | code-server: ${cs.running ? "ON" : "OFF"} | /android for status`,
      "info",
    );
  });

  pi.registerTool({
    name: "android_status",
    label: "Android Toolchain Status",
    description: "Run android-doctor plus OpenManager storage R/W check, ADB status, and real Android root availability (adb shell su vs fake proot root).",
    promptSnippet: "Check installed Android SDK/NDK/IDE/pi-bansos, storage R/W, ADB & real root status",
    parameters: Type.Object({}),
    async execute(_id, _params, _signal, _onUpdate, ctx) {
      const res = await runCmd("android-doctor", [], ctx.cwd, 30_000);
      const st = await runCmd("android-modules", ["storage-status"], ctx.cwd, 15_000);
      const adbSt = await runCmd("android-modules", ["adb-status", process.env.ANDROID_ADB_TARGET || DEFAULT_ADB_TARGET], ctx.cwd, 20_000);
      const combined = [res.output, st.output, adbSt.output].filter(Boolean).join("\n\n");
      return { content: [{ type: "text", text: combined || "(no output)" }], details: { exitCode: res.code } };
    },
  });

  pi.registerTool({
    name: "android_create_project",
    label: "Create Android Project",
    description: "Scaffold a ready-to-build Android Kotlin + Gradle 8.13 project with android.aapt2FromMavenOverride, local.properties, and gradlew.",
    promptSnippet: "Create a new Android Kotlin/Gradle project ready for ARM64 builds",
    promptGuidelines: [
      "Use android_create_project when starting a brand new Android app from scratch before adding features.",
    ],
    parameters: Type.Object({
      appName: Type.String({ description: "Project folder/app name (e.g. FocusTimer)" }),
      packageName: Type.String({ description: "Application ID / package (e.g. com.example.focustimer)" }),
      apiLevel: Type.Optional(StringEnum(["34", "35", "36"] as const, { description: "Android compile/target API level (default 36)" })),
      parentDir: Type.Optional(Type.String({ description: "Directory where the project folder will be created (default: current cwd)" })),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const baseDir = params.parentDir ? resolve(ctx.cwd, params.parentDir) : ctx.cwd;
      const res = await runCmd(
        "android-new",
        [params.appName, params.packageName, params.apiLevel || "36"],
        baseDir,
        120_000,
      );
      return {
        content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }],
        details: { exitCode: res.code, projectDir: join(baseDir, params.appName) },
      };
    },
  });

  pi.registerTool({
    name: "android_build",
    label: "Build Android Project (Gradle)",
    description: "Run a Gradle task (e.g. assembleDebug, assembleRelease, bundleRelease, testDebugUnitTest, lint, clean) in an Android project and list generated APK/AAB artifacts.",
    promptSnippet: "Run Gradle build/test/lint tasks and locate output APKs/AABs",
    promptGuidelines: [
      "Use android_build after implementing or editing Android code to verify compilation and locate APKs.",
      "If android_build fails, read the error lines, fix the source files, and re-run android_build until exitCode is 0.",
    ],
    parameters: Type.Object({
      projectDir: Type.Optional(Type.String({ description: "Path to the Gradle project root (default: current cwd)" })),
      task: Type.Optional(Type.String({ description: "Gradle task (default: assembleDebug)" })),
      extraArgs: Type.Optional(Type.String({ description: "Optional extra Gradle flags (e.g. --stacktrace --offline)" })),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const dir = params.projectDir ? resolve(ctx.cwd, params.projectDir) : ctx.cwd;
      const task = params.task || "assembleDebug";
      const res = await runCmd("android-build", [task, params.extraArgs || ""], dir, 600_000);
      const artifacts = res.code === 0 ? findArtifacts(join(dir, "app", "build", "outputs"), [".apk", ".aab"]) : [];
      const summary = artifacts.length ? `\n\nArtifacts:\n${artifacts.map((a) => `- ${a}`).join("\n")}` : "";
      return {
        content: [{ type: "text", text: `Exit ${res.code}\n${res.output}${summary}` }],
        details: { exitCode: res.code, artifacts },
      };
    },
  });

  pi.registerTool({
    name: "android_inspect_apk",
    label: "Inspect & Verify APK",
    description: "Inspect APK metadata (package, version, permissions, launcher activity, SDK levels) using aapt2 and verify signatures with apksigner.",
    promptSnippet: "Inspect APK badging metadata and verify signature",
    parameters: Type.Object({
      apkPath: Type.String({ description: "Path to the .apk file" }),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const apk = resolve(ctx.cwd, params.apkPath);
      const badging = await runCmd("aapt2", ["dump", "badging", apk], ctx.cwd, 30_000);
      const sig = await runCmd("apksigner", ["verify", "--print-certs", apk], ctx.cwd, 30_000);
      return {
        content: [{ type: "text", text: `=== aapt2 dump badging (exit ${badging.code}) ===\n${badging.output}\n\n=== apksigner verify (exit ${sig.code}) ===\n${sig.output}` }],
        details: { badgingExit: badging.code, verifyExit: sig.code },
      };
    },
  });

  pi.registerTool({
    name: "android_sign_apk",
    label: "Zipalign & Sign APK",
    description: "Zipalign and sign an APK using android-sign and the debug keystore (/root/.android/debug.keystore).",
    promptSnippet: "Zipalign and sign an APK with debug keystore",
    parameters: Type.Object({
      apkPath: Type.String({ description: "Path to the unsigned or re-built .apk file" }),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const apk = resolve(ctx.cwd, params.apkPath);
      const res = await runCmd("android-sign", [apk], ctx.cwd, 60_000);
      return {
        content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }],
        details: { exitCode: res.code },
      };
    },
  });

  pi.registerTool({
    name: "android_adb",
    label: "ADB Device Control",
    description: "Run adb commands (devices, connect, pair, install, shell, logcat) with optional autoConnect to ANDROID_ADB_TARGET and optional asRoot via 'adb shell su -c' when Android root is granted to shell (UID 2000).",
    promptSnippet: "Control Android device via adb (devices, install, logcat, shell, optional su root)",
    parameters: Type.Object({
      args: Type.Array(Type.String(), { description: "Arguments passed directly to adb (e.g. ['devices'], ['install', '-r', 'app.apk'], ['logcat', '-d', '-t', '100'])" }),
      device: Type.Optional(Type.String({ description: "Optional adb serial/target (-s <serial>)" })),
      autoConnect: Type.Optional(Type.Boolean({ description: "Auto-connect to ANDROID_ADB_TARGET (default 127.0.0.1:5555) if listening and no device is attached (default: true)" })),
      asRoot: Type.Optional(Type.Boolean({ description: "Run shell command via 'adb shell su -c ...' when real Android root is granted to shell (UID 2000)" })),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const first = (params.args[0] || "").trim();
      const skipAuto = ["devices", "connect", "pair", "disconnect", "kill-server", "start-server", "version", "help"].includes(first);
      if (params.autoConnect !== false && !skipAuto && !params.device) {
        await ensureAdbConnected(ctx.cwd);
      }
      const prefix = params.device ? ["-s", params.device] : [];
      let finalArgs: string[];
      if (params.asRoot) {
        const inner = first === "shell" ? params.args.slice(1) : params.args;
        const cmdStr = inner.length === 1 ? inner[0] : inner.map(shellQuote).join(" ");
        finalArgs = [...prefix, "shell", "su", "-c", cmdStr];
      } else {
        finalArgs = [...prefix, ...params.args];
      }
      const res = await runCmd("adb", finalArgs, ctx.cwd, 90_000);
      return {
        content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }],
        details: { exitCode: res.code },
      };
    },
  });

  pi.registerTool({
    name: "android_debug",
    label: "Android Install, Debug & Real Root Bridge",
    description: "Inspect OpenManager storage R/W access, ADB connection, and real Android root (via adb su — distinct from fake proot uid=0); pair/connect Wireless or local TCP ADB; install/launch/uninstall APKs; capture crash logcat; or execute real Android root commands via 'adb shell su -c'.",
    promptSnippet: "Check storage R/W, connect/pair ADB, install/launch APKs, read logcat, or run adb su root commands",
    parameters: Type.Object({
      action: StringEnum(["status", "storage", "connect", "pair", "install", "launch", "uninstall", "logcat", "root_shell"] as const),
      target: Type.Optional(Type.String({ description: "ADB host:port for connect/pair (default: ANDROID_ADB_TARGET or 127.0.0.1:5555)" })),
      pairCode: Type.Optional(Type.String({ description: "6-digit pairing code for action='pair'" })),
      apkPath: Type.Optional(Type.String({ description: "APK path for action='install'" })),
      packageName: Type.Optional(Type.String({ description: "Android package name for action='launch' or 'uninstall'" })),
      lines: Type.Optional(Type.Number({ description: "Max logcat lines for action='logcat' (default: 200)" })),
      includeAllLogs: Type.Optional(Type.Boolean({ description: "Include all log priorities instead of errors/crashes only (default: false)" })),
      command: Type.Optional(Type.String({ description: "Shell command for action='root_shell' (executed via adb shell su -c)" })),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const addr = (params.target || process.env.ANDROID_ADB_TARGET || DEFAULT_ADB_TARGET).trim();
      if (params.action === "storage") {
        const res = await runCmd("android-modules", ["storage-status"], ctx.cwd, 15_000);
        return { content: [{ type: "text", text: res.output }], details: { exitCode: res.code } };
      }
      if (params.action === "status") {
        const st = await runCmd("android-modules", ["storage-status"], ctx.cwd, 15_000);
        const adbSt = await runCmd("android-modules", ["adb-status", addr], ctx.cwd, 20_000);
        return { content: [{ type: "text", text: `${st.output}\n\n${adbSt.output}` }], details: { exitCode: adbSt.code } };
      }
      if (params.action === "connect") {
        const res = await runCmd("android-modules", ["adb-connect", addr], ctx.cwd, 25_000);
        return { content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }], details: { exitCode: res.code } };
      }
      if (params.action === "pair") {
        if (!params.target || !params.pairCode) {
          return { content: [{ type: "text", text: "Provide 'target' (ip:pair_port) and 'pairCode' (6 digits) for action='pair'." }], details: { exitCode: 1 } };
        }
        const res = await runCmd("android-modules", ["adb-pair", addr, params.pairCode], ctx.cwd, 30_000);
        return { content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }], details: { exitCode: res.code } };
      }
      if (params.action === "install") {
        if (!params.apkPath) {
          return { content: [{ type: "text", text: "Provide 'apkPath' for action='install'." }], details: { exitCode: 1 } };
        }
        const apk = resolve(ctx.cwd, params.apkPath);
        const res = await runCmd("android-modules", ["adb-install", apk, addr], ctx.cwd, 120_000);
        return { content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }], details: { exitCode: res.code } };
      }
      if (params.action === "launch") {
        if (!params.packageName) {
          return { content: [{ type: "text", text: "Provide 'packageName' for action='launch'." }], details: { exitCode: 1 } };
        }
        if (!(await ensureAdbConnected(ctx.cwd, addr))) {
          const st = await runCmd("android-modules", ["adb-status", addr], ctx.cwd, 20_000);
          return { content: [{ type: "text", text: `No ADB device connected.\n${st.output}` }], details: { exitCode: 1 } };
        }
        const res = await runCmd("adb", ["shell", "monkey", "-p", params.packageName, "-c", "android.intent.category.LAUNCHER", "1"], ctx.cwd, 30_000);
        return { content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }], details: { exitCode: res.code } };
      }
      if (params.action === "uninstall") {
        if (!params.packageName) {
          return { content: [{ type: "text", text: "Provide 'packageName' for action='uninstall'." }], details: { exitCode: 1 } };
        }
        if (!(await ensureAdbConnected(ctx.cwd, addr))) {
          const st = await runCmd("android-modules", ["adb-status", addr], ctx.cwd, 20_000);
          return { content: [{ type: "text", text: `No ADB device connected.\n${st.output}` }], details: { exitCode: 1 } };
        }
        const res = await runCmd("adb", ["uninstall", params.packageName], ctx.cwd, 30_000);
        return { content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }], details: { exitCode: res.code } };
      }
      if (params.action === "logcat") {
        const count = params.includeAllLogs ? "all" : String(params.lines || 200);
        const res = await runCmd("android-modules", ["adb-logcat", count, addr], ctx.cwd, 30_000);
        return { content: [{ type: "text", text: `Exit ${res.code}\n${res.output || "(no matching log lines)"}` }], details: { exitCode: res.code } };
      }
      if (!params.command) {
        return { content: [{ type: "text", text: "Provide 'command' for action='root_shell'." }], details: { exitCode: 1 } };
      }
      const res = await runCmd("android-modules", ["adb-root", addr, params.command], ctx.cwd, 60_000);
      return { content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }], details: { exitCode: res.code } };
    },
  });

  pi.registerTool({
    name: "android_sdk_install",
    label: "Install Android SDK Package",
    description: "Install an additional Android SDK package via sdkmanager (e.g. platforms;android-35).",
    promptSnippet: "Install extra Android SDK packages with sdkmanager",
    parameters: Type.Object({
      packageId: Type.String({ description: "SDK package ID (e.g. platforms;android-35)" }),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const sdkRoot = process.env.ANDROID_HOME || "/opt/android-sdk";
      const res = await runCmd("sdkmanager", [`--sdk_root=${sdkRoot}`, params.packageId], ctx.cwd, 300_000);
      return {
        content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }],
        details: { exitCode: res.code },
      };
    },
  });

  pi.registerTool({
    name: "android_ide_control",
    label: "Control code-server & pi-bansos",
    description: "Start, stop, or inspect the local code-server browser IDE (127.0.0.1:8080) and pi-bansos relay/WARP state.",
    promptSnippet: "Start, stop, or check code-server IDE and pi-bansos relay/WARP state",
    parameters: Type.Object({
      action: StringEnum([
        "status",
        "start_ide",
        "stop_ide",
        "bansos_models",
        "relay_status",
        "relay_on",
        "relay_off",
        "relay_use",
        "warp_on",
        "warp_off",
      ] as const),
      folder: Type.Optional(Type.String({ description: "Project folder for code-server (default: current cwd)" })),
      port: Type.Optional(Type.Number({ description: "Port for code-server (default: 8080)" })),
      auth: Type.Optional(StringEnum(["none", "password"] as const, { description: "Auth mode for code-server" })),
      relayUrl: Type.Optional(Type.String({ description: "User-owned relay URL for relay_use (e.g. https://your-relay.workers.dev)" })),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      if (params.action === "start_ide") {
        const dir = params.folder ? resolve(ctx.cwd, params.folder) : ctx.cwd;
        return { content: [{ type: "text", text: startCodeServer(dir, params.port || 8080, params.auth || "none") }], details: {} };
      }
      if (params.action === "stop_ide") {
        return { content: [{ type: "text", text: stopCodeServer() }], details: {} };
      }
      if (params.action === "bansos_models") {
        if (!existsSync(BANSOS_MODELS_FILE)) {
          return { content: [{ type: "text", text: "No cached model catalog yet. Open /bansos inside Pi to refresh." }], details: {} };
        }
        return { content: [{ type: "text", text: trimOutput(readFileSync(BANSOS_MODELS_FILE, "utf8"), false) }], details: {} };
      }
      if (params.action === "relay_on") {
        const next = updateBansosState((s) => ({ ...s, enabled: true }));
        return { content: [{ type: "text", text: formatBansosState(next) }], details: { exitCode: 0 } };
      }
      if (params.action === "relay_off") {
        const next = updateBansosState((s) => ({ ...s, enabled: false }));
        return { content: [{ type: "text", text: formatBansosState(next) }], details: { exitCode: 0 } };
      }
      if (params.action === "relay_use") {
        const url = (params.relayUrl || "").trim();
        if (!url || (!url.startsWith("https://") && !url.startsWith("http://"))) {
          return { content: [{ type: "text", text: "Provide a valid http(s):// relayUrl for relay_use." }], details: { exitCode: 1 } };
        }
        const next = updateBansosState((s) => {
          const relays = Array.isArray(s.relays) ? [...s.relays] : [];
          if (!relays.some((r) => r && r.url === url)) relays.push({ url, label: "agent" });
          return { ...s, enabled: true, url, relays };
        });
        return { content: [{ type: "text", text: formatBansosState(next) }], details: { exitCode: 0 } };
      }
      if (params.action === "warp_on") {
        const next = updateBansosState((s) => ({
          ...s,
          warp: { ...(s.warp || {}), enabled: true, autoHop: true, proactive: true },
        }));
        return { content: [{ type: "text", text: formatBansosState(next) }], details: { exitCode: 0 } };
      }
      if (params.action === "warp_off") {
        const next = updateBansosState((s) => ({
          ...s,
          warp: { ...(s.warp || {}), enabled: false, autoHop: false, proactive: false },
        }));
        return { content: [{ type: "text", text: formatBansosState(next) }], details: { exitCode: 0 } };
      }
      const cs = getCodeServerStatus();
      const st = readBansosState();
      const text = params.action === "relay_status"
        ? formatBansosState(st)
        : `code-server: ${cs.running ? `RUNNING (pid=${cs.pid})` : "STOPPED"}\n${formatBansosState(st)}`;
      return { content: [{ type: "text", text }], details: {} };
    },
  });

  pi.registerTool({
    name: "android_modules",
    label: "Manage, Check & Update Dev Tools/Modules",
    description: "Inspect, install, remove, run, check updates, or update all base tools and optional dev modules (rust, go, web_rn, python, server, reverse, blood) inside the shared Ubuntu 26.04 rootfs with refreshed module PATH immediately (no Pi restart needed).",
    promptSnippet: "Check, install, remove, run, check updates, or update all tools and modules (incl. Blood)",
    parameters: Type.Object({
      action: StringEnum(["status", "install", "remove", "run", "check_updates", "update"] as const),
      module: Type.Optional(StringEnum(["rust", "go", "web_rn", "python", "server", "reverse", "blood", "all"] as const, { description: "Target module for install/remove" })),
      target: Type.Optional(StringEnum(["all", "scripts", "apt", "node", "kotlin", "gradle", "code_server", "pi", "bansos", "sdk", "rust", "go", "web_rn", "python", "server", "reverse", "blood"] as const, { description: "Target tool/module for action='update' (default: all)" })),
      bin: Type.Optional(Type.String({ description: "Executable to run when action='run' (e.g. cargo, go, pnpm, expo, uv, ruff, http, sqlite3, caddy, cloudflared, jadx, apktool, blood)" })),
      args: Type.Optional(Type.Array(Type.String(), { description: "Arguments array passed to bin when action='run'" })),
      cwd: Type.Optional(Type.String({ description: "Working directory for action='run' (default: current cwd)" })),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      if (params.action === "run") {
        if (!params.bin) {
          return { content: [{ type: "text", text: "Provide 'bin' when action='run'." }], details: { exitCode: 1 } };
        }
        const workDir = params.cwd ? resolve(ctx.cwd, params.cwd) : ctx.cwd;
        const res = await runCmd(params.bin, params.args || [], workDir, 600_000);
        return { content: [{ type: "text", text: `Exit ${res.code}\n${res.output || "(no output)"}` }], details: { exitCode: res.code } };
      }
      try {
        if (existsSync("/etc/profile.d") && !existsSync("/etc/profile.d/android-ide-modules.sh")) {
          writeFileSync("/etc/profile.d/android-ide-modules.sh", "# created by android-ide\n");
        }
      } catch {
        // ignore if non-root
      }
      const args = params.action === "status"
        ? ["status"]
        : params.action === "check_updates"
          ? ["check-updates"]
          : params.action === "update"
            ? ["update", params.target || params.module || "all"]
            : [params.action, params.module || "status"];
      const res = await runCmd("android-modules", args, ctx.cwd, 900_000);
      return { content: [{ type: "text", text: `Exit ${res.code}\n${res.output}` }], details: { exitCode: res.code } };
    },
  });

  pi.registerTool({
    name: "android_apk_reverse",
    label: "APK Reverse Engineering (jadx + apktool)",
    description: "Decompile an APK to Java/Kotlin sources using jadx, decode resources/smali with apktool, or rebuild a decoded folder back into an APK (requires reverse module).",
    promptSnippet: "Decompile, decode, or rebuild APKs using jadx and apktool",
    parameters: Type.Object({
      action: StringEnum(["jadx", "apktool_decode", "apktool_build"] as const),
      target: Type.String({ description: "APK path (for jadx/apktool_decode) or decoded project folder (for apktool_build)" }),
      outputDir: Type.Optional(Type.String({ description: "Output directory or rebuilt APK path" })),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const target = resolve(ctx.cwd, params.target);
      if (params.action === "jadx") {
        const outDir = params.outputDir ? resolve(ctx.cwd, params.outputDir) : `${target}-jadx`;
        const res = await runCmd("jadx", ["-d", outDir, target], ctx.cwd, 300_000);
        return { content: [{ type: "text", text: `Exit ${res.code} (out: ${outDir})\n${res.output}` }], details: { exitCode: res.code, outputDir: outDir } };
      }
      if (params.action === "apktool_decode") {
        const outDir = params.outputDir ? resolve(ctx.cwd, params.outputDir) : `${target}-src`;
        const res = await runCmd("apktool", ["d", "-f", "-o", outDir, target], ctx.cwd, 300_000);
        return { content: [{ type: "text", text: `Exit ${res.code} (out: ${outDir})\n${res.output}` }], details: { exitCode: res.code, outputDir: outDir } };
      }
      const outApk = params.outputDir ? resolve(ctx.cwd, params.outputDir) : `${target}-rebuilt.apk`;
      const res = await runCmd("apktool", ["b", "-o", outApk, target], ctx.cwd, 300_000);
      return { content: [{ type: "text", text: `Exit ${res.code} (apk: ${outApk})\n${res.output}` }], details: { exitCode: res.code, apkPath: outApk } };
    },
  });

  pi.registerTool({
    name: "android_server_control",
    label: "Control Caddy & cloudflared Tunnel",
    description: "Start, stop, or inspect a background Caddy static file server and optional Cloudflare quick tunnel (trycloudflare.com). Requires server module.",
    promptSnippet: "Start/stop/check Caddy server and cloudflared tunnel",
    parameters: Type.Object({
      action: StringEnum(["status", "start_caddy", "stop_caddy", "start_tunnel", "stop_tunnel"] as const),
      folder: Type.Optional(Type.String({ description: "Root folder for Caddy file server (default: current cwd)" })),
      port: Type.Optional(Type.Number({ description: "Local port for Caddy or tunnel target (default: 8000)" })),
    }),
    async execute(_id, params, _signal, _onUpdate, ctx) {
      const checkPid = (pidFile: string): { running: boolean; pid?: number } => {
        if (!existsSync(pidFile)) return { running: false };
        const pid = Number(readFileSync(pidFile, "utf8").trim());
        if (Number.isFinite(pid) && pid > 0 && isPidAlive(pid)) return { running: true, pid };
        try { unlinkSync(pidFile); } catch {}
        return { running: false };
      };
      const stopPid = (pidFile: string, label: string): string => {
        const st = checkPid(pidFile);
        if (!st.running || !st.pid) return `${label} is not running.`;
        try { process.kill(st.pid, "SIGTERM"); } catch {}
        try { unlinkSync(pidFile); } catch {}
        return `Stopped ${label} (pid=${st.pid}).`;
      };
      const port = params.port || 8000;
      if (params.action === "stop_caddy") return { content: [{ type: "text", text: stopPid(CADDY_PID_FILE, "caddy") }], details: {} };
      if (params.action === "stop_tunnel") return { content: [{ type: "text", text: stopPid(CF_PID_FILE, "cloudflared") }], details: {} };
      if (params.action === "start_caddy") {
        const st = checkPid(CADDY_PID_FILE);
        if (st.running) return { content: [{ type: "text", text: `caddy already running (pid=${st.pid})` }], details: {} };
        if (!existsSync("/usr/local/bin/caddy")) return { content: [{ type: "text", text: "caddy not installed (run android_modules install server)." }], details: { exitCode: 1 } };
        const dir = params.folder ? resolve(ctx.cwd, params.folder) : ctx.cwd;
        const fd = openSync(CADDY_LOG_FILE, "a");
        const child = spawn("/usr/local/bin/caddy", ["file-server", "--listen", `127.0.0.1:${port}`, "--root", dir], {
          cwd: dir, env: buildEnv(), detached: true, stdio: ["ignore", fd, fd],
        });
        child.unref();
        if (child.pid) writeFileSync(CADDY_PID_FILE, String(child.pid));
        return { content: [{ type: "text", text: `Started caddy (pid=${child.pid}) at http://127.0.0.1:${port} (root: ${dir})` }], details: {} };
      }
      if (params.action === "start_tunnel") {
        const st = checkPid(CF_PID_FILE);
        if (st.running) return { content: [{ type: "text", text: `cloudflared already running (pid=${st.pid})` }], details: {} };
        if (!existsSync("/usr/local/bin/cloudflared")) return { content: [{ type: "text", text: "cloudflared not installed (run android_modules install server)." }], details: { exitCode: 1 } };
        writeFileSync(CF_LOG_FILE, "");
        const fd = openSync(CF_LOG_FILE, "a");
        const child = spawn("/usr/local/bin/cloudflared", ["tunnel", "--url", `http://127.0.0.1:${port}`], {
          cwd: ctx.cwd, env: buildEnv(), detached: true, stdio: ["ignore", fd, fd],
        });
        child.unref();
        if (child.pid) writeFileSync(CF_PID_FILE, String(child.pid));
        await new Promise((r) => setTimeout(r, 3500));
        const logText = existsSync(CF_LOG_FILE) ? readFileSync(CF_LOG_FILE, "utf8") : "";
        const m = logText.match(/https:\/\/[a-z0-9-]+\.trycloudflare\.com/i);
        return { content: [{ type: "text", text: `Started cloudflared (pid=${child.pid}) -> http://127.0.0.1:${port}${m ? `\nURL: ${m[0]}` : `\nLog: ${CF_LOG_FILE}`}` }], details: { url: m?.[0] } };
      }
      const c = checkPid(CADDY_PID_FILE);
      const t = checkPid(CF_PID_FILE);
      const logText = existsSync(CF_LOG_FILE) ? readFileSync(CF_LOG_FILE, "utf8") : "";
      const urlMatch = t.running ? logText.match(/https:\/\/[a-z0-9-]+\.trycloudflare\.com/i) : null;
      return {
        content: [{
          type: "text",
          text: `caddy: ${c.running ? `RUNNING (pid=${c.pid})` : "STOPPED"}\ncloudflared: ${t.running ? `RUNNING (pid=${t.pid})${urlMatch ? ` ${urlMatch[0]}` : ""}` : "STOPPED"}`,
        }],
        details: {},
      };
    },
  });

  pi.registerCommand("android", {
    description: "Show Android IDE toolchain, code-server and pi-bansos status",
    handler: async (_args, ctx) => {
      const res = await runCmd("android-doctor", [], ctx.cwd, 30_000);
      const cs = getCodeServerStatus();
      ctx.ui.notify(
        `code-server: ${cs.running ? `ON (pid=${cs.pid})` : "OFF"}\n${res.output}`,
        "info",
      );
    },
  });

  pi.registerCommand("android-ide", {
    description: "Control code-server: /android-ide [start|stop|status]",
    handler: async (args, ctx) => {
      const sub = (args || "status").trim();
      if (sub === "start") ctx.ui.notify(startCodeServer(ctx.cwd, 8080, "none"), "info");
      else if (sub === "stop") ctx.ui.notify(stopCodeServer(), "info");
      else {
        const cs = getCodeServerStatus();
        ctx.ui.notify(cs.running ? `code-server ON (pid=${cs.pid})` : "code-server OFF", "info");
      }
    },
  });

  pi.registerCommand("android-build", {
    description: "Run Gradle build: /android-build [task]",
    handler: async (args, ctx) => {
      const task = (args || "assembleDebug").trim();
      ctx.ui.notify(`Running gradle ${task}...`, "info");
      const res = await runCmd("android-build", [task, ""], ctx.cwd, 600_000);
      ctx.ui.notify(`Exit ${res.code}\n${res.output.slice(-600)}`, res.code === 0 ? "info" : "error");
    },
  });

  pi.registerCommand("android-update", {
    description: "Check or update all plugin tools: /android-update [check|all|<tool>]",
    handler: async (args, ctx) => {
      const sub = (args || "check").trim();
      const cmdArgs = sub === "check" || sub === "check-updates" ? ["check-updates"] : ["update", sub];
      ctx.ui.notify(`Running android-modules ${cmdArgs.join(" ")}...`, "info");
      const res = await runCmd("android-modules", cmdArgs, ctx.cwd, 900_000);
      ctx.ui.notify(`Exit ${res.code}\n${res.output.slice(-1200)}`, res.code === 0 ? "info" : "error");
    },
  });
}
