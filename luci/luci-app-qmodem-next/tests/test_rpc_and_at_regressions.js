'use strict';
const fs = require('fs');
const vm = require('vm');
const assert = require('assert');
const path = require('path');

const nextRoot = path.join(__dirname, '..');
const voipRoot = path.join(__dirname, '../../luci-app-qmodem-voip');

// 1. Load real qmodem.isAtResultSuccess
const qmodemSrc = fs.readFileSync(path.join(nextRoot, 'htdocs/luci-static/resources/qmodem/qmodem.js'), 'utf8');
const fnStart = qmodemSrc.indexOf('\tisAtResultSuccess: function(resObj, opts) {');
assert(fnStart >= 0, 'isAtResultSuccess not found');
const fnEnd = qmodemSrc.indexOf('\n\t},\n\n\t// Format pure', fnStart);
assert(fnEnd > fnStart, 'isAtResultSuccess end not found');
const isAtResultSuccess = vm.runInNewContext('({' + qmodemSrc.slice(fnStart, fnEnd) + '\n\t}}).isAtResultSuccess');

// Nested unwrap
assert.strictEqual(isAtResultSuccess({ result: { status: 'error', set_network_prefer: 'CME ERROR: 3' } }).ok, false);
assert.strictEqual(isAtResultSuccess({ result: { status: 'OK' } }).ok, true);
assert.strictEqual(isAtResultSuccess({ result: {} }, { allowEmpty: true }).ok, true);
assert.strictEqual(isAtResultSuccess({ result: {} }).ok, false);
// status='0' unsupported
const unsup = isAtResultSuccess({ status: '0', error: 'Operation unsupported on this modem' });
assert.strictEqual(unsup.ok, false);
assert.strictEqual(unsup.unsupported, true);
// 6-vendor error strings + strict terminal OK strict terminal OK checks
for (const err of [
	'ERROR', '+CME ERROR: 10', '+CMS ERROR: 500', 'COMMAND NOT SUPPORT', 'Invalid mode: foo', 'ERROR: rejected',
	'NO CARRIER', 'NO DIALTONE', 'NO ANSWER', 'BUSY', 'TIMEOUT', 'NOK', 'FAIL',
	'AT+QNWPREFCFG="nr5g_band",78', 'OK\r\nNO CARRIER'
]) {
	assert.strictEqual(isAtResultSuccess({ set_lockband: err }).ok, false, 'Should reject: ' + err);
}
const failWithVendorMsg = isAtResultSuccess({ success: false, set_lockband: 'ERROR: invalid bands' });
assert.strictEqual(failWithVendorMsg.ok, false);
assert.strictEqual(failWithVendorMsg.message, 'ERROR: invalid bands');
assert.strictEqual(isAtResultSuccess({ set_lockband: 'AT+QNWPREFCFG="nr5g_band",78\r\nOK\r\n' }).ok, true);
assert.strictEqual(isAtResultSuccess({ set_lockband: 'OK\r\nERROR' }, { multiRatUnlock: true }).ok, true);

// 2. settings.js RPC deletion contract: no expect:{values:null}, checks res===4 or empty object
const settingsSrc = fs.readFileSync(path.join(nextRoot, 'htdocs/luci-static/resources/view/qmodem/settings.js'), 'utf8');
assert(!/expect\s*:\s*\{\s*values\s*:\s*null\s*\}/.test(settingsSrc), 'settings.js must not use expect:{values:null}');
assert(settingsSrc.includes('res === 4') && settingsSrc.includes('!res.values'), 'settings.js must confirm deletion on 4 or !res.values');

// 3. sms.js non-object guards and MT->ME normalization
const smsSrc = fs.readFileSync(path.join(nextRoot, 'htdocs/luci-static/resources/qmodem/sms.js'), 'utf8');
assert(smsSrc.includes("m === 'MT' ? 'ME' : m"), 'sms.js must normalize MT storage to ME');
assert((smsSrc.match(/typeof result !== 'object'/g) || []).length >= 7, 'sms.js must guard non-object RPC results');
assert(smsSrc.includes('assertRpcObject(current,') && smsSrc.includes('assertRpcObject(result,'), 'sms.js configure() must guard both current and result');
// Dynamically exercise getCountryCode, setCountryCode, and configure on numeric ubus error 4
const ccStart = smsSrc.indexOf('\tgetCountryCode: function(');
const ccEnd = smsSrc.indexOf('\n\t// Default sync:true', ccStart);
assert(ccStart >= 0 && ccEnd > ccStart, 'sms.js country/configure methods not found');
const assertStart = smsSrc.indexOf('function assertRpcObject(');
const assertEnd = smsSrc.indexOf('\n\nfunction messagesFrom(', assertStart);
const smsMethods = vm.runInNewContext(
	smsSrc.slice(assertStart, assertEnd) + '\n({' + smsSrc.slice(ccStart, ccEnd) + '\n})',
	{
		callConfigGet: () => Promise.resolve(4),
		callSetCountryCode: () => Promise.resolve(4),
		callConfigure: () => Promise.resolve(4),
		smsNumber: { normalizeCode: (c) => c },
		Promise: Promise
	}
);
Promise.all([
	smsMethods.getCountryCode('m1').then(() => { throw new Error('getCountryCode accepted 4'); }, () => true),
	smsMethods.setCountryCode('m1', '86').then(() => { throw new Error('setCountryCode accepted 4'); }, () => true),
	smsMethods.configure('m1', 'poll', 10, null, false).then(() => { throw new Error('configure accepted 4'); }, () => true)
]).then(() => {
	const smsViewSrc = fs.readFileSync(path.join(nextRoot, 'htdocs/luci-static/resources/view/qmodem/sms.js'), 'utf8');
	assert(smsViewSrc.includes('this._cfgSeq') && smsViewSrc.includes('this._storageSeq'), 'view/sms.js must guard stale responses');

	// 4. voip call.js non-object history guard
	const callSrc = fs.readFileSync(path.join(voipRoot, 'htdocs/luci-static/resources/view/qmodem-voip/call.js'), 'utf8');
	assert(callSrc.includes("!response || typeof response !== 'object'"), 'call.js must guard non-object history response');

	// 5. qmodem_runtime LuCI protocol handler registration and options
	const protoPath = path.join(nextRoot, 'htdocs/luci-static/resources/protocol/qmodem_runtime.js');
	const protoSrc = fs.readFileSync(protoPath, 'utf8');
	let registeredName = null;
	let registeredDef = null;
	const protoSandbox = {
		_: (s) => s,
		L: { resolveDefault: (p, d) => Promise.resolve(p).catch(() => d) },
		uci: {
			load: () => Promise.resolve(),
			sections: (_pkg, type) => type === 'modem-device' ? [ { '.name': '2_1', name: 'RM520F-GL', alias: 'Slot1' } ] : []
		},
		form: {
			Value: Object.assign(function Value() {}, { prototype: { load: function() { return Promise.resolve('2_1'); } } }),
			Flag: function Flag() {}
		},
		network: {
			registerProtocol: (name, def) => {
				registeredName = name;
				registeredDef = def;
				return def;
			}
		}
	};
	const protoFn = new Function('_', 'L', 'uci', 'form', 'network', protoSrc.replace(/^'use strict';\s*/m, '').replace(/^'require [^']+';\s*$/gm, ''));
	const protoRet = protoFn(protoSandbox._, protoSandbox.L, protoSandbox.uci, protoSandbox.form, protoSandbox.network);
	assert.strictEqual(registeredName, 'qmodem_runtime', 'must register qmodem_runtime protocol');
	assert.strictEqual(protoRet, registeredDef, 'must return registered protocol definition');
	assert.strictEqual(registeredDef.getI18n(), 'QModem Managed Dial (IPv4/IPv6)');
	assert.strictEqual(registeredDef.getPackageName(), 'qmodem');
	assert.strictEqual(registeredDef.isFloating(), false);
	assert.strictEqual(registeredDef.isVirtual(), false);
	const opts = [];
	registeredDef.renderFormOptions({
		taboption: (tab, type, name, title, desc) => {
			const o = { tab, type, name, title, desc, enabled: '1', disabled: '0', keylist: [], vallist: [], depends: function() {}, value: function(k, v) { this.keylist.push(k); this.vallist.push(v); } };
			opts.push(o);
			return o;
		}
	});
	const modemOpt = opts.find((o) => o.name === 'modem_config');
	const peerdnsOpt = opts.find((o) => o.name === 'peerdns');
	assert(modemOpt && modemOpt.tab === 'general' && modemOpt.datatype === 'uciname' && modemOpt.optional === false && modemOpt.rmempty === false && typeof modemOpt.load === 'function', 'modem_config option mismatch');
	assert(peerdnsOpt && peerdnsOpt.tab === 'advanced' && peerdnsOpt.default === '1', 'peerdns option mismatch');
	assert(qmodemSrc.includes("params: ['config_section', 'mode']"), 'start_cell_scan must declare mode param');
	const menuDef = JSON.parse(fs.readFileSync(path.join(nextRoot, 'root/usr/share/luci/menu.d/luci-app-qmodem-next.json'), 'utf8'));
	assert.strictEqual(menuDef['admin/modem/qmodem/network_config'].title, 'Network Configuration', 'network_config menu title must stay Network Configuration');
	assert.strictEqual(menuDef['admin/modem/qmodem/sms/conversation/*'].title, undefined, 'sms conversation wildcard must stay hidden');
	assert.strictEqual(menuDef['admin/modem/qmodem/sms_sim'].title, undefined, 'sms_sim menu entry must stay hidden');
	assert.strictEqual(menuDef['admin/modem/qmodem/sms_sim'].order, undefined, 'sms_sim menu entry must not define order');
	assert.deepStrictEqual(menuDef['admin/modem/qmodem/sms_sim'].action, { type: 'alias', path: 'admin/modem/qmodem/sms' }, 'sms_sim must alias to sms');
	return modemOpt.load('wwan0_1').then((loadedVal) => {
		assert.strictEqual(loadedVal, '2_1');
		assert(modemOpt.keylist.includes('2_1'), 'async o.load() must populate qmodem device choices');

		// 6. Dynamic QSCAN regressions from config_advanced.js (start failure, scan_id isolation, clock skew)
		const advSrc = fs.readFileSync(path.join(nextRoot, 'htdocs/luci-static/resources/view/qmodem/config_advanced.js'), 'utf8');
		const qStart = advSrc.indexOf('\t\tfunction qscanTimeoutSec(mode) {');
		const qEnd = advSrc.indexOf('\n\t\tfunction runScan() {', qStart);
		assert(qStart >= 0 && qEnd > qStart, 'QSCAN block not found in config_advanced.js');
		const qBlock = advSrc.slice(qStart, qEnd);

		function makeQscanHarness(opts) {
			let nowMs = opts.dateNow;
			let perfMs = opts.perfNow || 1000;
			let nextTimerId = 1;
			const timers = [];
			const rendered = [];
			const state = {
				qscanSupported: true,
				qscanMeta: null,
				qscanTimer: null,
				qscanElapsedTimer: null,
				cells: [],
				cellSource: 'neighbor',
				ratFilter: 'ALL'
			};
			const makeEl = (tag, attrs, children) => ({
				tag,
				attrs: attrs || {},
				children: children || [],
				disabled: false,
				isConnected: true,
				style: {},
				textContent: (children && typeof children[0] === 'string') ? children[0] : (children && children[0] && children[0].textContent) || '',
				classList: {
					_s: new Set(),
					add: function(c) { this._s.add(c); },
					remove: function(c) { this._s.delete(c); }
				}
			});
			const qscanButton = makeEl('button');
			const qscanModeSelect = Object.assign(makeEl('select'), { value: opts.mode || 'nr' });
			const neighborList = makeEl('div');
			let getCellScanCalls = 0;
			let tableRenderCount = 0;

			const sandbox = {
				_: (s) => s,
				E: makeEl,
				Date: { now: () => nowMs },
				performance: opts.noPerf ? undefined : { now: () => perfMs },
				window: {
					setTimeout: (fn, ms) => {
						const id = nextTimerId++;
						timers.push({ id, type: 'timeout', fn, ms });
						return id;
					},
					clearTimeout: (id) => {
						const idx = timers.findIndex((t) => t.id === id);
						if (idx >= 0) timers.splice(idx, 1);
					},
					setInterval: (fn, ms) => {
						const id = nextTimerId++;
						timers.push({ id, type: 'interval', fn, ms });
						return id;
					},
					clearInterval: (id) => {
						const idx = timers.findIndex((t) => t.id === id);
						if (idx >= 0) timers.splice(idx, 1);
					}
				},
				dom: {
					content: (_el, node) => {
						rendered.push(node);
					}
				},
				qmodem: {
					confirmModal: () => Promise.resolve(true),
					startCellScan: () => Promise.resolve(opts.startRes),
					getCellScan: () => {
						getCellScanCalls++;
						return Promise.resolve(opts.pollResponses.shift());
					}
				},
				modem: { id: '2_1' },
				state,
				scanSeqRef: { value: 0 },
				qscanButton,
				qscanModeSelect,
				neighborList,
				normalizeCell: (rat, c) => Object.assign({}, c, { rat }),
				renderFilters: () => {},
				renderTable: () => { tableRenderCount++; }
			};
			const fmtShim = 'String.prototype.format = function() { var args = arguments, i = 0; return this.replace(/%[sd]/g, function() { return String(args[i++]); }); };\n';
			const api = vm.runInNewContext(
				fmtShim + qBlock + '\n({ runFullQscan, attachQscanPoller, extractQscanElapsedSec, stopQscanTimers })',
				sandbox
			);
			const nodeText = (n) => {
				if (!n) return '';
				if (typeof n === 'string') return n;
				if (Array.isArray(n)) return n.map(nodeText).join('');
				if (n.children && n.children.length) return n.children.map(nodeText).join('');
				return n.textContent || '';
			};
			return {
				api, state, qscanButton, qscanModeSelect, timers, rendered, nodeText,
				getCalls: () => getCellScanCalls,
				getTableRenders: () => tableRenderCount,
				advanceMs: (ms) => { nowMs += ms; perfMs += ms; },
				runNextTimeout: async () => {
					const idx = timers.findIndex((t) => t.type === 'timeout');
					if (idx < 0) return false;
					const t = timers.splice(idx, 1)[0];
					await t.fn();
					return true;
				},
				tickInterval: () => {
					const t = timers.find((x) => x.type === 'interval');
					if (t) t.fn();
				}
			};
		}

		const staleDone = { status: 'done', scan_id: 'old-1', cells: [{ rat: 'LTE', arfcn: '100', pci: '1' }] };
		// Defect #1: failed startCellScan responses must NEVER call getCellScan or show stale results
		const badStarts = [
			{ result: { status: 'error', error: 'Failed to open QSCAN lock file' } },
			{ status: 'error' },
			null,
			4
		];
		return badStarts.reduce((chain, badRes) => chain.then(async () => {
			const h = makeQscanHarness({ dateNow: 1700000000000, startRes: badRes, pollResponses: [staleDone] });
			await h.api.runFullQscan();
			assert.strictEqual(h.getCalls(), 0, 'failed startCellScan must not poll getCellScan');
			assert.strictEqual(h.getTableRenders(), 0, 'failed startCellScan must not render stale cells');
			assert.strictEqual(h.qscanButton.disabled, false, 'qscanButton must be re-enabled on start failure');
			assert.strictEqual(h.qscanModeSelect.disabled, false, 'qscanModeSelect must be re-enabled on start failure');
			const lastTxt = h.nodeText(h.rendered[h.rendered.length - 1]);
			assert(lastTxt.includes('Failed to start full cell scan:'), 'must display start failure notice: ' + lastTxt);
		}), Promise.resolve()).then(async () => {
			// Defect #2a: mismatched scan_id must reject cells and show superseded warning
			const h2a = makeQscanHarness({
				dateNow: 1700000000000,
				startRes: { result: { status: 'running', mode: 'nr', scan_id: 'scan-A', elapsed_s: 0, timeout_s: 120 } },
				pollResponses: [{ status: 'done', scan_id: 'scan-B', cells: [{ rat: 'LTE', arfcn: '100', pci: '1' }] }]
			});
			await h2a.api.runFullQscan();
			await h2a.runNextTimeout();
			assert.strictEqual(h2a.getTableRenders(), 0, 'mismatched scan_id must not render cells');
			assert(h2a.nodeText(h2a.rendered[h2a.rendered.length - 1]).includes('superseded'), 'must report superseded task');

			// Defect #2b: missing scan_id when expectedId is set must also be rejected
			const h2b = makeQscanHarness({
				dateNow: 1700000000000,
				startRes: { result: { status: 'running', mode: 'nr', scan_id: 'scan-A', elapsed_s: 0, timeout_s: 120 } },
				pollResponses: [{ status: 'done', cells: [{ rat: 'LTE', arfcn: '100', pci: '1' }] }]
			});
			await h2b.api.runFullQscan();
			await h2b.runNextTimeout();
			assert.strictEqual(h2b.getTableRenders(), 0, 'missing scan_id must not render cells');
			assert(h2b.nodeText(h2b.rendered[h2b.rendered.length - 1]).includes('superseded'), 'must report superseded when scan_id missing');

			// Matching scan_id renders cells normally
			const h2c = makeQscanHarness({
				dateNow: 1700000000000,
				startRes: { result: { status: 'running', mode: 'nr', scan_id: 'scan-A', elapsed_s: 0, timeout_s: 120 } },
				pollResponses: [{ status: 'done', scan_id: 'scan-A', cells: [{ rat: 'NR5G', arfcn: '428910', pci: '787' }] }]
			});
			await h2c.api.runFullQscan();
			await h2c.runNextTimeout();
			assert.strictEqual(h2c.getTableRenders(), 1, 'matching scan_id must render cells');
			assert.strictEqual(h2c.state.cells.length, 1);
			assert.strictEqual(h2c.state.cells[0].rat, 'NR');

			// Defect #2d: start response status='running' with empty scan_id must fail closed and never poll
			const h2d = makeQscanHarness({
				dateNow: 1700000000000,
				startRes: { result: { status: 'running', mode: 'nr', scan_id: '', already_running: true } },
				pollResponses: [staleDone]
			});
			await h2d.api.runFullQscan();
			assert.strictEqual(h2d.getCalls(), 0, 'empty scan_id start response must not poll getCellScan');
			assert.strictEqual(h2d.getTableRenders(), 0, 'empty scan_id start response must not render stale cells');
			assert.strictEqual(h2d.qscanButton.disabled, false, 'qscanButton must be re-enabled on empty scan_id');
			const txt2d = h2d.nodeText(h2d.rendered[h2d.rendered.length - 1]);
			assert(txt2d.includes('Failed to start full cell scan:') && txt2d.includes('missing scan task ID'), 'unexpected notice 2d: ' + txt2d);

			// Defect #2e: start response status='busy' must fail closed and never poll
			const h2e = makeQscanHarness({
				dateNow: 1700000000000,
				startRes: { result: { status: 'busy', error: 'Previous cell scan is finishing or lock is busy; please retry', retryable: true } },
				pollResponses: [staleDone]
			});
			await h2e.api.runFullQscan();
			assert.strictEqual(h2e.getCalls(), 0, 'busy start response must not poll getCellScan');
			assert.strictEqual(h2e.getTableRenders(), 0, 'busy start response must not render stale cells');
			assert.strictEqual(h2e.qscanButton.disabled, false, 'qscanButton must be re-enabled on busy');
			const txt2e = h2e.nodeText(h2e.rendered[h2e.rendered.length - 1]);
			assert(txt2e.includes('Failed to start full cell scan:'), 'unexpected notice 2e: ' + txt2e);

			// Defect #2f: direct attachQscanPoller with empty/null expectedScanId must reject first-poll done
			for (const emptyId of ['', null]) {
				const h2f = makeQscanHarness({
					dateNow: 1700000000000,
					startRes: null,
					pollResponses: [staleDone]
				});
				h2f.api.attachQscanPoller(0, 'nr', 0, 120, emptyId);
				await h2f.runNextTimeout();
				assert.strictEqual(h2f.getTableRenders(), 0, 'empty expectedScanId must not render first-poll done for id=' + JSON.stringify(emptyId));
				assert.strictEqual(h2f.state.cells.length, 0, 'state.cells must stay empty for id=' + JSON.stringify(emptyId));
				const txt2f = h2f.nodeText(h2f.rendered[h2f.rendered.length - 1]);
				assert(txt2f.includes('could not be verified'), 'unexpected notice 2f: ' + txt2f);
			}

			// Defect #2g: attachQscanPoller(null) seeing running with empty scan_id then done must reject done
			const h2g = makeQscanHarness({
				dateNow: 1700000000000,
				startRes: null,
				pollResponses: [{ status: 'running', scan_id: '' }, staleDone]
			});
			h2g.api.attachQscanPoller(0, 'nr', 0, 120, null);
			await h2g.runNextTimeout();
			await h2g.runNextTimeout();
			assert.strictEqual(h2g.getTableRenders(), 0, 'empty running scan_id followed by done must not render cells');
			const txt2g = h2g.nodeText(h2g.rendered[h2g.rendered.length - 1]);
			assert(txt2g.includes('could not be verified'), 'unexpected notice 2g: ' + txt2g);

			// Defect #2h: legitimate attachQscanPoller(null) learns live scan_id on running poll and accepts matching done
			const h2h = makeQscanHarness({
				dateNow: 1700000000000,
				startRes: null,
				pollResponses: [
					{ status: 'running', scan_id: 'live-7', mode: 'nr', timeout_s: 120 },
					{ status: 'done', scan_id: 'live-7', cells: [{ rat: 'NR5G', arfcn: '428910', pci: '787' }] }
				]
			});
			h2h.api.attachQscanPoller(0, 'nr', 0, 120, null);
			await h2h.runNextTimeout();
			await h2h.runNextTimeout();
			assert.strictEqual(h2h.getTableRenders(), 1, 'legitimate null->live-7 flow must render cells');
			assert.strictEqual(h2h.state.cells.length, 1);

			// Defect #3: browser clock +10 min and +1 year ahead of router started_at must not time out prematurely
			for (const skewMs of [600000, 365 * 86400 * 1000]) {
				const h3 = makeQscanHarness({
					dateNow: 1700000000000 + skewMs,
					perfNow: 5000,
					startRes: { result: { status: 'running', mode: 'nr', scan_id: 'scan-S', started_at: 1700000000, server_time: 1700000005, elapsed_s: 5, timeout_s: 120 } },
					pollResponses: [
						{ status: 'running', scan_id: 'scan-S', mode: 'nr', started_at: 1700000000, server_time: 1700000008, elapsed_s: 8, timeout_s: 120 },
						{ status: 'done', scan_id: 'scan-S', cells: [{ rat: 'NR5G', arfcn: '428910', pci: '1' }] }
					]
				});
				await h3.api.runFullQscan();
				const initTxt = h3.nodeText(h3.rendered[h3.rendered.length - 1]);
				assert(initTxt.includes('5s / ~120s'), 'expected 5s elapsed despite clock skew, got: ' + initTxt);
				h3.advanceMs(3000);
				h3.tickInterval();
				await h3.runNextTimeout();
				assert.strictEqual(h3.state.qscanTimer !== null, true, 'must keep polling instead of premature timeout under skew=' + skewMs);
				await h3.runNextTimeout();
				assert.strictEqual(h3.getTableRenders(), 1, 'skewed scan must complete normally');
			}
			// Verify updated QSCAN timeout defaults and NR RB bandwidth + 1-digit MNC formatting
			const ht = makeQscanHarness({ dateNow: 1700000000000, startRes: null, pollResponses: [] });
			const qTimeoutFn = vm.runInNewContext(qBlock + '\n({ qscanTimeoutSec })', {
				_: (s) => s, E: () => ({}), Date, window: { setTimeout, clearTimeout, setInterval, clearInterval },
				dom: { content: () => {} }, qmodem: {}, modem: { id: '2_1' }, state: { qscanTimer: null, qscanElapsedTimer: null },
				scanSeqRef: { value: 0 }, qscanButton: {}, qscanModeSelect: { value: 'all' }, neighborList: {},
				normalizeCell: (r, c) => c, renderFilters: () => {}, renderTable: () => {}
			});
			assert.strictEqual(qTimeoutFn.qscanTimeoutSec('nr'), 240);
			assert.strictEqual(qTimeoutFn.qscanTimeoutSec('lte'), 240);
			assert.strictEqual(qTimeoutFn.qscanTimeoutSec('all'), 420);
			const normStart = advSrc.indexOf('var SCS_LABELS = {');
			const normEnd = advSrc.indexOf('\nfunction parseLockStatusChips(', normStart);
			assert(normStart >= 0 && normEnd > normStart, 'normalizeCell block not found');
			const normApi = vm.runInNewContext(advSrc.slice(normStart, normEnd) + '\n({ normalizeCell })', {
				qmodem: { formatPlmn: (p) => 'PLMN(' + p + ')' }
			});
			const c1 = normApi.normalizeCell('NR', { mcc: '460', mnc: '1', scs: '0', bandwidth: '106', srxlev: '23' });
			assert(c1.extras.includes('PLMN(46001)'), '1-digit MNC must zero-pad: ' + JSON.stringify(c1.extras));
			assert(c1.extras.includes('BW: 20 MHz (106 RB)'), 'NR 106 RB @ 15kHz must map to 20 MHz: ' + JSON.stringify(c1.extras));
			const c2 = normApi.normalizeCell('NR', { mcc: '460', mnc: '11', scs: '1', bandwidth: '273' });
			assert(c2.extras.includes('BW: 100 MHz (273 RB)'), 'NR 273 RB @ 30kHz must map to 100 MHz: ' + JSON.stringify(c2.extras));
			console.log('PASS: RPC non-object guards, MT->ME storage, stale seq guards, isAtResultSuccess, qmodem_runtime protocol, and QSCAN regressions');
		});
	});
}).catch((err) => {
	console.error(err);
	process.exit(1);
});
