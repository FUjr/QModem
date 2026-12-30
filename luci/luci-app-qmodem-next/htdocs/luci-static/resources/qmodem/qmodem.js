'use strict';
'require rpc';
'require uci';
'require ui';

// Pre-declare all RPC methods
var callBaseInfo = rpc.declare({
	object: 'qmodem',
	method: 'base_info',
	params: ['config_section'],
	expect: { }
});

var callCellInfo = rpc.declare({
	object: 'qmodem',
	method: 'cell_info',
	params: ['config_section'],
	expect: { }
});

var callInfo = rpc.declare({
	object: 'qmodem',
	method: 'info',
	params: ['config_section'],
	expect: { }
});

var callNetworkInfo = rpc.declare({
	object: 'qmodem',
	method: 'network_info',
	params: ['config_section'],
	expect: { }
});

var callSimInfo = rpc.declare({
	object: 'qmodem',
	method: 'sim_info',
	params: ['config_section'],
	expect: { }
});

var callGetAtCfg = rpc.declare({
	object: 'qmodem',
	method: 'get_at_cfg',
	params: ['config_section'],
	expect: { }
});

var callGetImei = rpc.declare({
	object: 'qmodem',
	method: 'get_imei',
	params: ['config_section'],
	expect: { }
});

var callGetMode = rpc.declare({
	object: 'qmodem',
	method: 'get_mode',
	params: ['config_section'],
	expect: { }
});

var callGet5gLan = rpc.declare({
	object: 'qmodem',
	method: 'get_5g_lan',
	params: ['config_section'],
	expect: { }
});

var callSet5gLan = rpc.declare({
	object: 'qmodem',
	method: 'set_5g_lan',
	params: ['config_section', 'enabled'],
	expect: { }
});

var callGetLockband = rpc.declare({
	object: 'qmodem',
	method: 'get_lockband',
	params: ['config_section'],
	expect: { }
});

var callGetNeighborcell = rpc.declare({
	object: 'qmodem',
	method: 'get_neighborcell',
	params: ['config_section'],
	expect: { }
});

var callStartCellScan = rpc.declare({
	object: 'qmodem',
	method: 'start_cell_scan',
	params: ['config_section', 'mode'],
	expect: { }
});

var callGetCellScan = rpc.declare({
	object: 'qmodem',
	method: 'get_cell_scan',
	params: ['config_section'],
	expect: { }
});

var callGetNetworkPrefer = rpc.declare({
	object: 'qmodem',
	method: 'get_network_prefer',
	params: ['config_section'],
	expect: { }
});

var callGetDns = rpc.declare({
	object: 'qmodem',
	method: 'get_dns',
	params: ['config_section'],
	expect: { }
});

var callGetSms = rpc.declare({
	object: 'qmodem',
	method: 'get_sms',
	params: ['config_section'],
	expect: { }
});

var callGetDisabledFeatures = rpc.declare({
	object: 'qmodem',
	method: 'get_disabled_features',
	params: ['config_section'],
	expect: { }
});

var callGetRebootCaps = rpc.declare({
	object: 'qmodem',
	method: 'get_reboot_caps',
	params: ['config_section'],
	expect: { }
});

var callGetCopyright = rpc.declare({
	object: 'qmodem',
	method: 'get_copyright',
	params: ['config_section'],
	expect: { }
});

var callSendAt = rpc.declare({
	object: 'qmodem',
	method: 'send_at',
	params: ['config_section', 'params'],
	expect: { }
});

var callSendSms = rpc.declare({
	object: 'qmodem',
	method: 'send_sms',
	params: ['config_section', 'params'],
	expect: { }
});

var callDeleteSms = rpc.declare({
	object: 'qmodem',
	method: 'delete_sms',
	params: ['config_section', 'index'],
	expect: { }
});

var callSetMode = rpc.declare({
	object: 'qmodem',
	method: 'set_mode',
	params: ['config_section', 'mode'],
	expect: { }
});

var callSetImei = rpc.declare({
	object: 'qmodem',
	method: 'set_imei',
	params: ['config_section', 'imei'],
	expect: { }
});

var callSetLockband = rpc.declare({
	object: 'qmodem',
	method: 'set_lockband',
	params: ['config_section', 'params'],
	expect: { }
});

var callSetNeighborcell = rpc.declare({
	object: 'qmodem',
	method: 'set_neighborcell',
	params: ['config_section', 'params'],
	expect: { }
});

var callSetNetworkPrefer = rpc.declare({
	object: 'qmodem',
	method: 'set_network_prefer',
	params: ['config_section', 'params'],
	expect: { }
});

var callDoReboot = rpc.declare({
	object: 'qmodem',
	method: 'do_reboot',
	params: ['config_section', 'params'],
	expect: { }
});

var callClearDialLog = rpc.declare({
	object: 'qmodem',
	method: 'clear_dial_log',
	params: ['config_section'],
	expect: { }
});

var callDialStatus = rpc.declare({
	object: 'qmodem',
	method: 'dial_status',
	params: ['config_section'],
	expect: { }
});

var callGetConnectStatus = rpc.declare({
	object: 'qmodem',
	method: 'get_connect_status',
	params: ['config_section'],
	expect: { }
});

var callGetDialLog = rpc.declare({
	object: 'qmodem',
	method: 'get_dial_log',
	params: ['config_section'],
	expect: { }
});

var callModemDial = rpc.declare({
	object: 'qmodem',
	method: 'modem_dial',
	params: ['config_section'],
	expect: { }
});

var callModemHang = rpc.declare({
	object: 'qmodem',
	method: 'modem_hang',
	params: ['config_section'],
	expect: { }
});

var callModemRedial = rpc.declare({
	object: 'qmodem',
	method: 'modem_redial',
	params: ['config_section'],
	expect: { }
});

var getRcStatus = rpc.declare({
	object: 'rc',
	method: 'list',
	params: ['name'],
	expect: { }
});

var callGetSimSwitchCapabilities = rpc.declare({
	object: 'qmodem',
	method: 'get_sim_switch_capabilities',
	params: ['config_section'],
	expect: { }
});

var callGetSimSlot = rpc.declare({
	object: 'qmodem',
	method: 'get_sim_slot',
	params: ['config_section'],
	expect: { }
});

var callSetSimSlot = rpc.declare({
	object: 'qmodem',
	method: 'set_sim_slot',
	params: ['config_section', 'slot'],
	expect: { }
});

var PLMN_NAMES = {
	'46000': function() { return _('China Mobile'); },
	'46002': function() { return _('China Mobile'); },
	'46004': function() { return _('China Mobile'); },
	'46007': function() { return _('China Mobile'); },
	'46008': function() { return _('China Mobile'); },
	'46001': function() { return _('China Unicom'); },
	'46006': function() { return _('China Unicom'); },
	'46009': function() { return _('China Unicom'); },
	'46003': function() { return _('China Telecom'); },
	'46005': function() { return _('China Telecom'); },
	'46011': function() { return _('China Telecom'); },
	'46012': function() { return _('China Telecom'); },
	'46015': function() { return _('China Broadnet'); },
	'46020': function() { return _('China Tietong'); },
	'45400': function() { return 'CSL'; },
	'45403': function() { return '3HK'; },
	'45406': function() { return 'SmarTone'; },
	'45412': function() { return 'CMHK'; },
	'46601': function() { return 'FarEasTone'; },
	'46692': function() { return 'Chunghwa Telecom'; },
	'46697': function() { return 'Taiwan Mobile'; },
	'310260': function() { return 'T-Mobile US'; },
	'310410': function() { return 'AT&T'; },
	'311480': function() { return 'Verizon'; }
};

var stylesheetLoaded = false;

return L.Class.extend({
	// Idempotently load shared dual-theme stylesheet
	ensureStylesheet: function() {
		if (stylesheetLoaded || typeof document === 'undefined' || !document.head)
			return;
		var href = L.resource('qmodem/qmodem-next.css');
		var existing = document.querySelector('link[data-qmodem-css="1"]');
		if (existing) {
			stylesheetLoaded = true;
			return;
		}
		var links = document.getElementsByTagName('link');
		for (var i = 0; i < links.length; i++) {
			if (links[i].getAttribute('href') === href) {
				stylesheetLoaded = true;
				return;
			}
		}
		document.head.appendChild(E('link', {
			'rel': 'stylesheet',
			'type': 'text/css',
			'href': href,
			'data-qmodem-css': '1'
		}));
		stylesheetLoaded = true;
	},

	// Shared compact topbar with unified modem selector
	createModemTopbar: function(modems, opts) {
		opts = opts || {};
		var selectId = opts.selectId || 'modem_selector';
		var select = E('select', {
			'class': 'cbi-input-select',
			'id': selectId
		});

		(modems || []).forEach(function(m) {
			var label = m.displayName || (m.alias ? m.alias + ' (' + String(m.name || m.id).toUpperCase() + ')' : String(m.name || m.id).toUpperCase());
			select.appendChild(E('option', { 'value': m.id }, [ label ]));
		});

		if (opts.selectedId && (modems || []).some(function(m) { return m.id === opts.selectedId; })) {
			select.value = opts.selectedId;
		}

		var rightBox = E('div', { 'class': 'qmodem-topbar-right' }, opts.rightChildren || []);
		var bar = E('fieldset', { 'class': 'cbi-section qmodem-topbar' }, [
			E('div', { 'class': 'qmodem-topbar-left' }, [
				E('label', { 'for': selectId, 'class': 'qmodem-topbar-label' }, [ opts.label || _('Modem Name') ]),
				select
			]),
			rightBox
		]);

		return {
			bar: bar,
			select: select,
			rightBox: rightBox
		};
	},

	// Promise-based LuCI confirmation modal (replaces native window.confirm)
	confirmModal: function(title, body, confirmLabel, btnClass) {
		return new Promise(function(resolve) {
			var settled = false;
			var overlayEl = null;
			var onOverlayClick = null;
			var onKeyDown = null;
			var finish = function(result) {
				if (settled)
					return;
				settled = true;
				if (overlayEl && onOverlayClick)
					overlayEl.removeEventListener('click', onOverlayClick);
				if (onKeyDown && typeof document !== 'undefined')
					document.removeEventListener('keydown', onKeyDown);
				ui.hideModal();
				resolve(result);
			};

			var contentNodes = [];
			if (body && typeof body === 'object' && body.nodeType) {
				contentNodes.push(body);
			} else if (Array.isArray(body)) {
				contentNodes = body;
			} else {
				contentNodes.push(E('p', {}, [ String(body || '') ]));
			}

			contentNodes.push(E('div', { 'class': 'right' }, [
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-neutral',
					'click': function() { finish(false); }
				}, _('Cancel')),
				' ',
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button ' + (btnClass || 'cbi-button-action'),
					'click': function() { finish(true); }
				}, confirmLabel || _('Confirm'))
			]));

			var modalEl = ui.showModal(title || _('Confirm'), contentNodes, 'qmodem-confirm-modal');
			overlayEl = (modalEl && modalEl.parentNode) ||
				(typeof document !== 'undefined' ? document.getElementById('modal_overlay') : null);
			if (overlayEl && typeof overlayEl.addEventListener === 'function') {
				onOverlayClick = function(ev) {
					if (ev.target === overlayEl)
						finish(false);
				};
				overlayEl.addEventListener('click', onOverlayClick);
			}
			if (typeof document !== 'undefined' && typeof document.addEventListener === 'function') {
				onKeyDown = function(ev) {
					if (ev.key === 'Escape' || ev.key === 'Esc')
						finish(false);
				};
				document.addEventListener('keydown', onKeyDown);
			}
		});
	},

	// Unified vendor AT result verdict (handles multi-RAT "OK,ERROR" unlocks and all 12 vendor keys)
	isAtResultSuccess: function(resObj, opts) {
		opts = opts || {};
		if (resObj && resObj.result && typeof resObj.result === 'object')
			resObj = resObj.result;
		if (resObj && String(resObj.status || '') === '0' &&
		    String(resObj.error || '').toLowerCase().indexOf('unsupported') !== -1) {
			return {
				ok: false,
				unsupported: true,
				message: String(resObj.error || '')
			};
		}
		if (resObj && (resObj.status === 'unsupported' || resObj.status === 'error')) {
			var errMsg = resObj.error || resObj.set_lockband || resObj.set_imei ||
				resObj.set_network_prefer || resObj.setlockcell || resObj.set_mode || resObj.status || '';
			return {
				ok: false,
				unsupported: resObj.status === 'unsupported',
				message: String(errMsg)
			};
		}
		if (!resObj || resObj.success === false || resObj.error) {
			var failMsg = resObj && (resObj.error || resObj.set_lockband || resObj.set_network_prefer ||
				resObj.set_imei || resObj.setlockcell || resObj.set_mode || resObj.result || resObj.status);
			return {
				ok: false,
				unsupported: false,
				message: (failMsg !== undefined && failMsg !== null) ? String(failMsg) : ''
			};
		}
		if (resObj.success === true) {
			return { ok: true, unsupported: false, message: '' };
		}

		var raw = '';
		var keys = ['setlockcell', 'set_mode', 'set_imei', 'set_lockband', 'set_network_prefer', 'result'];
		for (var i = 0; i < keys.length; i++) {
			var v = resObj[keys[i]];
			if (v !== undefined && v !== null) {
				raw = String(v);
				break;
			}
		}

		if (opts.multiRatUnlock) {
			var hasOk = /(?:^|[\r\n,])\s*OK\s*(?:$|[\r\n,])/.test(raw);
			if (hasOk)
				return { ok: true, unsupported: false, message: '' };
			return {
				ok: false,
				unsupported: false,
				message: raw.trim() || String(resObj.status || '')
			};
		}

		var hasErr = /(?:^|[\r\n])\s*(?:ERROR(?:\s*:.*)?|NOK|FAIL|NO CARRIER|NO DIALTONE|NO ANSWER|BUSY|TIMEOUT|COMMAND NOT SUPPORT|\+CM[ES]\s+ERROR(?:\s*:.*)?|Invalid\b.*)\s*(?:$|[\r\n])/i.test(raw);
		if (hasErr) {
			return {
				ok: false,
				unsupported: false,
				message: raw.trim()
			};
		}
		var st = String(resObj.status || '').trim();
		var statusOk = (st === '1' || /^ok$/i.test(st));
		if (raw.trim() === '') {
			if (!statusOk && !opts.allowEmpty) {
				return {
					ok: false,
					unsupported: false,
					message: ''
				};
			}
			return { ok: true, unsupported: false, message: '' };
		}
		if (!/(?:^|[\r\n])\s*OK\s*(?:$|[\r\n])/.test(raw) && !statusOk) {
			return {
				ok: false,
				unsupported: false,
				message: raw.trim()
			};
		}
		return { ok: true, unsupported: false, message: '' };
	},

	// Format pure 5-6 digit PLMN codes with localized operator names
	formatPlmn: function(val) {
		if (val === null || val === undefined)
			return '';
		var s = String(val).trim();
		if (/^\d{5,6}$/.test(s) && PLMN_NAMES[s])
			return PLMN_NAMES[s]() + ' (' + s + ')';
		var upper = s.toUpperCase();
		if (upper === 'CHN-CMCC' || upper === 'CMCC' || upper === 'CHINA MOBILE')
			return _('China Mobile');
		if (upper === 'CHN-UNICOM' || upper === 'CUCC' || upper === 'UNICOM' || upper === 'CHINA UNICOM')
			return _('China Unicom');
		if (upper === 'CHN-CT' || upper === 'CHN-TELECOM' || upper === 'CT' || upper === 'CTCC' || upper === 'CHINA TELECOM')
			return _('China Telecom');
		if (upper === 'CHN-CBN' || upper === 'CBN' || upper === 'CHINA BROADNET')
			return _('China Broadnet');
		return s;
	},

	// Normalize network type labels uniformly across Huawei, Quectel, and other vendors
	formatNetworkType: function(val) {
		if (val === null || val === undefined)
			return '';
		var s = String(val).trim();
		if (!s)
			return '';
		var u = s.toUpperCase().replace(/\s+/g, ' ');
		if (/NR5G[-_ ]?SA|NR[-_ ]?5GC|5G[-_ ]?SA/.test(u))
			return '5G SA';
		if (/NR5G[-_ ]?NSA|EN[-_ ]?DC|5G[-_ ]?NSA/.test(u))
			return '5G NSA (EN-DC)';
		if (/\bNR5G\b|^5G$|^NR$/.test(u))
			return '5G NR';
		if (/LTE[-_ ]?A|LTE[-_ ]?CA|TDD[-_ ]?LTE|FDD[-_ ]?LTE|^LTE$/.test(u))
			return '4G LTE';
		if (/WCDMA|UMTS|HSPA|HSUPA|HSDPA|TD-SCDMA/.test(u))
			return '3G WCDMA';
		if (/^GSM|EDGE|GPRS/.test(u))
			return '2G GSM';
		return s;
	},

	// Detect vendor placeholder strings without ever hiding numeric 0
	isPlaceholderValue: function(key, val) {
		if (val === null || val === undefined || val === '')
			return true;
		var s = String(val).trim();
		if (s === '')
			return true;
		if (/^(?:-+|N\/A|NA|\/|NaN(?:\s*(?:°\s*C|℃|C))?)$/i.test(s))
			return true;
		if (s === 'M' && /bandwidth|^bw$|_dl$|_ul$/i.test(String(key || '')))
			return true;
		return false;
	},

	// Signal quality tier for color-coded meters and badges
	signalTier: function(metric, numVal) {
		var n = parseFloat(numVal);
		if (isNaN(n))
			return 'neutral';
		var m = String(metric || '').toUpperCase();
		if (m === 'RSRP' || m === 'RSCP') {
			if (n >= -80) return 'excellent';
			if (n >= -95) return 'good';
			if (n >= -110) return 'fair';
			return 'poor';
		}
		if (m === 'RSRQ' || m === 'EC/IO' || m === 'ECN0') {
			if (n >= -10) return 'excellent';
			if (n >= -15) return 'good';
			if (n >= -20) return 'fair';
			return 'poor';
		}
		if (m === 'SINR') {
			if (n >= 20) return 'excellent';
			if (n >= 10) return 'good';
			if (n >= 0) return 'fair';
			return 'poor';
		}
		if (m === 'RSSI' || m === 'RXLEV') {
			if (n >= -70) return 'excellent';
			if (n >= -85) return 'good';
			if (n >= -100) return 'fair';
			return 'poor';
		}
		return 'good';
	},

	// Render dual-theme .qmodem-meter element
	renderMeter: function(value, min, max, metric, unit) {
		var val = parseFloat(value);
		var lo = parseFloat(min);
		var hi = parseFloat(max);
		var span = hi - lo;
		var pct = (!isNaN(val) && !isNaN(lo) && !isNaN(hi) && span > 0)
			? Math.max(0, Math.min(100, ((val - lo) / span) * 100))
			: 0;
		var tier = this.signalTier(metric, val);
		var u = unit || '';
		var title = String(value) + (u ? ' ' + u : '') + (span > 0 ? ' (' + min + '..' + max + (u ? ' ' + u : '') + ')' : '');
		return E('div', { 'class': 'qmodem-meter', 'title': title }, [
			E('div', { 'class': 'qmodem-meter-track' }, [
				E('div', {
					'class': 'qmodem-meter-fill qmodem-meter-fill--' + tier,
					'style': 'width:' + pct.toFixed(1) + '%'
				})
			])
		]);
	},

	// Get modem base information
	getBaseInfo: function(section) {
		return callBaseInfo(section);
	},

	// Get modem cell information
	getCellInfo: function(section) {
		return callCellInfo(section);
	},

	// Get modem general information
	getInfo: function(section) {
		return callInfo(section);
	},

	// Get network information
	getNetworkInfo: function(section) {
		return callNetworkInfo(section);
	},

	// Get SIM information
	getSimInfo: function(section) {
		return callSimInfo(section);
	},

	// Get AT configuration
	getAtCfg: function(section) {
		return callGetAtCfg(section);
	},

	// Get IMEI
	getImei: function(section) {
		return callGetImei(section);
	},

	// Get current mode
	getMode: function(section) {
		return callGetMode(section);
	},

	// Get 5G LAN configuration
	get5gLan: function(section) {
		return callGet5gLan(section);
	},

	// Set 5G LAN configuration
	set5gLan: function(section, enabled) {
		return callSet5gLan(section, enabled);
	},

	// Get lock band configuration
	getLockBand: function(section) {
		return callGetLockband(section);
	},

	// Get neighbor cell info
	getNeighborCell: function(section) {
		return callGetNeighborcell(section);
	},

	// Start async cell scan (AT+QSCAN=1/2/3; mode: 'lte'|'nr'|'all')
	startCellScan: function(section, mode) {
		return callStartCellScan(section, mode);
	},

	// Poll async full cell scan state/results
	getCellScan: function(section) {
		return callGetCellScan(section);
	},

	// Get network preference
	getNetworkPrefer: function(section) {
		return callGetNetworkPrefer(section);
	},

	// Get DNS servers
	getDns: function(section) {
		return callGetDns(section);
	},

	// Get SMS messages
	getSms: function(section) {
		return callGetSms(section);
	},

	// Get disabled features
	getDisabledFeatures: function(section) {
		return callGetDisabledFeatures(section);
	},

	// Get reboot capabilities
	getRebootCaps: function(section) {
		return callGetRebootCaps(section);
	},

	// Get copyright information
	getCopyright: function(section) {
		return callGetCopyright(section);
	},

	// Send AT command
	sendAt: function(section, port, command, use_ubus) {
		var params = {
			port: port,
			at: command
		};

		if (use_ubus !== undefined && use_ubus !== null) {
			params.use_ubus = use_ubus;
		}

		return callSendAt(section, params);
	},

	// Send SMS
	sendSms: function(section, phoneNumber, content) {
		return callSendSms(section, {
			phone_number: phoneNumber,
			message_content: content
		});
	},

	// Delete SMS
	deleteSms: function(section, index) {
		return callDeleteSms(section, String(index));
	},

	// Set mode
	setMode: function(section, mode) {
		return callSetMode(section, mode);
	},

	// Set IMEI
	setImei: function(section, imei) {
		return callSetImei(section, imei);
	},

	// Set lock band
	setLockBand: function(section, params) {
		return callSetLockband(section, params);
	},

	// Set neighbor cell
	setNeighborCell: function(section, params) {
		return callSetNeighborcell(section, params);
	},

	// Set network preference
	setNetworkPrefer: function(section, params) {
		return callSetNetworkPrefer(section, params);
	},

	// Reboot modem
	doReboot: function(section, method) {
		return callDoReboot(section, {
			method: method || 'soft'
		});
	},

	// Clear dial log
	clearDialLog: function(section) {
		return callClearDialLog(section);
	},

	// Get dial status
	getDialStatus: function(section) {
		return callDialStatus(section);
	},

	// Get connection status
	getConnectStatus: function(section) {
		return callGetConnectStatus(section);
	},

	// Get dial log
	getDialLog: function(section) {
		return callGetDialLog(section);
	},

	// Dial modem
	modemDial: function(section) {
		return callModemDial(section);
	},

	// Hang modem
	modemHang: function(section) {
		return callModemHang(section);
	},

	// Redial modem
	modemRedial: function(section) {
		return callModemRedial(section);
	},

	// Get QModem network running status
	rcStatus: function(name) {
		return getRcStatus(name).then(function(data) {
			if (data && data[name]) {
				return data;
			}
			return false;
		});
	},

	// Get all modem sections with consistent displayName
	getModemSections: function() {
		return uci.load('qmodem').then(function() {
			var sections = [];
			uci.sections('qmodem', 'modem-device', function(s) {
				var name = s.name || s['.name'];
				var upper = String(name).toUpperCase();
				var alias = s.alias || '';
				sections.push({
					id: s['.name'],
					name: name,
					alias: alias,
					displayName: alias ? alias + ' (' + upper + ')' : upper,
					manufacturer: s.manufacturer || '',
					platform: s.platform || '',
					data_interface: s.data_interface || '',
					at_port: s.at_port || '',
					use_ubus: s.use_ubus,
					state: s.state || '',
					enable_dial: s.enable_dial,
					enabled: s.state !== 'disabled' && s.enabled !== '0'
				});
			});
			return sections;
		});
	},

	// Localized signal strength formatter
	formatSignal: function(value, type) {
		if (!value || value === 'N/A') return 'N/A';

		var num = parseFloat(value);
		if (isNaN(num)) return value;

		var tier = this.signalTier(type, num);
		var labels = {
			'excellent': function() { return _('Excellent'); },
			'good': function() { return _('Good'); },
			'fair': function() { return _('Fair'); },
			'poor': function() { return _('Poor'); }
		};
		var unit = (type === 'rsrq' || type === 'sinr' || type === 'ecio' || type === 'ecn0') ? ' dB' : ' dBm';
		return labels[tier] ? (value + unit + ' (' + labels[tier]() + ')') : (value + unit);
	},

	// Get SIM switch support
	callGetSimSwitchCapabilities: function(section) {
		return callGetSimSwitchCapabilities(section);
	},

	// Get current SIM slot
	getSimSlot: function(section) {
		return callGetSimSlot(section);
	},

	// Set SIM slot
	setSimSlot: function(section, slot) {
		return callSetSimSlot(section, slot);
	}
});
