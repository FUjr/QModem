'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

/* Simulate real LuCI dom.attr() semantics:
 * - null / undefined values are skipped (attribute not set).
 * - Boolean false calls setAttribute('disabled', 'false'), which in HTML
 *   sets button.disabled === true (presence of boolean attribute).
 * - '' calls setAttribute('disabled', ''), also disabling the element.
 */
function makeElement(tag, attrs, children) {
	const attrMap = new Map();
	const listeners = new Map();
	const classes = new Set();
	let disabledProp = false;
	const el = {
		tagName: String(tag).toUpperCase(),
		dataset: {},
		hidden: false,
		children: [],
		textContent: '',
		classList: {
			toggle(cls, force) {
				const on = force === undefined ? !classes.has(cls) : Boolean(force);
				if (on) classes.add(cls);
				else classes.delete(cls);
			},
			contains(cls) {
				return classes.has(cls);
			}
		},
		get disabled() {
			return disabledProp;
		},
		set disabled(val) {
			disabledProp = Boolean(val);
			if (disabledProp)
				attrMap.set('disabled', '');
			else
				attrMap.delete('disabled');
		},
		setAttribute(name, value) {
			const str = String(value);
			attrMap.set(name, str);
			if (name === 'disabled')
				disabledProp = true;
			if (name.startsWith('data-')) {
				const camel = name.slice(5).replace(/-([a-z])/g, (_, ch) => ch.toUpperCase());
				el.dataset[camel] = str;
			}
		},
		getAttribute(name) {
			return attrMap.has(name) ? attrMap.get(name) : null;
		},
		hasAttribute(name) {
			return attrMap.has(name);
		},
		addEventListener(type, fn) {
			listeners.set(type, fn);
		},
		trigger(type, ev) {
			const fn = listeners.get(type);
			return fn ? fn(ev) : undefined;
		},
		replaceChildren(...nodes) {
			el.children = nodes.slice();
		},
		querySelectorAll(selector) {
			const matches = [];
			function match(node) {
				if (!node || typeof node !== 'object')
					return false;
				if (selector === 'button[data-history-key]')
					return node.tagName === 'BUTTON' && node.hasAttribute('data-history-key');
				return false;
			}
			function walk(node) {
				if (!node || typeof node !== 'object')
					return;
				if (Array.isArray(node.children)) {
					for (const child of node.children) {
						if (match(child))
							matches.push(child);
						walk(child);
					}
				}
			}
			walk(el);
			return matches;
		}
	};
	for (const [k, v] of Object.entries(attrs || {})) {
		if (v == null)
			continue;
		if (typeof v === 'function')
			el.addEventListener(k, v);
		else if (k === 'class')
			String(v).split(/\s+/).filter(Boolean).forEach((c) => classes.add(c));
		else
			el.setAttribute(k, v);
	}
	for (const child of children || [])
		el.children.push(child);
	return el;
}

const viewPath = path.resolve(__dirname, '../htdocs/luci-static/resources/view/qmodem-voip/call.js');
const viewSource = fs.readFileSync(viewPath, 'utf8');

function loadView(deps) {
	const stripped = viewSource
		.replace(/^'require [^']+';?\n/gm, '')
		.replace(/\breturn view\.extend\(/, 'return (');
	const fn = new Function(
		'L', '_', 'E', 'document', 'navigator', 'view', 'poll', 'dom', 'ui',
		'form', 'luciRpc', 'rpc', 'reducer', 'media', 'surface',
		stripped
	);
	return fn(
		deps.L, deps._, deps.E, deps.document, deps.navigator,
		{ extend: (o) => o }, {}, {}, {}, {}, {}, deps.rpc, {}, {}, {}
	);
}

function makeDeps(getUserMedia, rpcOverrides) {
	return {
		L: { resource: (p) => `/luci-static/resources/${p}` },
		_: (s) => s,
		E: makeElement,
		document: { head: { appendChild() {} } },
		navigator: { mediaDevices: { getUserMedia } },
		rpc: Object.assign({
			deleteCallHistory: async () => ({ status: 'ok' }),
			callHistory: async () => ({ calls: [] })
		}, rpcOverrides || {})
	};
}

function makeHistoryContext(viewObj) {
	const ctx = Object.create(viewObj);
	ctx.selectedModem = '1_1';
	ctx.isReadonly = false;
	ctx.historyClearing = false;
	ctx.incomingModalOpen = false;
	ctx.historyFilter = 'all';
	ctx.historySeq = 0;
	ctx.deletingKeys = new Set();
	ctx.history = [
		{ id: 'c1', started_at: 1700000001, ended_at: 1700000010, direction: 'outgoing', remote_number: '10086', duration_seconds: 9, result: 'completed' },
		{ id: 'c2', started_at: 1700000020, ended_at: 1700000030, direction: 'incoming', remote_number: '10010', duration_seconds: 10, result: 'completed' }
	];
	ctx.refs = {
		historyBody: makeElement('tbody'),
		historyEmpty: makeElement('div'),
		historyAll: makeElement('button'),
		historyMissed: makeElement('button'),
		historyClear: makeElement('button'),
		historyActionsHeader: makeElement('th')
	};
	return ctx;
}

async function run() {
	/* 1. Single-row history delete button clickability under real dom.attr() semantics */
	let deleteCalls = 0;
	const deps = makeDeps(async () => ({}), {
		deleteCallHistory: async () => {
			deleteCalls++;
			return { status: 'ok' };
		}
	});
	const viewObj = loadView(deps);
	const ctx = makeHistoryContext(viewObj);
	ctx.updateHistory();

	const initialButtons = ctx.refs.historyBody.querySelectorAll('button[data-history-key]');
	assert.equal(initialButtons.length, 2);
	assert.equal(initialButtons[0].dataset.historyKey, 'id:c1');
	assert.equal(initialButtons[1].dataset.historyKey, 'id:c2');
	for (const btn of initialButtons) {
		assert.equal(btn.hasAttribute('disabled'), false, 'idle delete button must omit disabled attribute');
		assert.equal(btn.disabled, false, 'idle delete button must be clickable');
	}

	/* Disabling via historyClearing */
	ctx.historyClearing = true;
	ctx.syncHistoryControls();
	assert.equal(initialButtons[0].disabled, true);
	assert.equal(initialButtons[1].disabled, true);
	ctx.historyClearing = false;
	ctx.syncHistoryControls();
	assert.equal(initialButtons[0].disabled, false);
	assert.equal(initialButtons[1].disabled, false);

	/* Disabling a single row via deletingKeys */
	ctx.deletingKeys.add('id:c1');
	ctx.syncHistoryControls();
	assert.equal(initialButtons[0].disabled, true);
	assert.equal(initialButtons[1].disabled, false);
	ctx.deletingKeys.delete('id:c1');
	ctx.syncHistoryControls();
	assert.equal(initialButtons[0].disabled, false);
	assert.equal(initialButtons[1].disabled, false);

	/* Disabling via incomingModalOpen & guard in deleteHistoryEntry */
	ctx.incomingModalOpen = true;
	ctx.syncHistoryControls();
	assert.equal(initialButtons[0].disabled, true);
	assert.equal(initialButtons[1].disabled, true);
	await ctx.deleteHistoryEntry(ctx.history[0]);
	assert.equal(deleteCalls, 0, 'deleteHistoryEntry must not invoke RPC while incomingModalOpen');
	/* Fresh render while incomingModalOpen must also emit disabled='' */
	ctx.updateHistory();
	const modalButtons = ctx.refs.historyBody.querySelectorAll('button[data-history-key]');
	assert.equal(modalButtons[0].hasAttribute('disabled'), true);
	assert.equal(modalButtons[0].disabled, true);
	/* Clearing incomingModalOpen re-enables in-place via syncHistoryControls() */
	ctx.incomingModalOpen = false;
	ctx.syncHistoryControls();
	const sameButtons = ctx.refs.historyBody.querySelectorAll('button[data-history-key]');
	assert.equal(sameButtons[0], modalButtons[0], 'syncHistoryControls must update rows in-place');
	assert.equal(sameButtons[0].disabled, false);
	assert.equal(sameButtons[1].disabled, false);

	/* Readonly forces disabled even when idle */
	ctx.isReadonly = true;
	ctx.syncHistoryControls();
	assert.equal(sameButtons[0].disabled, true);
	assert.equal(sameButtons[1].disabled, true);

	/* 2. requestMediaStream() constraints & error-filtered fallback */
	const makeMediaCtx = (gum) => {
		const mctx = Object.create(loadView(makeDeps(gum)));
		mctx.media = { hasAudio: () => false };
		mctx.state = { mediaStatus: 'ready', mediaUrl: 'wss://192.168.1.1:9443/qmodem-voip/media' };
		mctx.pendingMediaStream = null;
		mctx.mediaStreamRequest = null;
		mctx.dispatch = () => {};
		return mctx;
	};

	const fakeStream = { getTracks: () => [] };

	/* 2a. Primary constraints succeed directly */
	{
		const calls = [];
		const mctx = makeMediaCtx(async (c) => { calls.push(c); return fakeStream; });
		const got = await mctx.requestMediaStream();
		assert.equal(got, fakeStream);
		assert.deepEqual(calls, [ {
			audio: {
				channelCount: { ideal: 1 },
				sampleRate: { ideal: 48000 },
				echoCancellation: true,
				noiseSuppression: true,
				autoGainControl: true
			}
		} ]);
	}

	/* 2b. OverconstrainedError falls back to AEC/NS/AGC, then succeeds */
	{
		const calls = [];
		const mctx = makeMediaCtx(async (c) => {
			calls.push(c);
			if (calls.length === 1)
				throw Object.assign(new Error('bad sampleRate'), { name: 'OverconstrainedError' });
			return fakeStream;
		});
		const got = await mctx.requestMediaStream();
		assert.equal(got, fakeStream);
		assert.equal(calls.length, 2);
		assert.deepEqual(calls[1], {
			audio: {
				echoCancellation: true,
				noiseSuppression: true,
				autoGainControl: true
			}
		});
	}

	/* 2c. ConstraintNotSatisfiedError -> TypeError falls back to { audio: true } */
	{
		const calls = [];
		const mctx = makeMediaCtx(async (c) => {
			calls.push(c);
			if (calls.length === 1)
				throw Object.assign(new Error('unsatisfied'), { name: 'ConstraintNotSatisfiedError' });
			if (calls.length === 2)
				throw Object.assign(new Error('invalid constraint'), { name: 'TypeError' });
			return fakeStream;
		});
		const got = await mctx.requestMediaStream();
		assert.equal(got, fakeStream);
		assert.equal(calls.length, 3);
		assert.deepEqual(calls[2], { audio: true });
	}

	/* 2d. Non-constraint errors MUST NOT retry */
	for (const errName of [ 'NotAllowedError', 'NotFoundError', 'NotReadableError', 'SecurityError' ]) {
		const calls = [];
		const mctx = makeMediaCtx(async (c) => {
			calls.push(c);
			throw Object.assign(new Error(errName), { name: errName });
		});
		await assert.rejects(
			() => mctx.requestMediaStream(),
			(err) => err && err.name === errName
		);
		assert.equal(calls.length, 1, `must not retry on ${errName}`);
	}

	/* 2e. Fallback 1 failing with NotAllowedError must NOT retry Fallback 2 */
	{
		const calls = [];
		const mctx = makeMediaCtx(async (c) => {
			calls.push(c);
			if (calls.length === 1)
				throw Object.assign(new Error('over'), { name: 'OverconstrainedError' });
			throw Object.assign(new Error('denied'), { name: 'NotAllowedError' });
		});
		await assert.rejects(
			() => mctx.requestMediaStream(),
			(err) => err && err.name === 'NotAllowedError'
		);
		assert.equal(calls.length, 2, 'must not retry fallback 2 on NotAllowedError');
	}

	console.log('PASS: qmodem voip call view history delete and getUserMedia fallback');
}

run().catch((err) => {
	console.error(err);
	process.exitCode = 1;
});
