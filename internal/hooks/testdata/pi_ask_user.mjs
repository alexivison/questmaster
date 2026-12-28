import assert from "node:assert/strict";
import childProcess from "node:child_process";
import { EventEmitter } from "node:events";
import { syncBuiltinESMExports } from "node:module";
import { pathToFileURL } from "node:url";

// Checks a master's ask_user: registered only for a TUI master and only once
// the session starts, and answered by whichever of the terminal dialog and the
// app's waiter comes first. The waiter and the dialogs are fakes.
const extensionPath = process.argv[2];
process.env.QUESTMASTER_SESSION = "qm-ask-1";

const waiters = [];
childProcess.spawn = (_command, args) => {
	const child = new EventEmitter();
	child.args = args;
	child.killed = [];
	child.kill = (signal) => { child.killed.push(signal); return true; };
	child.sent = "";
	child.ended = false;
	child.stdin = Object.assign(new EventEmitter(), {
		write(data) { child.sent += data; },
		end(data = "") { child.sent += data; child.ended = true; },
	});
	child.stdout = Object.assign(new EventEmitter(), { setEncoding() {} });
	if (args[0] === "hook" && args[2] === "prompt") waiters.push(child);
	else {
		child.stderr = new EventEmitter();
		setImmediate(() => child.emit("close", 0));
	}
	return child;
};
syncBuiltinESMExports();

const { default: extension } = await import(pathToFileURL(extensionPath));

const notices = [];
const statuses = [];
async function start(role, mode, refuse) {
	process.env.QUESTMASTER_ROLE = role;
	const handlers = new Map();
	const tools = [];
	extension({
		on(event, handler) { handlers.set(event, handler); },
		events: { on() {} },
		registerMessageRenderer() {},
		registerEntryRenderer() {},
		registerCommand() {},
		registerTool(tool) {
			if (refuse) throw new Error(refuse);
			tools.push(tool);
		},
		appendEntry() {},
		sendMessage() {},
		getThinkingLevel() { return "high"; },
	});
	assert.equal(tools.length, 0, "a tool registered while loading stops Pi when another ask_user exists");
	const ui = {
		setStatus(key) { statuses.push(key); },
		notify(message, type) { notices.push([message, type]); },
	};
	await handlers.get("session_start")({}, { mode, cwd: "/workspace", hasUI: true, ui, sessionManager: {} });
	await handlers.get("session_shutdown")();
	return tools;
}

assert.deepEqual(await start("worker", "tui"), []);
assert.deepEqual(await start("master", "rpc"), []);
assert.deepEqual(await start("", "tui"), []);
const tools = await start("master", "tui");
assert.deepEqual(tools.map((tool) => tool.name), ["ask_user"]);
const askUser = tools[0];

// A Pi that refuses the name costs the tool only: the session still starts.
assert.deepEqual(notices, []);
statuses.length = 0;
assert.deepEqual(await start("master", "tui", "Tool \"ask_user\" conflicts"), []);
assert.deepEqual(notices, [["Questmaster's ask_user is unavailable: Tool \"ask_user\" conflicts", "warning"]]);
assert.deepEqual(statuses, ["questmaster"], "the rest of session_start still runs");

// A dialog stays open until the test resolves it or its signal aborts.
function dialogs() {
	const open = [];
	const show = (kind) => (title, second, opts) => new Promise((resolve) => {
		const dialog = { kind, title, choices: second, signal: opts.signal, resolve };
		open.push(dialog);
		if (opts.signal.aborted) resolve(undefined);
		else opts.signal.addEventListener("abort", () => resolve(undefined), { once: true });
	});
	return { open, ctx: { hasUI: true, ui: { select: show("select"), input: show("input") } } };
}

const tick = () => new Promise((resolve) => setImmediate(resolve));
const options = [{ id: "files", label: "Files", description: "On disk" }, { label: "Memory" }];
const params = { question: "Which store?", options, allowOther: true };

async function ask(input = params, signal) {
	const ui = dialogs();
	const before = waiters.length;
	const result = askUser.execute("call-1", input, signal, undefined, ui.ctx);
	await tick();
	return { ui, result, waiter: waiters[before] };
}

// The terminal answers: the waiter is ended.
let run = await ask();
assert.deepEqual(run.waiter.args, ["hook", "pi", "prompt"]);
assert.equal(run.waiter.sent, JSON.stringify(params) + "\n");
assert.deepEqual(run.ui.open[0].choices, ["files: Files — On disk", "2. Memory", "Other…"]);
run.ui.open[0].resolve("2. Memory");
let got = await run.result;
assert.equal(got.content[0].text, "User selected: Memory");
assert.deepEqual(got.details, { question: "Which store?", options, selected: options[1], cancelled: false });
assert.deepEqual(run.waiter.killed, ["SIGTERM"]);
run.waiter.stdout.emit("data", '{"selected":0}\n');
assert.equal(run.waiter.sent.includes("taken"), false, "an answer after the terminal's is not used");

// The app answers: the dialog closes and the waiter is told its answer was used.
run = await ask();
run.waiter.stdout.emit("data", '{"sele');
assert.equal(run.ui.open[0].signal.aborted, false);
run.waiter.stdout.emit("data", 'cted":0}\n');
got = await run.result;
assert.equal(got.content[0].text, "User selected (files): Files");
assert.equal(run.ui.open[0].signal.aborted, true);
assert.equal(run.waiter.sent, JSON.stringify(params) + "\ntaken\n");
assert.equal(run.waiter.ended, true);
assert.deepEqual(run.waiter.killed, [], "the waiter exits by itself after confirming");

// The app answers in words while the terminal's own-words field is open.
run = await ask();
run.ui.open[0].resolve("Other…");
await tick();
assert.equal(run.ui.open[1].kind, "input");
run.waiter.stdout.emit("data", '{"text":" SQLite "}\n');
got = await run.result;
assert.equal(got.content[0].text, "User selected: SQLite");
assert.deepEqual(got.details.selected, { label: "SQLite", other: true });

// A waiter that gives nothing usable leaves the dialog alone.
for (const fail of [
	(waiter) => waiter.emit("error", new Error("no binary")),
	(waiter) => waiter.stdout.emit("data", "not json\n"),
	(waiter) => waiter.stdout.emit("data", '{"selected":7}\n'),
]) {
	run = await ask();
	fail(run.waiter);
	await tick();
	assert.equal(run.ui.open[0].signal.aborted, false);
	assert.equal(run.waiter.sent.includes("taken"), false);
	run.ui.open[0].resolve("files: Files — On disk");
	assert.equal((await run.result).content[0].text, "User selected (files): Files");
}

// Esc in the dialog, and an aborted turn.
run = await ask();
run.ui.open[0].resolve(undefined);
got = await run.result;
assert.equal(got.content[0].text, "User cancelled the selection");
assert.equal(got.details.cancelled, true);
assert.deepEqual(run.waiter.killed, ["SIGTERM"]);

const turn = new AbortController();
run = await ask(params, turn.signal);
turn.abort();
assert.equal((await run.result).details.cancelled, true);
assert.deepEqual(run.waiter.killed, ["SIGTERM"]);

// Nothing to show: no dialog and no waiter.
const count = waiters.length;
got = await askUser.execute("call-2", { question: "?", options: [] }, undefined, undefined, dialogs().ctx);
assert.equal(got.content[0].text, "Error: No options provided");
assert.equal(waiters.length, count);
