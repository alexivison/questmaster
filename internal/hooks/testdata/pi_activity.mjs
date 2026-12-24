import assert from "node:assert/strict";
import { mkdir, mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { installPiHookStub } from "./pi_hook_stub.mjs";

const extensionPath = process.argv[2];
const root = await mkdtemp(join(tmpdir(), "qm-pi-activity-"));
const sessionID = `qm-pi-activity-${process.pid}`;
const runtimeDir = join("/tmp", sessionID);
const hooks = installPiHookStub();
await mkdir(runtimeDir, { mode: 0o700 });
process.env.QUESTMASTER_SESSION = sessionID;
process.env.QUESTMASTER_ROLE = "worker"; // only a worker's thinking is recorded
process.env.PI_HOME = root;

const { default: extension } = await import(pathToFileURL(extensionPath));
const handlers = new Map();
const subagentHandlers = new Map();
extension({
	on(event, handler) { handlers.set(event, handler); },
	events: { on(event, handler) { subagentHandlers.set(event, handler); } },
	registerMessageRenderer() {},
	registerEntryRenderer() {},
	registerCommand() {},
	appendEntry() {},
	sendMessage() {},
	getThinkingLevel() { return "high"; },
});
const context = {
	cwd: "/workspace",
	model: { provider: "openai-codex", id: "gpt-test", contextWindow: 1000 },
	sessionManager: { getSessionId: () => "pi-session", getSessionFile: () => "session.jsonl" },
	getContextUsage: () => ({ tokens: 42, contextWindow: 1000, percent: 4.2 }),
};
const finalText = `${"猫".repeat(1501)}\n\nsecond paragraph\n\nthird paragraph\n\nfourth paragraph`;
let stopped = false;
try {
	await handlers.get("session_start")({}, context);
	await handlers.get("before_agent_start")({ prompt: "Check the config\n\n  then   report" }, context);
	const workingStartedAt = Date.now();
	await handlers.get("agent_start")({}, context);
	await new Promise((resolve) => setTimeout(resolve, 220));
	assert(Date.now() - workingStartedAt < 250, "working status should reach the hook promptly");
	assert(hooks.calls.some(({ args }) => args[2] === "agent_start"), "working status did not reach the hook");
	const startPayload = hooks.calls.find(({ args }) => args[2] === "before_agent_start")?.payload;
	assert.equal(startPayload?.prompt, "Check the config then report", "the prompt line stays flattened");
	assert.equal(startPayload?.prompt_text, "Check the config\n\n  then   report", "the prompt text keeps its line breaks");
	await handlers.get("turn_start")({ turnIndex: 1 }, context);
	// Streamed deltas other than thinking are never forwarded; thinking has its own block below.
	for (const type of ["text_delta", "toolcall_delta"]) {
		await handlers.get("message_update")({ assistantMessageEvent: { type, delta: "private thinking text" } }, context);
	}
	const narrationEventAt = Date.now();
	await handlers.get("message_update")({
		message: { role: "assistant", content: [{ type: "text", text: "Checking this now." }] },
		assistantMessageEvent: { type: "text_end", content: "Checking this now." },
	}, context);
	const pairBatchStart = hooks.batches.length;
	await handlers.get("tool_execution_start")({ toolCallId: "fast-tool", toolName: "bash", args: { command: "echo fast" } }, context);
	await new Promise((resolve) => setTimeout(resolve, 35));
	await handlers.get("tool_execution_end")({ toolCallId: "fast-tool", toolName: "bash" }, context);
	await new Promise((resolve) => setTimeout(resolve, 220));
	const pairBatches = hooks.batches.slice(pairBatchStart).filter((batch) => batch.some(({ payload }) => payload.tool?.call_id === "fast-tool"));
	assert.equal(pairBatches.length, 1, `tool start/end used ${pairBatches.length} hook batches`);
	assert.deepEqual(pairBatches[0].map(({ action }) => action).slice(-2), ["tool_execution_start", "tool_execution_end"]);
	await handlers.get("tool_execution_start")({ toolCallId: "tool-1", toolName: "bash", args: { command: "echo hi" } }, context);
	await handlers.get("tool_execution_end")({ toolCallId: "tool-1", toolName: "bash", isError: false }, context);
	await handlers.get("tool_execution_start")({ toolCallId: "tool-2", toolName: "ask_user", args: { question: "Choose a target" } }, context);
	await handlers.get("tool_execution_end")({ toolCallId: "tool-2", toolName: "ask_user", isError: false }, context);
	await handlers.get("turn_end")({
		turnIndex: 1,
		message: { role: "assistant", content: [{ type: "toolCall", id: "tool-1", name: "bash" }], usage: { input: 12 } },
		toolResults: [{ isError: false }],
	}, context);
	await handlers.get("agent_end")({
		messages: [{ role: "assistant", content: [{ type: "text", text: finalText }], usage: { output: 8 } }],
	}, context);
	await handlers.get("agent_settled")({ aborted: false }, context);
	const errorText = `Your authentication token has expired. Please try refreshing it. ${"x".repeat(1600)}`;
	await handlers.get("before_agent_start")({ prompt: "You are a smoke-test worker" }, context);
	await handlers.get("agent_start")({}, context);
	await handlers.get("agent_end")({
		messages: [{ role: "assistant", content: [], stopReason: "error", errorMessage: errorText }],
	}, context);
	await handlers.get("agent_settled")({ aborted: false }, context);
	await subagentHandlers.get("subagents:started")({ id: "subagent-1", type: "Explore", description: "x".repeat(2_000) });
	await subagentHandlers.get("subagents:completed")({ id: "subagent-1", type: "Explore", description: "private task" });
	await subagentHandlers.get("subagents:started")({ id: "subagent-2", type: "Plan" });
	await subagentHandlers.get("subagents:failed")({ id: "subagent-2", type: "Plan" });
	await handlers.get("session_shutdown")();
	stopped = true;

	const entries = hooks.calls;
	assert.deepEqual(entries.map((entry) => entry.args[2]), [
		"session_start", "before_agent_start", "agent_start", "say", "tool_execution_start", "tool_execution_end",
		"tool_execution_start", "tool_execution_end",
		"waiting_for_user", "tool_execution_start", "tool_execution_end", "turn_end", "agent_settled",
		"before_agent_start", "agent_start", "agent_settled", "subagent_start", "subagent_stop", "subagent_start", "subagent_stop", "session_shutdown",
	]);
	assert.equal(entries[3].payload.message.content, "Checking this now.");
	assert(entries[3].payload.occurred_at_ms >= narrationEventAt, "say timestamp should come from its text event");
	assert(entries[3].payload.occurred_at_ms <= entries[4].payload.occurred_at_ms, "say timestamp should precede its tool action");
	assert.equal(entries[4].payload.tool.name, "bash");
	assert.equal(entries[4].payload.tool_call_id, "fast-tool");
	assert.equal(entries[4].payload.tool_name, "bash");
	assert.deepEqual(entries[4].payload.args, { command: "echo fast" });
	assert.equal(entries[5].payload.tool_call_id, "fast-tool");
	assert.equal(entries[5].payload.tool_name, "bash");
	assert.equal(entries[6].payload.tool.name, "bash");
	assert.equal(entries[6].payload.tool_call_id, "tool-1");
	assert.equal(entries[7].payload.tool_call_id, "tool-1");
	assert.equal(entries[6].payload.tool.summary, "bash: echo hi");
	assert.equal(entries[8].payload.prompt, "Choose a target");
	assert.equal(entries[9].payload.tool.name, "ask_user");
	assert.equal(entries[11].args[2], "turn_end");
	assert.equal(Array.from(entries[12].payload.message.content).length, 1_500);
	assert(!entries[12].payload.message.content.includes("second paragraph"));
	assert.equal(entries[12].payload.turn.index, 1);
	assert.equal(entries[12].payload.turn.tool_calls, 1);
	assert.equal(entries[12].payload.usage.last.output, 8);
	assert.deepEqual(entries[12].payload.recent.slice(-3), ["second paragraph", "third paragraph", "fourth paragraph"]);
	assert.equal(entries[15].payload.stopReason, "error");
	assert.equal(Array.from(entries[15].payload.errorMessage).length, 1_500, "agent_end error message should be capped");
	assert(entries[15].payload.errorMessage.startsWith("Your authentication token has expired."));
	assert.equal(entries[15].payload.message, undefined, "empty error turn should not forward assistant text");
	assert(!JSON.stringify(entries).includes("private thinking text"));
	assert.deepEqual(entries.slice(-5, -1).map(({ args }) => args[2]), ["subagent_start", "subagent_stop", "subagent_start", "subagent_stop"]);
	assert.equal(entries.at(-5).payload.subagent_id, "subagent-1");
	assert.equal(entries.at(-5).payload.agent_type, "Explore");
	assert.equal(entries.at(-5).payload.description, "x".repeat(1_024), "a subagent start forwards its description, capped");
	assert.equal(entries.at(-4).payload.description, undefined, "a subagent stop forwards no description");
	// The extension is loaded with -e from Questmaster's state directory, so it
	// no longer writes an install marker into Pi's extensions directory.
	await assert.rejects(readFile(join(root, "agent", "extensions", ".questmaster-installed"), "utf8"), { code: "ENOENT" });

	const progressStart = entries.length;
	const providerEvent = handlers.get("provider_stream_event");
	const codex = { api: "openai-codex-responses", provider: "openai-codex" };
	const openai = { api: "openai-responses", provider: "openai" };
	const azure = { api: "azure-openai-responses", provider: "azure" };
	const part = (item_id, text) => ({ type: "response.reasoning_summary_part.done", item_id, part: { type: "summary_text", text } });
	const heading = "Reviewing the _index_\tchanges";
	const privateText = "**Hidden draft**";
	const completed = (id, text) => ({
		type: "response.output_item.done",
		item: { type: "reasoning", id, status: "completed", summary: [{ type: "summary_text", text }], content: [{ type: "reasoning_text", text: privateText }] },
	});
	await handlers.get("session_start")({}, context);
	stopped = false;
	await providerEvent({ ...codex, data: part("idle", "**Idle progress**") }, context);
	await handlers.get("agent_start")({}, context);
	await handlers.get("turn_start")({ turnIndex: 1 }, context);
	for (const [api, data] of [
		["anthropic-messages", { type: "content_block_delta", delta: { type: "thinking_delta", thinking: privateText } }],
		["bedrock-converse-stream", { contentBlockDelta: { delta: { reasoningContent: { text: privateText } } } }],
		["google-generative-ai", { candidates: [{ content: { parts: [{ thought: true, text: privateText }] } }] }],
		["google-vertex", { candidates: [{ content: { parts: [{ thought: true, text: privateText }] } }] }],
		["openai-completions", { choices: [{ delta: { reasoning_details: [{ type: "reasoning.summary", summary: privateText }] } }] }],
		["mistral-conversations", { choices: [{ delta: { content: [{ type: "thinking", thinking: [{ text: privateText }] }] } }] }],
		["pi-messages", { type: "thinking_end", content: privateText }],
		["custom-api", part("lookalike", privateText)],
	]) {
		await providerEvent({ api, data }, context);
	}
	for (const data of [
		{ type: "response.reasoning_text.delta", delta: privateText },
		{ type: "response.reasoning_summary_text.delta", delta: privateText },
		{ ...part("interrupted", privateText), status: "incomplete" },
		{ type: "response.reasoning_summary_part.done", part: { type: "reasoning_text", text: privateText } },
		{ type: "response.output_item.done", item: { type: "reasoning", content: [{ type: "reasoning_text", text: privateText }] } },
		{ type: "response.output_item.done", item: { type: "reasoning", status: "incomplete", summary: [{ type: "summary_text", text: privateText }] } },
		{ type: "response.output_item.done", item: { type: "message", summary: [{ type: "summary_text", text: privateText }] } },
		part("inline", "A **bold phrase** inside summary prose"),
	]) {
		await providerEvent({ ...codex, data }, context);
	}
	await providerEvent({ ...codex, data: part("first", " \x1b[1m**" + heading + "\u202e**\x1b[0m\n\nSummary body.") }, context);
	await handlers.get("message_update")({ assistantMessageEvent: { type: "thinking_end", content: privateText } }, context);
	await handlers.get("message_update")({ assistantMessageEvent: { type: "text_end", content: "The index looks good." } }, context);
	await providerEvent({ ...codex, data: completed("first", "**Stale repeat**") }, context);
	await handlers.get("turn_end")({}, context);
	await handlers.get("turn_start")({ turnIndex: 2 }, context);
	await providerEvent({ ...openai, data: completed("second", "A summary paragraph.\n\n**Checking the test run**") }, context);
	await providerEvent({ ...azure, data: part("third", "**" + "試".repeat(100) + "**") }, context);
	await handlers.get("turn_end")({}, context);
	await handlers.get("turn_start")({ turnIndex: 3 }, context);
	await providerEvent({ ...azure, data: part("fourth", "**" + "試".repeat(100) + "**") }, context);
	await handlers.get("ui_prompt_start")({ title: "Choose a target" }, context);
	await providerEvent({ ...openai, data: completed("waiting", "**Waiting progress**") }, context);
	await handlers.get("session_shutdown")();
	stopped = true;
	const progressEntries = entries.slice(progressStart);
	const shortHeading = "試".repeat(79) + "…";
	assert.deepEqual(progressEntries.filter(({ args }) => args[2] === "progress").map(({ payload }) => payload), [
		{ session_id: sessionID, progress: "Reviewing the index changes" },
		{ session_id: sessionID, progress: "" },
		{ session_id: sessionID, progress: "Checking the test run" },
		{ session_id: sessionID, progress: shortHeading },
		{ session_id: sessionID, progress: shortHeading },
	]);
	assert(!progressEntries.filter(({ args }) => args[2] !== "progress").some(({ payload }) => JSON.stringify(payload).includes("Reviewing the index changes")));
	// A completed thinking block is recorded by its own action and nothing else carries it.
	const nonThinking = progressEntries.filter(({ args }) => args[2] !== "thinking");
	assert(!JSON.stringify(nonThinking).includes("Hidden draft"));
	assert(!JSON.stringify(progressEntries).includes("Summary body."));
	assert.deepEqual(progressEntries.filter(({ args }) => args[2] === "thinking").map(({ payload }) => payload.message.content), [privateText]);

	// Thinking blocks: one hook per completed block, no activity snapshot.
	const thinkingFrom = entries.length;
	await handlers.get("session_start")({}, context);
	stopped = false;
	const update = (assistantMessageEvent) => handlers.get("message_update")({ assistantMessageEvent }, context);
	await update({ type: "thinking_start", contentIndex: 0 });
	await update({ type: "thinking_delta", contentIndex: 0, delta: "partial " });
	await update({ type: "thinking_end", contentIndex: 0, content: "Whole first block." });
	await update({ type: "thinking_start", contentIndex: 1 });
	await update({ type: "thinking_delta", contentIndex: 1, delta: "Fallback " });
	await update({ type: "thinking_delta", contentIndex: 1, delta: "block." });
	await update({ type: "thinking_end", contentIndex: 1 });
	await update({ type: "thinking_start", contentIndex: 2 });
	await update({ type: "thinking_end", contentIndex: 2, content: "  " });
	await update({ type: "thinking_start", contentIndex: 3 });
	for (let i = 0; i < 20; i++) await update({ type: "thinking_delta", contentIndex: 3, delta: "x".repeat(1024) });
	await update({ type: "thinking_end", contentIndex: 3 });
	await handlers.get("session_shutdown")();
	stopped = true;
	const thinking = entries.slice(thinkingFrom).filter(({ args }) => args[2] === "thinking");
	assert.deepEqual(thinking.map(({ payload }) => payload.message.content), ["Whole first block.", "Fallback block.", "x".repeat(4 * 1024)]);
	assert.deepEqual(Object.keys(thinking[0].payload).sort(), ["message", "occurred_at_ms", "session_id"]);
	assert.equal(thinking[0].payload.session_id, sessionID);
	assert.equal(thinking[0].payload.message.role, "assistant");
	assert.equal(typeof thinking[0].payload.occurred_at_ms, "number");

	// A master's thinking is recorded as a worker's is: its row and chat show it while the turn runs.
	process.env.QUESTMASTER_ROLE = "master";
	const masterHandlers = new Map();
	extension({
		on(event, handler) { masterHandlers.set(event, handler); },
		events: { on() {} },
		registerMessageRenderer() {},
		registerEntryRenderer() {},
		registerCommand() {},
		appendEntry() {},
		sendMessage() {},
		getThinkingLevel() { return "high"; },
	});
	const masterFrom = entries.length;
	stopped = false;
	await masterHandlers.get("session_start")({}, context);
	await masterHandlers.get("message_update")({ assistantMessageEvent: { type: "thinking_end", contentIndex: 0, content: "A master's block." } }, context);
	const longPath = `/workspace/${"é".repeat(1100)}`;
	await masterHandlers.get("tool_execution_start")({ toolCallId: "read-1", toolName: "read", args: { path: longPath, content: "file body", limit: 5 } }, context);
	await masterHandlers.get("session_shutdown")();
	stopped = true;
	assert.deepEqual(entries.slice(masterFrom).filter(({ args }) => args[2] === "thinking").map(({ payload }) => payload.message.content), ["A master's block."]);
	const readStart = entries.slice(masterFrom).find(({ args }) => args[2] === "tool_execution_start");
	assert.deepEqual(readStart.payload.args, { path: Array.from(longPath).slice(0, 1_024).join("") }, "a file tool forwards its path, capped, and no other argument");
} finally {
	if (!stopped) await handlers.get("session_shutdown")?.();
	await rm(runtimeDir, { recursive: true, force: true });
	await rm(root, { recursive: true, force: true });
}
