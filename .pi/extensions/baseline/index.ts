/**
 * Baseline checks for the pi coding agent. Managed by the baseline: do not edit.
 *
 * Claude Code runs the same .baseline/agent_hook.py through the hooks in .claude/settings.json:
 * - session start (SessionStart): tell the user what is not set up (Git hooks, required skills);
 * - before each user prompt (UserPromptSubmit): warn when the context is large, from pi's context usage;
 * - before edit and write (PreToolUse Edit|Write): refuse files the baseline manages;
 * - after edit and write (PostToolUse Edit|Write): lint the Markdown and the AGENTS.md block;
 * - before bash (PreToolUse Bash): the shell checks of the repo's profiles (apple, ops, device, herdr);
 * - after bash (PostToolUse Bash): the after-edit checks for files the command changed.
 * A refusal blocks the tool call; a problem found afterwards is added to the tool result as an error.
 *
 * Pi loads project extensions only after the user trusts the project (/trust).
 */
import { spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { resolve } from "node:path";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const EDIT_TOOLS = new Set(["edit", "write"]);
const TIMEOUT_MS = 60_000;

type HookResult = { code: number; stdout: string; stderr: string };

export default function (pi: ExtensionAPI) {
	let root: string | undefined;
	let notice = "";

	// pi.exec() gives the child no stdin; the Bash hooks read Claude Code's JSON payload there.
	const hook = (args: string[], input?: unknown, signal?: AbortSignal) =>
		new Promise<HookResult>((done) => {
			const out = { code: -1, stdout: "", stderr: "" };
			const child = spawn("python3", ["-I", resolve(root ?? ".", ".baseline/agent_hook.py"), ...args], {
				cwd: root,
				signal,
				timeout: TIMEOUT_MS,
			});
			child.stdout.setEncoding("utf8").on("data", (chunk: string) => (out.stdout += chunk));
			child.stderr.setEncoding("utf8").on("data", (chunk: string) => (out.stderr += chunk));
			child.stdin.on("error", () => undefined); // the hook may exit before it reads
			child.on("error", () => done(out));
			child.on("close", (code) => done({ ...out, code: code ?? -1 }));
			child.stdin.end(input === undefined ? "" : JSON.stringify(input));
		});

	const bashInput = (input: unknown) => {
		const command = (input as { command?: unknown } | undefined)?.command;
		return typeof command === "string" ? { tool_name: "Bash", tool_input: { command } } : undefined;
	};

	const editedPath = (input: unknown, cwd: string) => {
		const path = (input as { path?: unknown } | undefined)?.path;
		return typeof path === "string" && path ? resolve(cwd, path) : undefined;
	};

	pi.on("session_start", async (_event, ctx) => {
		const top = await pi.exec("git", ["rev-parse", "--show-toplevel"], { cwd: ctx.cwd, timeout: TIMEOUT_MS });
		const dir = top.code === 0 ? top.stdout.trim() : ctx.cwd;
		// Without the hook, python3 would exit 2 and every call would look refused.
		root = existsSync(resolve(dir, ".baseline/agent_hook.py")) ? dir : undefined;
		if (!root) return;
		const out = await hook(["session-start", "--agent", "pi"]);
		notice = out.code === 0 ? out.stdout.trim() : "";
		if (notice && ctx.hasUI) ctx.ui.notify(notice, "warning");
	});

	// The session-start notice reaches the model once, with the first prompt; the context warning with each.
	pi.on("before_agent_start", async (event, ctx) => {
		if (!root || event.messageType !== "user") return undefined;
		const parts = notice ? [notice] : [];
		notice = "";
		const tokens = ctx.getContextUsage()?.tokens;
		if (tokens != null) {
			const out = await hook(["prompt", "--tokens", String(Math.round(tokens))], undefined, ctx.signal);
			try {
				const warning = out.code === 0 && out.stdout.trim() ? JSON.parse(out.stdout) : undefined;
				const context = warning?.hookSpecificOutput?.additionalContext;
				if (typeof context === "string" && context) parts.push(context);
				if (typeof warning?.systemMessage === "string" && ctx.hasUI) ctx.ui.notify(warning.systemMessage, "warning");
			} catch {
				// not JSON: no warning
			}
		}
		if (!parts.length) return undefined;
		return { message: { customType: "baseline", content: parts.join("\n"), display: false } };
	});

	pi.on("tool_call", async (event, ctx) => {
		if (!root) return undefined;
		if (event.toolName === "bash") {
			const input = bashInput(event.input);
			if (!input) return undefined;
			const out = await hook(["pre-bash"], input, ctx.signal);
			if (out.code === 2) return { block: true, reason: out.stderr.trim() };
			return undefined;
		}
		if (!EDIT_TOOLS.has(event.toolName)) return undefined;
		const path = editedPath(event.input, ctx.cwd);
		if (!path) return undefined;
		const out = await hook(["pre-edit", path], undefined, ctx.signal);
		if (out.code === 2) return { block: true, reason: out.stderr.trim() };
		return undefined;
	});

	// A failed edit changed nothing. A command that exits non-zero (pi reports it as an error) may have changed
	// files, and post-bash judges them with the command that wrote them, so it runs after every completed call.
	pi.on("tool_result", async (event, ctx) => {
		if (!root) return undefined;
		let out: HookResult;
		let what: string;
		if (event.toolName === "bash") {
			const input = bashInput(event.input);
			if (!input) return undefined;
			out = await hook(["post-bash"], input, ctx.signal);
			what = "command";
		} else if (EDIT_TOOLS.has(event.toolName) && !event.isError) {
			const path = editedPath(event.input, ctx.cwd);
			if (!path) return undefined;
			out = await hook(["post-edit", path], undefined, ctx.signal);
			what = "edit";
		} else {
			return undefined;
		}
		if (out.code !== 2) return undefined;
		const text = `Baseline check failed after this ${what}. Fix it before you go on:\n${out.stderr.trim()}`;
		return { content: [...event.content, { type: "text" as const, text }], isError: true };
	});
}
