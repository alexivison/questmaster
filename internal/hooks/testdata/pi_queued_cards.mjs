import assert from "node:assert/strict";
import { connect } from "node:net";
import { readFile, mkdir, mkdtemp, rm, stat } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";
import { installPiHookStub } from "./pi_hook_stub.mjs";

// Checks the list of cards the extension has accepted but Pi has not started
// (pi-queued.json in the runtime directory), which a headless launcher's jump
// reads because Pi's clear_queue does not report a card sent with sendMessage.
const extensionPath = process.argv[2];
assert.ok(process.env.QUESTMASTER_STATE_ROOT, "test must isolate spawned hook state");
const sessionID = `qm-pi-queued-${process.pid}`;
// The socket path must stay under 104 bytes, so the runtime root is short.
const runtimeRoot = await mkdtemp(join(tmpdir(), "qmq"));
const runtimeDir = join(runtimeRoot, sessionID);
const socketPath = join(runtimeDir, "pi.sock");
const listPath = join(runtimeDir, "pi-queued.json");
const stub = installPiHookStub();
await mkdir(runtimeDir, { mode: 0o700 });
process.env.QUESTMASTER_SESSION = sessionID;
process.env.QUESTMASTER_RUNTIME_DIR = runtimeDir;

const { default: extension } = await import(pathToFileURL(extensionPath));
const handlers = new Map();
const messages = [];
const pi = {
	on(event, handler) { handlers.set(event, handler); },
	events: { on() {} },
	sendMessage(message, options) { messages.push({ message, options }); },
	sendUserMessage() {},
	registerMessageRenderer() {},
	registerEntryRenderer() {},
	registerCommand() {},
	appendEntry() {},
	getThinkingLevel() { return "high"; },
};
extension(pi);

const context = {
	cwd: "/workspace",
	sessionManager: { getSessionId: () => "pi-session", getSessionFile: () => "session.jsonl" },
};
const settle = () => new Promise((resolve) => setTimeout(resolve, 20));

let requests = 0;
async function send(message) {
	const id = `req-${++requests}`;
	return new Promise((resolve, reject) => {
		const socket = connect(socketPath);
		let response = "";
		socket.on("error", reject);
		socket.on("data", (data) => { response += data; });
		socket.on("end", () => resolve(JSON.parse(response)));
		socket.on("connect", () => socket.write(JSON.stringify({ id, message }) + "\n"));
	});
}

// listed is what the launcher would read: the card texts, oldest first, or null
// when there is no file.
async function listed() {
	try {
		return JSON.parse(await readFile(listPath, "utf8")).messages;
	} catch (error) {
		if (error.code === "ENOENT") return null;
		throw error;
	}
}

// start plays what Pi does when a queued card leaves the queue and becomes a
// message of the run.
function start(card) {
	return handlers.get("message_start")({ message: { role: "custom", customType: card.customType, content: card.content, display: true } }, context);
}

let stopped = false;
try {
	await handlers.get("session_start")({}, context);
	assert.equal(await listed(), null, "a new session lists nothing");

	// An accepted card is listed until Pi starts it, and the file is private.
	assert.equal((await send("first card")).status, "accepted");
	assert.deepEqual(await listed(), ["first card"]);
	const file = await stat(listPath);
	assert.equal(file.mode & 0o777, 0o600, "the list is private to the user");
	await start(messages.at(-1).message);
	assert.equal(await listed(), null, "a started card is no longer waiting");

	// Cards leave in the order Pi starts them, matched by their text.
	assert.equal((await send("[MASTER:qm-master-1] one")).status, "accepted");
	assert.equal((await send("[WORKER:qm-worker-1] two")).status, "accepted");
	assert.equal((await send("three")).status, "accepted");
	assert.deepEqual(await listed(), ["[MASTER:qm-master-1] one", "[WORKER:qm-worker-1] two", "three"]);
	await start(messages.at(-2).message);
	assert.deepEqual(await listed(), ["[MASTER:qm-master-1] one", "three"]);

	// Messages that are not a card of ours leave the list alone: Pi starts every
	// message, assistant and user ones included, and a card's text can come back
	// as the content of an ordinary user message.
	await handlers.get("message_start")({ message: { role: "assistant", content: [{ type: "text", text: "three" }] } }, context);
	await handlers.get("message_start")({ message: { role: "user", content: "three" } }, context);
	await handlers.get("message_start")({ message: { role: "custom", customType: "other.extension", content: "three" } }, context);
	await handlers.get("message_start")({}, context);
	assert.deepEqual(await listed(), ["[MASTER:qm-master-1] one", "three"]);

	// A custom message's content may be a list of text parts.
	await handlers.get("message_start")({ message: { role: "custom", customType: "questmaster.message", content: [{ type: "text", text: "thr" }, { type: "text", text: "ee" }] } }, context);
	assert.deepEqual(await listed(), ["[MASTER:qm-master-1] one"]);
	await start(messages.at(-3).message);
	assert.equal(await listed(), null);

	// The same text sent twice is two cards; one start accounts for one.
	assert.equal((await send("again")).status, "accepted");
	assert.equal((await send("again")).status, "accepted");
	assert.deepEqual(await listed(), ["again", "again"]);
	await start(messages.at(-1).message);
	assert.deepEqual(await listed(), ["again"]);
	await start(messages.at(-1).message);
	assert.equal(await listed(), null);

	// A card waiting out a compaction is listed while it waits and after it has
	// been sent, until Pi starts it.
	await handlers.get("session_before_compact")({ reason: "manual" }, context);
	assert.equal((await send("held card")).status, "queued");
	assert.deepEqual(await listed(), ["held card"]);
	await handlers.get("session_compact")({ reason: "manual" }, context);
	await settle();
	assert.equal(messages.at(-1).message.content, "held card");
	assert.deepEqual(await listed(), ["held card"], "a card Pi queued is still waiting");
	await start(messages.at(-1).message);
	assert.equal(await listed(), null);

	// A card Pi refuses is not waiting, whether it was refused at once or when the
	// held cards went out.
	const sendMessage = pi.sendMessage;
	pi.sendMessage = () => { throw new Error("runtime replaced"); };
	try {
		assert.equal((await send("refused at once")).status, "rejected");
		assert.equal(await listed(), null);
		await handlers.get("session_before_compact")({ reason: "manual" }, context);
		assert.equal((await send("refused when sent")).status, "queued");
		assert.deepEqual(await listed(), ["refused when sent"]);
		await handlers.get("session_compact")({ reason: "manual" }, context);
		await settle();
		assert.equal(await listed(), null);
	} finally {
		pi.sendMessage = sendMessage;
	}

	// The list is bounded: past 64 cards, a card is still delivered but not listed.
	const before = messages.length;
	for (let index = 0; index < 66; index += 1) assert.equal((await send(`bounded ${index}`)).status, "accepted");
	assert.equal(messages.length - before, 66, "every card is delivered");
	const bounded = await listed();
	assert.equal(bounded.length, 64);
	assert.equal(bounded[0], "bounded 0");
	assert.equal(bounded.at(-1), "bounded 63");

	// So is its text: a card that would pass 1 MiB in all is delivered, not listed.
	await handlers.get("session_start")({}, context);
	assert.equal(await listed(), null, "a restarted session drops the list");
	const big = "x".repeat(600 * 1024);
	assert.equal((await send(big)).status, "accepted");
	assert.equal((await send(big + "y")).status, "accepted");
	assert.deepEqual(await listed(), [big]);

	// Receipts: a card that reaches Pi mid-run or mid-compaction is reported queued, with its text,
	// and taken when Pi starts its message; a card on an idle agent is reported neither (the run's
	// before_agent_start records it).
	await handlers.get("session_start")({}, context);
	await settle();
	const mark = () => stub.calls.length;
	const since = (index) => stub.calls.slice(index).filter((call) => ["message_queued", "message_taken", "message_dropped"].includes(call.args[2]))
		.map((call) => [call.args[2], call.payload.prompt_text]);
	let at = mark();
	assert.equal((await send("idle card")).status, "accepted");
	await start(messages.at(-1).message);
	await settle();
	assert.deepEqual(since(at), [], "an idle agent's card is no receipt");

	await handlers.get("agent_start")({}, context);
	at = mark();
	assert.equal((await send("steered card")).status, "accepted");
	await settle();
	assert.deepEqual(since(at), [["message_queued", "steered card"]]);
	await start(messages.at(-1).message);
	await settle();
	assert.deepEqual(since(at), [["message_queued", "steered card"], ["message_taken", "steered card"]]);
	await start(messages.at(-1).message);
	await settle();
	assert.equal(since(at).length, 2, "a card is taken once");

	at = mark();
	await handlers.get("session_before_compact")({ reason: "manual" }, context);
	assert.equal((await send("compaction card")).status, "queued");
	await handlers.get("session_compact")({ reason: "manual" }, context);
	await settle();
	await start(messages.at(-1).message);
	await settle();
	assert.deepEqual(since(at), [["message_queued", "compaction card"], ["message_taken", "compaction card"]]);

	// A card held through a compaction that then starts a run on the idle agent was reported queued
	// already: its before_agent_start says so (the hook records nothing more), and a card that was
	// never reported does not.
	at = mark();
	await handlers.get("session_before_compact")({ reason: "manual" }, context);
	assert.equal((await send("held then idle")).status, "queued");
	await handlers.get("session_compact")({ reason: "manual" }, context);
	await settle();
	await handlers.get("before_agent_start")({ message: messages.at(-1).message }, context);
	await start(messages.at(-1).message);
	await settle();
	const starts = stub.calls.slice(at).filter((call) => call.args[2] === "before_agent_start");
	assert.equal(starts.length, 1);
	assert.equal(starts[0].payload.card_waiting, true);
	assert.deepEqual(since(at), [["message_queued", "held then idle"], ["message_taken", "held then idle"]]);
	at = mark();
	await handlers.get("before_agent_start")({ prompt: "typed by the user" }, context);
	await new Promise((resolve) => setTimeout(resolve, 250)); // past the hook batch delay
	assert.equal(stub.calls.slice(at).find((call) => call.args[2] === "before_agent_start").payload.card_waiting, undefined);

	// A waiting card Pi refuses when the held cards go out is dropped, and so is one still waiting when
	// the session ends: the agent never sees either.
	at = mark();
	pi.sendMessage = () => { throw new Error("runtime replaced"); };
	try {
		await handlers.get("session_before_compact")({ reason: "manual" }, context);
		assert.equal((await send("refused later")).status, "queued");
		await handlers.get("session_compact")({ reason: "manual" }, context);
		await settle();
	} finally {
		pi.sendMessage = sendMessage;
	}
	assert.deepEqual(since(at), [["message_queued", "refused later"], ["message_dropped", "refused later"]]);
	at = mark();
	await handlers.get("session_before_compact")({ reason: "manual" }, context);
	assert.equal((await send("waiting at the end")).status, "queued");
	await handlers.get("session_start")({}, context);
	await settle();
	assert.deepEqual(since(at), [["message_queued", "waiting at the end"], ["message_dropped", "waiting at the end"]]);

	// An interrupt request aborts the run and adds back, once each and without
	// starting a turn, the cards the abort dropped from Pi's queue.
	const interrupt = () => new Promise((resolve, reject) => {
		const socket = connect(socketPath);
		let response = "";
		socket.on("error", reject);
		socket.on("data", (data) => { response += data; });
		socket.on("end", () => resolve(JSON.parse(response)));
		socket.on("connect", () => socket.write(JSON.stringify({ id: "stop", interrupt: true }) + "\n"));
	});
	await handlers.get("session_compact_failed")({ reason: "manual" }, context);
	await handlers.get("session_start")({}, context);
	await settle();
	assert.equal((await interrupt()).status, "refused", "a context with no abort cannot be paused");
	let running = false;
	let aborts = 0;
	let typed = false;
	const interactive = {
		...context,
		abort: () => { aborts += 1; setTimeout(() => { running = false; }, 30); },
		isIdle: () => !running,
		hasPendingMessages: () => typed,
	};
	await handlers.get("session_start")({}, interactive);
	await settle();
	assert.deepEqual(await interrupt(), { id: "stop", status: "idle" });
	assert.equal(aborts, 0, "an idle agent is left alone");
	running = true;
	await handlers.get("agent_start")({}, interactive);
	at = mark();
	assert.equal((await send("[MASTER:qm-master-1] queued one")).status, "accepted");
	assert.equal((await send("queued two")).status, "accepted");
	assert.equal((await send("started meanwhile")).status, "accepted");
	await start(messages.at(-1).message);
	let sentBefore = messages.length;
	assert.deepEqual(await interrupt(), { id: "stop", status: "interrupted" });
	assert.equal(aborts, 1);
	assert.deepEqual(messages.slice(sentBefore).map((sent) => [sent.message.content, sent.options]), [
		["[MASTER:qm-master-1] queued one", { triggerTurn: false }],
		["queued two", { triggerTurn: false }],
	]);
	assert.equal(await listed(), null, "a restored card is not waiting");
	await settle();
	const taken = since(at).filter(([action]) => action === "message_taken").map(([, text]) => text).sort();
	assert.deepEqual(taken, ["[MASTER:qm-master-1] queued one", "queued two", "started meanwhile"]);
	// A second interrupt has nothing left to add back; queued typed text is named.
	running = true;
	typed = true;
	sentBefore = messages.length;
	const again = await interrupt();
	assert.equal(again.status, "interrupted");
	assert.match(again.reason, /input box/);
	assert.equal(messages.length, sentBefore);
	// A dialog or a compaction is left alone.
	running = true;
	await handlers.get("ui_prompt_start")({ title: "Pick one" }, interactive);
	assert.equal((await interrupt()).status, "refused");
	await handlers.get("ui_prompt_end")({}, interactive);
	await handlers.get("session_before_compact")({ reason: "manual" }, interactive);
	assert.equal((await interrupt()).status, "refused");
	await handlers.get("session_compact")({ reason: "manual" }, interactive);
	assert.equal(aborts, 2);

	// Shutdown leaves no list behind.
	await handlers.get("session_shutdown")();
	stopped = true;
	assert.equal(await listed(), null);
} finally {
	if (!stopped) await handlers.get("session_shutdown")?.();
	await rm(runtimeRoot, { recursive: true, force: true });
}
