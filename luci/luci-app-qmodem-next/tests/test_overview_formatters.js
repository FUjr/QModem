'use strict';
const fs = require('fs');
const vm = require('vm');
const assert = require('assert');
const path = require('path');

const src = fs.readFileSync(
	path.join(__dirname, '../htdocs/luci-static/resources/qmodem/qmodem.js'),
	'utf8'
);

const plmnStart = src.indexOf('var PLMN_NAMES = {');
const plmnEnd = src.indexOf('\n\nvar stylesheetLoaded', plmnStart);
assert(plmnStart >= 0 && plmnEnd > plmnStart, 'PLMN_NAMES block not found');

const fmtStart = src.indexOf('\t// Format pure 5-6 digit PLMN');
const fmtEnd = src.indexOf('\n\n\t// Detect vendor placeholder', fmtStart);
assert(fmtStart >= 0 && fmtEnd > fmtStart, 'formatPlmn/formatNetworkType block not found');

const ctx = vm.runInNewContext(
	src.slice(plmnStart, plmnEnd) + '\n;({' + src.slice(fmtStart, fmtEnd) + '\n})',
	{ _: (s) => s }
);

assert.strictEqual(ctx.formatPlmn('46011'), 'China Telecom (46011)');
assert.strictEqual(ctx.formatPlmn('46000'), 'China Mobile (46000)');
assert.strictEqual(ctx.formatPlmn('CHN-CT'), 'China Telecom');
assert.strictEqual(ctx.formatPlmn('CHN-CMCC'), 'China Mobile');
assert.strictEqual(ctx.formatPlmn('CHN-UNICOM'), 'China Unicom');
assert.strictEqual(ctx.formatPlmn('CustomCarrier'), 'CustomCarrier');

assert.strictEqual(ctx.formatNetworkType('NR5G-SA'), '5G SA');
assert.strictEqual(ctx.formatNetworkType('NR-5GC'), '5G SA');
assert.strictEqual(ctx.formatNetworkType('NR5G-NSA'), '5G NSA (EN-DC)');
assert.strictEqual(ctx.formatNetworkType('EN-DC'), '5G NSA (EN-DC)');
assert.strictEqual(ctx.formatNetworkType('FDD NR5G'), '5G NR');
assert.strictEqual(ctx.formatNetworkType('TDD NR5G'), '5G NR');
assert.strictEqual(ctx.formatNetworkType('LTE'), '4G LTE');
assert.strictEqual(ctx.formatNetworkType('TDD LTE'), '4G LTE');
assert.strictEqual(ctx.formatNetworkType('WCDMA'), '3G WCDMA');
assert.strictEqual(ctx.formatNetworkType('GSM'), '2G GSM');

// QSCAN and badge UI: zero _("No") collisions and unified 0.84rem badge typography
const qmRoot = path.join(__dirname, '../../..');
[
	'luci/luci-app-qmodem-monitor/htdocs/luci-static/resources/view/qmodem/monitor.js',
	'luci/luci-app-qmodem-next/htdocs/luci-static/resources/view/qmodem/network_config.js',
	'luci/luci-app-qmodem-next/htdocs/luci-static/resources/view/qmodem/overview.js',
	'luci/luci-app-qmodem-next/htdocs/luci-static/resources/view/status/include/11_modem.js'
].forEach((rel) => {
	const content = fs.readFileSync(path.join(qmRoot, rel), 'utf8');
	assert(!/_\(\s*['"]No['"]\s*\)/.test(content), `Unexpected _('No') found in ${rel}`);
});

[
	'luci/luci-app-qmodem-next/htdocs/luci-static/resources/qmodem/qmodem-next.css',
	'luci/luci-app-qmodem-voip/htdocs/luci-static/resources/qmodem-voip/qmodem-voip.css',
	'luci/luci-app-qmodem-sipd/htdocs/luci-static/resources/view/qmodem-sipd/sip.js',
	'luci/luci-app-qmodem-uplink/htdocs/luci-static/resources/view/qmodem/uplink.js'
].forEach((rel) => {
	const content = fs.readFileSync(path.join(qmRoot, rel), 'utf8');
	assert(/font-size:\s*0?\.84rem/.test(content), `Missing unified 0.84rem badge font-size in ${rel}`);
	assert(!/\.q(?:modem|voip)-badge[^}]*font-size:\s*0?\.78em/.test(content), `Legacy 0.78em badge remains in ${rel}`);
});

// dual-stack and link info: Link Speed & Data Protocol present in 11_modem.js, overview.js, and dual-stack qmodem_runtime.js
const m11 = fs.readFileSync(path.join(qmRoot, 'luci/luci-app-qmodem-next/htdocs/luci-static/resources/view/status/include/11_modem.js'), 'utf8');
assert(m11.includes("'Link Speed'") && m11.includes("'Data Protocol'"), '11_modem.js missing Link Speed / Data Protocol');
const ov = fs.readFileSync(path.join(qmRoot, 'luci/luci-app-qmodem-next/htdocs/luci-static/resources/view/qmodem/overview.js'), 'utf8');
assert(ov.includes("'Link Speed': true") && ov.includes("'Data Protocol': true"), 'overview.js missing Link Speed / Data Protocol keys');
const rt = fs.readFileSync(path.join(qmRoot, 'luci/luci-app-qmodem-next/htdocs/luci-static/resources/protocol/qmodem_runtime.js'), 'utf8');
assert(rt.includes("'family'") && rt.includes("'extendprefix'") && rt.includes("'sourcefilter'"), 'qmodem_runtime.js missing dual-stack options');

console.log('PASS: qmodem.formatPlmn, formatNetworkType, zero _(\'No\'), unified 0.84rem badge, and dual-stack Link Speed/Protocol/runtime checks');

// UI checks: neighbor table readability, centered confirmModal & inline SMS delete, sim-card UI + i18n
const css = fs.readFileSync(path.join(qmRoot, 'luci/luci-app-qmodem-next/htdocs/luci-static/resources/qmodem/qmodem-next.css'), 'utf8');
assert(/\.qmodem-view\s+\.qmodem-table\s*\{[^}]*font-size:\s*0\.875rem/.test(css), 'neighbor table: .qmodem-table missing 0.875rem font-size');
assert(/\.qmodem-cell-meta\s*\{[^}]*font-size:\s*0\.875rem/.test(css), 'neighbor table: .qmodem-cell-meta missing 0.875rem font-size');
assert(/\.qmodem-cell-meta\s*\{[^}]*color:\s*var\(--qm-text\)/.test(css), 'neighbor table: .qmodem-cell-meta missing var(--qm-text)');
assert(!/\.qmodem-cell-meta\s*\{[^}]*0\.82em/.test(css), 'neighbor table: legacy 0.82em remains in .qmodem-cell-meta');
assert(/\.qmodem-meter-text\s*\{[^}]*font-size:\s*0\.875rem/.test(css), 'neighbor table: .qmodem-meter-text missing 0.875rem font-size');

assert(css.includes('.modal.qmodem-confirm-modal') && css.includes('#modal_overlay:has(> .modal.qmodem-confirm-modal)'), 'confirmModal: missing centered qmodem-confirm-modal CSS');
assert(/\.modal\.qmodem-confirm-modal\s+\.right\s*>\s*\.btn[^}]*flex:\s*0\s+0\s+auto/.test(css), 'confirmModal: missing button flex reset in confirm modal');
assert(css.includes('.qmodem-inline-confirm') && css.includes('.sms-message-sent .qmodem-inline-confirm-btn--danger'), 'inline confirm: missing inline confirm styles');

assert(src.includes("'qmodem-confirm-modal'") && src.includes("ev.key === 'Escape'") && src.includes('removeEventListener'), 'confirmModal: qmodem.confirmModal missing class/Escape/cleanup');
const smsConv = fs.readFileSync(path.join(qmRoot, 'luci/luci-app-qmodem-next/htdocs/luci-static/resources/view/qmodem/sms_conversation.js'), 'utf8');
assert(!smsConv.includes('confirmModal'), 'inline confirm: sms_conversation.js should use inline delete confirm');
assert(smsConv.includes('qmodem-inline-confirm') && smsConv.includes('isConnected !== false'), 'inline confirm: sms_conversation.js missing inline confirm or isConnected guard');
const smsView = fs.readFileSync(path.join(qmRoot, 'luci/luci-app-qmodem-next/htdocs/luci-static/resources/view/qmodem/sms.js'), 'utf8');
assert(smsView.includes('qmodem-inline-confirm') && smsView.includes('isConnected !== false'), 'inline confirm: sms.js missing inline single-SMS confirm');
const singleDelStart = smsView.indexOf('handleDeleteSimSms:');
const allDelStart = smsView.indexOf('handleDeleteAllSimSms:');
assert(singleDelStart >= 0 && allDelStart > singleDelStart, 'SMS delete: handlers not found');
assert(!smsView.slice(singleDelStart, allDelStart).includes('confirmModal'), 'SMS delete: single SIM delete must not call confirmModal');
assert(!smsView.slice(singleDelStart, allDelStart).includes('ui.showModal'), 'SMS delete: single SIM delete must not open Deleting modal');
assert(smsView.slice(allDelStart).includes('confirmModal'), 'SMS delete: Delete All should keep confirmModal');

const settingsJs = fs.readFileSync(path.join(qmRoot, 'luci/luci-app-qmodem-next/htdocs/luci-static/resources/view/qmodem/settings.js'), 'utf8');
assert(settingsJs.includes("'sim-card'") && settingsJs.includes("'iccid'") && settingsJs.includes("'sim_number'"), 'sim-card: settings.js missing sim-card table');
const pot = fs.readFileSync(path.join(qmRoot, 'luci/luci-app-qmodem-next/po/template/qmodem-next.po'), 'utf8');
const po = fs.readFileSync(path.join(qmRoot, 'luci/luci-app-qmodem-next/po/zh_Hans/luci-app-qmodem-next.po'), 'utf8');
[
	'SIM Card Numbers',
	'Optional fallback phone numbers bound by ICCID. Used when the SIM card does not store its own number (AT+CNUM empty). Hardware SIM number always takes priority.',
	'Invalid ICCID (expected 10-24 alphanumeric characters)'
].forEach((msg) => {
	assert(pot.includes(`msgid "${msg}"`), `sim-card i18n: POT missing msgid ${msg}`);
	const idx = po.indexOf(`msgid "${msg}"`);
	assert(idx >= 0, `sim-card i18n: PO missing msgid ${msg}`);
	const m = po.slice(idx).match(/^msgid "[^"]*"\nmsgstr "([^"]+)"/);
	assert(m && m[1].trim().length > 0, `sim-card i18n: PO missing non-empty msgstr for ${msg}`);
});
console.log('PASS: neighbor table readability, inline SMS confirm, centered confirmModal, settings sim-card, and i18n checks');

// Thermal status runtime VM matrix for 11_modem.js buildThermal() and overview.js buildThermalSummary(),
// APN fallback in 11_modem.js, muted fallback, thSig update, and zero qmodem-badge--success on thermal badges
function extractJsFn(source, name) {
	const start = source.indexOf(`function ${name}(`);
	assert(start >= 0, `function ${name} not found`);
	let depth = 0;
	let inBody = false;
	for (let i = start; i < source.length; i++) {
		const ch = source[i];
		if (ch === '{') {
			depth++;
			inBody = true;
		} else if (ch === '}') {
			depth--;
			if (inBody && depth === 0)
				return source.slice(start, i + 1);
		}
	}
	throw new Error(`unterminated function ${name}`);
}

const m11ThermalSrc = [
	'var STATUS_VALUE_LABELS = { "Normal": function() { return "Normal"; }, "Throttled": function() { return "Throttled"; }, "unknown": function() { return "Unknown"; } };',
	extractJsFn(m11, 'stripTempUnit'),
	extractJsFn(m11, 'isValidTemp'),
	extractJsFn(m11, 'buildThermal'),
	'buildThermal'
].join('\n');
const m11BuildThermal = vm.runInNewContext(m11ThermalSrc, {
	_: (s) => s,
	qmodem: { isPlaceholderValue: (k, v) => v === null || v === undefined || v === '' || String(v).trim() === '-' }
});

const ovThermalSrc = [
	extractJsFn(ov, 'stripTempUnit'),
	extractJsFn(ov, 'isValidTempString'),
	extractJsFn(ov, 'buildThermalSummary'),
	'buildThermalSummary'
].join('\n');
const ovBuildThermalSummary = vm.runInNewContext(ovThermalSrc, {
	translateInfoValue: (k, fn, v) => String(v || '').trim(),
	isEmptyValue: (k, v) => v === null || v === undefined || v === '' || String(v).trim() === '-'
});

const thermalMatrix = [
	{ status: 'Normal', isNormal: true, isWarning: false },
	{ status: 'Throttled', isNormal: false, isWarning: true },
	{ status: 'Warning', isNormal: false, isWarning: true },
	{ status: 'Critical', isNormal: false, isWarning: true },
	{ status: 'Overheat', isNormal: false, isWarning: true },
	{ status: 'High', isNormal: false, isWarning: true },
	{ status: 'Hot', isNormal: false, isWarning: true },
	{ status: 'Unknown', isNormal: false, isWarning: false }
];

thermalMatrix.forEach(({ status, isNormal, isWarning }) => {
	const entries = [
		{ key: 'temperature', value: '47 °C' },
		{ key: 'Thermal Sensors', value: 'Modem 47.0 / AP 46.0 °C' },
		{ key: 'Thermal Status', value: status }
	];
	const r11 = m11BuildThermal(entries);
	assert.strictEqual(r11.statusLabel, status, `11_modem statusLabel mismatch for ${status}`);
	assert.strictEqual(r11.isNormal, isNormal, `11_modem isNormal mismatch for ${status}`);
	assert.strictEqual(r11.isWarning, isWarning, `11_modem isWarning mismatch for ${status}`);
	assert.strictEqual(r11.throttled, isWarning, `11_modem throttled alias mismatch for ${status}`);

	const rov = ovBuildThermalSummary(entries);
	assert.strictEqual(rov.statusLabel, status, `overview statusLabel mismatch for ${status}`);
	assert.strictEqual(rov.isWarning, isWarning, `overview isWarning mismatch for ${status}`);
	assert.strictEqual(rov.throttled, isWarning, `overview throttled alias mismatch for ${status}`);
});

const normalOnly11 = m11BuildThermal([{ key: 'Thermal Status', value: 'Normal' }]);
assert.strictEqual(normalOnly11.mainTemp, '');
assert.strictEqual(normalOnly11.sensorsClean, '');
assert.strictEqual(normalOnly11.statusLabel, 'Normal');
assert.strictEqual(normalOnly11.isWarning, false);

const normalOnlyOv = ovBuildThermalSummary([{ key: 'Thermal Status', value: 'Normal' }]);
assert.strictEqual(normalOnlyOv.mainTemp, '');
assert.strictEqual(normalOnlyOv.sensorsClean, '');
assert.strictEqual(normalOnlyOv.statusLabel, 'Normal');
assert.strictEqual(normalOnlyOv.isWarning, false);

assert(m11.indexOf("e.key === 'Active APN'") < m11.indexOf("e.key === 'APN'"), '11_modem.js must prefer Active APN before APN fallback');
assert(m11.includes('thermal.statusLabel && thermal.isWarning'), '11_modem.js must gate warning badge on thermal.isWarning');
assert(m11.includes('tNodes.length === 0 && thermal.statusLabel'), '11_modem.js missing status-only muted fallback');
assert(!/thermal\.throttled\s*\?[^;]*qmodem-badge--success/.test(m11), '11_modem.js must not use qmodem-badge--success for thermal status');

assert(ov.includes("t.isWarning ? 'qmodem-badge--warning' : 'qmodem-badge--neutral'"), 'overview.js thermal_merged must use neutral badge');
assert(ov.includes("thermal.isWarning ? 'qmodem-badge--warning' : 'qmodem-badge--neutral'"), 'overview.js KPI thermal card must use neutral badge');
assert(ov.includes("th.displayText + '|' + (th.isWarning ? '1' : '0')"), 'overview.js thSig must track isWarning');
assert(ov.includes("t.displayText + '|' + (t.isWarning ? '1' : '0')"), 'overview.js lastText must track isWarning');
assert(!/(?:t|thermal)\.throttled\s*\?[^;\n]*qmodem-badge--success/.test(ov), 'overview.js must not use qmodem-badge--success for thermal status');

console.log('PASS: buildThermal/buildThermalSummary matrix, APN fallback, muted fallback, and neutral thermal badges');
