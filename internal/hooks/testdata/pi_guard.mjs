import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

// The extension's tool_call handler runs `questmaster guard check --agent pi`
// for a worker's bash, read and grep calls and blocks on its verdict. This
// drives it against the real binary and real manifests: the Go test makes a
// worker and a master in a temporary state root.
const [extensionPath, binary, stateRoot, workerID, masterID, failBinary, garbageBinary, markerBinary, markerFile] = process.argv.slice(2);
const home = await mkdtemp(join(tmpdir(), "qm-pi-guard-"));
process.env.HOME = home;
process.env.QUESTMASTER_STATE_ROOT = stateRoot;
process.env.QUESTMASTER_BIN = binary;

async function load(tag, role, session) {
	process.env.QUESTMASTER_ROLE = role;
	if (session) process.env.QUESTMASTER_SESSION = session;
	else delete process.env.QUESTMASTER_SESSION;
	const { default: extension } = await import(`${pathToFileURL(extensionPath)}?${tag}`);
	const handlers = new Map();
	extension({
		on(event, handler) { handlers.set(event, handler); },
		registerMessageRenderer() {},
		registerEntryRenderer() {},
		registerCommand() {},
		appendEntry() {},
		sendMessage() {},
		getThinkingLevel() { return "high"; },
	});
	return handlers.get("tool_call");
}

const context = { cwd: join(home, "work") };
const call = (handler, toolName, input) => handler({ type: "tool_call", toolCallId: "call-1", toolName, input }, context);

try {
	const worker = await load("worker", "worker", workerID);
	assert.equal(typeof worker, "function", "the extension registers a tool_call handler");

	const killed = await call(worker, "bash", { command: "pkill node" });
	assert.equal(killed?.block, true, "pkill by name is blocked");
	assert.match(killed.reason, /BLOCKED by questmaster guard \(rule: process-kill\)/);
	assert.match(killed.reason, new RegExp(`questmaster guard approve ${workerID} [0-9a-f]+`));

	assert.equal(await call(worker, "bash", { command: "ls -la" }), undefined, "an unrelated command runs");
	assert.equal((await call(worker, "read", { path: ".env" }))?.block, true, "reading .env is blocked");
	assert.equal(await call(worker, "read", { path: "README.md" }), undefined, "reading a source file runs");
	assert.equal((await call(worker, "grep", { pattern: "x", glob: ".env*" }))?.block, true, "grepping .env files is blocked");
	assert.equal(await call(worker, "grep", { pattern: ".env", path: "src", glob: "*.go" }), undefined, "searching for the text .env runs");
	assert.equal(await call(worker, "edit", { path: ".env" }), undefined, "a tool with no rule is not checked");
	assert.equal(await call(worker, "bash", undefined), undefined, "a call with no input does not crash the guard");

	// A guard that cannot run allows the call.
	for (const [name, bin] of [["failing", failBinary], ["garbled", garbageBinary], ["missing", join(home, "no-such-binary")]]) {
		process.env.QUESTMASTER_BIN = bin;
		process.env.PATH = "";
		assert.equal(await call(worker, "bash", { command: "pkill node" }), undefined, `a ${name} guard allows the call`);
	}
	process.env.QUESTMASTER_BIN = binary;

	// A master, and a session outside Questmaster, never reach the binary.
	process.env.QUESTMASTER_BIN = markerBinary;
	const master = await load("master", "master", masterID);
	assert.equal(await call(master, "bash", { command: "pkill node" }), undefined, "a master is not checked");
	const plain = await load("plain", "", "");
	assert.equal(await call(plain, "bash", { command: "pkill node" }), undefined, "a plain Pi session is not checked");
	assert.equal(existsSync(markerFile), false, `the binary ran for a session that is not a worker: ${existsSync(markerFile) ? readFileSync(markerFile, "utf8") : ""}`);
} finally {
	await rm(home, { recursive: true, force: true });
}
