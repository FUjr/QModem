'use strict';
'require view';
'require poll';
'require ui';
'require dom';
'require qmodem.qmodem as qmodem';

qmodem.ensureStylesheet();

var TRANSLATABLE_VALUE_KEYS = {
	'SIM Status': true,
	'SIM Type': true,
	'SIM Hot-Swap': true,
	'connect_status': true,
	'Connect Status': true,
	'Thermal Status': true,
	'Service Status': true,
	'Service Domain': true,
	'Roaming': true,
	'IMS Registration': true,
	'VoLTE': true,
	'VoNR': true,
	'RRC State': true,
	'Voice Mode': true,
	'APN Mode': true,
	'Active APN': true,
	'PDP Context': true,
	'EN-DC Status': true,
	'5G Option': true,
	'network_mode': true,
	'Network Mode': true,
	'USB Speed': true,
	'Link Speed': true,
	'Data Protocol': true,
	'PDN Bearer': true,
	'PDN Bearer Status': true
};

var STATUS_VALUE_LABELS = {
	'Yes': function() { return _('Yes'); },
	'No': function() { return _('Disabled'); },
	'ready': function() { return _('Ready'); },
	'not inserted': function() { return _('Not inserted'); },
	'miss': function() { return _('Not inserted'); },
	'unknown': function() { return _('Unknown'); },
	'Normal': function() { return _('Normal'); },
	'Throttled': function() { return _('Throttled'); },
	'No service': function() { return _('No service'); },
	'Limited service': function() { return _('Limited service'); },
	'Valid service': function() { return _('Valid service'); },
	'Limited regional service': function() { return _('Limited regional service'); },
	'Power saving': function() { return _('Power saving'); },
	'CS only': function() { return _('CS only'); },
	'PS only': function() { return _('PS only'); },
	'PS+CS': function() { return _('PS+CS'); },
	'No roaming': function() { return _('No roaming'); },
	'Roaming': function() { return _('Roaming'); },
	'Registered': function() { return _('Registered'); },
	'Not registered': function() { return _('Not registered'); },
	'Available': function() { return _('Available'); },
	'Connected': function() { return _('Connected'); },
	'Disconnected': function() { return _('Disconnected'); },
	'Idle': function() { return _('Idle'); },
	'Inactive': function() { return _('Inactive'); },
	'Enabled': function() { return _('Enabled'); },
	'Disabled': function() { return _('Disabled'); },
	'Enabled (VoLTE Ready)': function() { return _('Enabled (VoLTE Ready)'); },
	'Voice Centric': function() { return _('Voice Centric'); },
	'Data Centric': function() { return _('Data Centric'); },
	'Auto': function() { return _('Auto'); },
	'SA + NSA': function() { return _('SA + NSA'); },
	'SA Only': function() { return _('SA Only'); },
	'NSA Only': function() { return _('NSA Only'); },
	'USIM': function() { return _('USIM'); },
	'SIM': function() { return _('SIM'); },
	'NR5G-SA Mode': function() { return _('NR5G-SA Mode'); },
	'EN-DC Mode': function() { return _('EN-DC Mode'); },
	'LTE Mode': function() { return _('LTE Mode'); },
	'WCDMA Mode': function() { return _('WCDMA Mode'); },
	'GSM Mode': function() { return _('GSM Mode'); },
	'super-speed': function() { return _('USB 3.0 SuperSpeed (5 Gbps)'); },
	'super-speed-plus': function() { return _('USB 3.1 SuperSpeed+ (10 Gbps)'); },
	'high-speed': function() { return _('USB 2.0 High-Speed (480 Mbps)'); },
	'full-speed': function() { return _('USB 1.1 Full-Speed (12 Mbps)'); }
};

var PRIMARY_TAB_DEFS = [
	{ id: 'Cell Information', title: function() { return _('Cell Information'); } },
	{ id: 'Network Information', title: function() { return _('Network Information'); } },
	{ id: 'Base Information', title: function() { return _('Base Information'); } },
	{ id: 'SIM Information', title: function() { return _('SIM Information'); } }
];

var VALID_SCS_KHZ = {
	'15': true, '30': true, '60': true, '120': true, '240': true, '480': true, '960': true
};

function isEmptyValue(key, v) {
	return qmodem.isPlaceholderValue(key, v);
}

function isDividerEntry(entry) {
	if (!entry || entry.type !== 'plain_text')
		return false;
	var k = String(entry.key || '').trim();
	var v = String(entry.value || '').trim();
	var fn = String(entry.full_name || '').trim();
	if (!k)
		return false;
	if (!fn && k === v)
		return true;
	if (/_INFO$/i.test(k))
		return true;
	return false;
}

function ratFromString(s) {
	var u = String(s || '').toUpperCase();
	if (!u)
		return '';
	if (u.indexOf('WCDMA') !== -1 || u.indexOf('UMTS') !== -1)
		return 'WCDMA';
	if (u.indexOf('GSM') !== -1)
		return 'GSM';
	if (u.indexOf('NR') !== -1 || u.indexOf('5G') !== -1)
		return 'NR';
	if (u.indexOf('LTE') !== -1 || u.indexOf('4G') !== -1)
		return 'LTE';
	return '';
}

function annotateCellEntries(cellEntries) {
	var activeSectionRat = '';
	var singleModeRat = '';
	for (var m = 0; m < cellEntries.length; m++) {
		var me = cellEntries[m];
		if (!me) continue;
		var mk = String(me.key || '').toLowerCase();
		if (mk === 'network_mode' || mk === 'system mode' || mk === 'network mode') {
			var mv = String(me.value || '').trim();
			if (/^NR5G(?:[-_\s]SA)?$/i.test(mv))
				singleModeRat = 'NR';
			else if (/^LTE(?:\s+Mode|\s+with\s+.*CA)?$/i.test(mv))
				singleModeRat = 'LTE';
			else
				singleModeRat = '';
			break;
		}
	}

	var out = [];
	for (var i = 0; i < cellEntries.length; i++) {
		var e = cellEntries[i];
		if (!e) continue;
		if (isDividerEntry(e)) {
			activeSectionRat = ratFromString(e.key);
			out.push(Object.assign({}, e, { _isDivider: true, _rat: activeSectionRat }));
			continue;
		}
		var explicitRat = ratFromString(e.extra_info) || ratFromString(e.key);
		var effRat = explicitRat || activeSectionRat || singleModeRat || '';
		var nameRat = explicitRat || activeSectionRat || ratFromString(e.full_name) || singleModeRat || '';
		out.push(Object.assign({}, e, { _isDivider: false, _rat: effRat, _signalRat: nameRat }));
	}
	return out;
}

function formatBandDisplay(val, rat) {
	if (val === null || val === undefined)
		return '';
	var s = String(val).trim();
	if (!s || s === '0')
		return s;
	if (rat !== 'NR' && rat !== 'LTE')
		return s;
	var prefix = rat === 'NR' ? 'N' : 'B';
	var parts = s.split(/\s*\/\s*/);
	var formatted = parts.map(function(p) {
		var t = p.trim();
		if (/^[1-9]\d*$/.test(t))
			return prefix + t;
		return t;
	});
	return formatted.join(' / ');
}

function formatBandwidthDisplay(val) {
	if (val === null || val === undefined)
		return '';
	var s = String(val).trim();
	if (!s || s === '0' || s === 'M')
		return '';
	var parts = s.split(/\s*\/\s*/);
	var out = [];
	for (var i = 0; i < parts.length; i++) {
		var t = parts[i].trim();
		if (!t || t === '0' || t === 'M')
			continue;
		if (/^(?:1\.4|[1-9]\d*(?:\.\d+)?)M$/i.test(t))
			out.push(t.slice(0, -1) + ' MHz');
		else if (/^(?:1\.4|[1-9]\d*(?:\.\d+)?)$/.test(t))
			out.push(t + ' MHz');
		else
			out.push(t);
	}
	return out.join(' / ');
}

function formatScsDisplay(val) {
	if (val === null || val === undefined)
		return '';
	var s = String(val).trim();
	if (VALID_SCS_KHZ[s])
		return s + ' kHz';
	return s;
}

function stripTempUnit(s) {
	return String(s || '').replace(/\s*(?:°\s*C|℃|C)\s*$/i, '').trim();
}

function isValidTempString(s) {
	if (s === null || s === undefined)
		return false;
	var clean = stripTempUnit(s);
	if (!clean || /^NaN$/i.test(clean))
		return false;
	return true;
}

function translateInfoValue(key, fullName, value, entryRat) {
	if (isEmptyValue(key, value))
		return '';
	var s = String(value).trim();
	if (key === 'ISP' || key === 'Carrier')
		return qmodem.formatPlmn(s);
	if (key === 'connect_status' || key === 'Connect Status' || fullName === 'Connect Status') {
		if (s === 'Yes' || s === 'Connected')
			return _('Connected');
		if (s === 'No' || s === 'Disconnected')
			return _('Disconnected');
	}
	if ((TRANSLATABLE_VALUE_KEYS[key] || TRANSLATABLE_VALUE_KEYS[fullName]) && STATUS_VALUE_LABELS[s])
		return STATUS_VALUE_LABELS[s]();
	if (key === 'Network Type' || key === 'network_type')
		return qmodem.formatNetworkType(s);
	if (/^(?:band|nr-sa_band|nr-nsa_band|lte_band|nr5g band|lte band|freq band indicator)$/i.test(String(key || '')))
		return formatBandDisplay(s, entryRat);
	if (/bandwidth|^lte_dl$|^nr-sa_dl$|^nr-nsa_dl$|^lte bw$|^nr5g bw$/i.test(String(key || '')))
		return formatBandwidthDisplay(s);
	if (/^scs$/i.test(String(key || '')))
		return formatScsDisplay(s);
	if (/^temperature$/i.test(String(key || '')))
		return isValidTempString(s) ? (stripTempUnit(s) + ' °C') : '';
	return s;
}

function formatEntryLabel(entry) {
	var raw = entry.full_name || entry.key || '';
	var base = _(raw);
	return entry.extra_info ? base + ' (' + _(entry.extra_info) + ')' : base;
}

function buildThermalSummary(entries) {
	var temp = null;
	var sensors = null;
	var statusRaw = null;

	for (var i = 0; i < entries.length; i++) {
		var e = entries[i];
		if (!e || isEmptyValue(e.key, e.value))
			continue;
		if (e.key === 'temperature' && isValidTempString(e.value))
			temp = String(e.value).trim();
		else if (e.key === 'Thermal Sensors')
			sensors = String(e.value).trim();
		else if (e.key === 'Thermal Status')
			statusRaw = String(e.value).trim();
	}

	if (temp === null && sensors === null && statusRaw === null)
		return null;

	var hasExtended = (sensors !== null || statusRaw !== null);
	var statusLabel = statusRaw !== null ? translateInfoValue('Thermal Status', 'Thermal Protection Status', statusRaw, '') : '';
	var isWarning = statusRaw !== null && /^(?:throttled|warning|critical|overheat|high|hot)$/i.test(statusRaw);
	var throttled = isWarning;
	var mainTemp = temp !== null ? (stripTempUnit(temp) + ' °C') : '';
	var sensorsClean = sensors !== null ? (stripTempUnit(sensors) + ' °C') : '';

	var parts = [];
	if (mainTemp) parts.push(mainTemp);
	if (statusLabel) parts.push(statusLabel);
	if (sensorsClean) parts.push(sensorsClean);

	return {
		mainTemp: mainTemp,
		statusLabel: statusLabel,
		isWarning: isWarning,
		throttled: throttled,
		sensorsClean: sensorsClean,
		hasExtended: hasExtended,
		displayText: parts.join(' | ')
	};
}

function normalizeSectionEntries(entries, sectionId) {
	var isBaseTab = sectionId === 'Base Information';
	var isCellTab = sectionId === 'Cell Information';
	var source = isCellTab ? annotateCellEntries(entries) : entries;
	var filtered = [];
	var thermal = isBaseTab ? buildThermalSummary(source) : null;
	var thermalEmitted = false;

	for (var i = 0; i < source.length; i++) {
		var e = source[i];
		if (!e)
			continue;
		if (e._isDivider) {
			filtered.push({
				type: 'subhead',
				key: e.key,
				full_name: e.full_name || e.key,
				value: e.value,
				_rat: e._rat
			});
			continue;
		}
		if (isBaseTab && (e.key === 'temperature' || e.key === 'Thermal Sensors' || e.key === 'Thermal Status')) {
			if (thermal && thermal.hasExtended) {
				if (!thermalEmitted) {
					filtered.push({
						type: 'thermal_merged',
						key: 'temperature',
						full_name: 'Temperature & Sensors',
						value: thermal.displayText,
						thermal: thermal
					});
					thermalEmitted = true;
				}
				continue;
			}
			if (e.key === 'temperature' && isValidTempString(e.value)) {
				filtered.push(Object.assign({}, e, { value: stripTempUnit(e.value) + ' °C' }));
			}
			continue;
		}
		if (isEmptyValue(e.key, e.value))
			continue;
		if (/bandwidth|^lte_dl$|^nr-sa_dl$|^nr-nsa_dl$/i.test(String(e.key || '')) && formatBandwidthDisplay(e.value) === '')
			continue;
		filtered.push(e);
	}

	var result = [];
	var idx = 0;
	while (idx < filtered.length) {
		var a = filtered[idx];
		var b = (idx + 1 < filtered.length) ? filtered[idx + 1] : null;
		if (b && a.type === 'plain_text' && b.type === 'plain_text' &&
		    (a.extra_info || '') === (b.extra_info || '') &&
		    (a._rat || '') === (b._rat || '')) {
			var ka = a.key, kb = b.key;
			if ((ka === 'MCC' && kb === 'MNC') || (ka === 'MNC' && kb === 'MCC')) {
				var mcc = ka === 'MCC' ? a.value : b.value;
				var mnc = ka === 'MNC' ? a.value : b.value;
				result.push({
					type: 'plain_text',
					key: 'MCC_MNC',
					full_name: 'MCC / MNC',
					extra_info: a.extra_info,
					value: mcc + ' / ' + mnc
				});
				idx += 2;
				continue;
			}
			if ((ka === 'DL Bandwidth' && kb === 'UL Bandwidth') || (ka === 'UL Bandwidth' && kb === 'DL Bandwidth')) {
				var dlBw = formatBandwidthDisplay(ka === 'DL Bandwidth' ? a.value : b.value);
				var ulBw = formatBandwidthDisplay(ka === 'UL Bandwidth' ? a.value : b.value);
				if (dlBw && ulBw) {
					result.push({
						type: 'plain_text',
						key: 'DL_UL_BW',
						full_name: 'DL / UL Bandwidth',
						extra_info: a.extra_info,
						value: 'DL ' + dlBw + ' / UL ' + ulBw
					});
					idx += 2;
					continue;
				}
			}
			if ((ka === 'AMBR DL' && kb === 'AMBR UL') || (ka === 'AMBR UL' && kb === 'AMBR DL')) {
				var dlAmbr = ka === 'AMBR DL' ? a.value : b.value;
				var ulAmbr = ka === 'AMBR UL' ? a.value : b.value;
				result.push({
					type: 'plain_text',
					key: 'AMBR_PAIR',
					full_name: 'Downlink / Uplink AMBR',
					extra_info: a.extra_info,
					value: 'DL ' + dlAmbr + ' / UL ' + ulAmbr
				});
				idx += 2;
				continue;
			}
			if ((ka === 'CQI DL' && kb === 'CQI UL') || (ka === 'CQI UL' && kb === 'CQI DL')) {
				var dlCqi = ka === 'CQI DL' ? a.value : b.value;
				var ulCqi = ka === 'CQI UL' ? a.value : b.value;
				result.push({
					type: 'plain_text',
					key: 'CQI_PAIR',
					full_name: 'CQI (DL / UL)',
					extra_info: a.extra_info,
					value: 'DL ' + dlCqi + ' / UL ' + ulCqi
				});
				idx += 2;
				continue;
			}
			if ((ka === 'Rx Rate' && kb === 'Tx Rate') || (ka === 'Tx Rate' && kb === 'Rx Rate')) {
				var rx = ka === 'Rx Rate' ? a.value : b.value;
				var tx = ka === 'Tx Rate' ? a.value : b.value;
				result.push({
					type: 'plain_text',
					key: 'RATE_PAIR',
					full_name: 'Traffic Rate (RX / TX)',
					extra_info: a.extra_info,
					value: '↓ ' + rx + ' / ↑ ' + tx
				});
				idx += 2;
				continue;
			}
		}
		result.push(a);
		idx += 1;
	}
	return result;
}

function findEntry(list, predicate) {
	for (var i = 0; i < list.length; i++) {
		if (predicate(list[i]))
			return list[i];
	}
	return null;
}

function findSignalBar(annotatedCells, candidates) {
	for (var c = 0; c < candidates.length; c++) {
		var targetKey = candidates[c];
		var nrMatch = null;
		var firstMatch = null;
		for (var i = 0; i < annotatedCells.length; i++) {
			var e = annotatedCells[i];
			if (!e || e.type !== 'progress_bar' || isEmptyValue(e.key, e.value))
				continue;
			var ek = String(e.key || '').toUpperCase();
			if (ek !== targetKey)
				continue;
			if (!firstMatch)
				firstMatch = e;
			if (!nrMatch && e._signalRat === 'NR')
				nrMatch = e;
		}
		if (nrMatch || firstMatch)
			return { key: targetKey, entry: nrMatch || firstMatch };
	}
	return null;
}

function formatTimestamp(now) {
	return now.getFullYear() + '-' +
		String(now.getMonth() + 1).padStart(2, '0') + '-' +
		String(now.getDate()).padStart(2, '0') + ' ' +
		String(now.getHours()).padStart(2, '0') + ':' +
		String(now.getMinutes()).padStart(2, '0') + ':' +
		String(now.getSeconds()).padStart(2, '0');
}

function setTextIfChanged(el, text) {
	if (el && el.textContent !== text)
		el.textContent = text;
}

function buildKvPaneState(pane) {
	var grid = E('div', { 'class': 'qmodem-ov-kv-grid' });
	var loadingMsg = E('div', { 'class': 'spinning qmodem-tab-pane' }, _('Loading modem information...'));
	var emptyMsg = E('div', { 'class': 'qmodem-notice qmodem-notice--info' }, _('No information available'));
	dom.content(pane, [loadingMsg]);
	return {
		pane: pane,
		grid: grid,
		loadingMsg: loadingMsg,
		emptyMsg: emptyMsg,
		items: [],
		signature: '',
		loaded: false
	};
}

function renderKvEntryNode(entry) {
	if (entry.type === 'subhead') {
		var subTitle = (entry.full_name && entry.full_name !== 'Information' && entry.full_name !== entry.key)
			? _(entry.full_name)
			: (/_INFO$/i.test(entry.key) ? (entry.value || entry.key.replace(/_INFO$/i, '')) : _(entry.key));
		var heading = E('div', { 'class': 'qmodem-ov-subhead' }, [ subTitle ]);
		return {
			root: heading,
			type: 'subhead',
			lastText: entry.key
		};
	}

	var label = E('div', { 'class': 'qmodem-ov-kv-label' }, [ formatEntryLabel(entry) ]);
	var valueBox;

	if (entry.type === 'progress_bar') {
		var meter = qmodem.renderMeter(entry.value, entry.min_value, entry.max_value, entry.key, entry.unit);
		var valStr = String(entry.value) + (entry.unit ? ' ' + entry.unit : '');
		var valText = E('span', { 'class': 'qmodem-ov-kv-num' }, [ valStr ]);
		valueBox = E('div', { 'class': 'qmodem-ov-kv-value qmodem-ov-kv-bar-wrap' }, [meter, valText]);
		return {
			root: E('div', { 'class': 'qmodem-ov-kv-item qmodem-ov-kv-full' }, [label, valueBox]),
			label: label,
			valueBox: valueBox,
			meterHost: valueBox,
			numEl: valText,
			type: 'progress_bar',
			lastText: valStr + '|' + entry.min_value + '|' + entry.max_value
		};
	}

	if (entry.type === 'thermal_merged' && entry.thermal) {
		var t = entry.thermal;
		var children = [];
		if (t.mainTemp)
			children.push(E('strong', {}, [ t.mainTemp ]));
		if (t.statusLabel)
			children.push(E('span', { 'class': 'qmodem-badge ' + (t.isWarning ? 'qmodem-badge--warning' : 'qmodem-badge--neutral') }, [ t.statusLabel ]));
		if (t.sensorsClean)
			children.push(E('span', { 'class': 'qmodem-ov-temp-sensors' }, [ t.sensorsClean ]));
		valueBox = E('div', { 'class': 'qmodem-ov-kv-value qmodem-ov-temp-wrap' }, children);
		return {
			root: E('div', { 'class': 'qmodem-ov-kv-item qmodem-ov-kv-full' }, [label, valueBox]),
			label: label,
			valueBox: valueBox,
			type: 'thermal_merged',
			lastText: t.displayText + '|' + (t.isWarning ? '1' : '0')
		};
	}

	var display = translateInfoValue(entry.key, entry.full_name, entry.value, entry._rat);
	valueBox = E('div', { 'class': 'qmodem-ov-kv-value' }, [ display ]);
	return {
		root: E('div', { 'class': 'qmodem-ov-kv-item' }, [label, valueBox]),
		label: label,
		valueBox: valueBox,
		type: 'plain_text',
		lastText: display
	};
}

function updateKvPaneInPlace(state, entries) {
	state.loaded = true;
	if (!entries || entries.length === 0) {
		dom.content(state.pane, [state.emptyMsg]);
		state.items = [];
		state.signature = '';
		return;
	}

	if (state.grid.parentNode !== state.pane)
		dom.content(state.pane, [state.grid]);

	var signature = entries.map(function(e) {
		return e.type + ':' + (e.key || '') + ':' + (e.full_name || '') + ':' + (e.extra_info || '') + ':' + (e._rat || '');
	}).join('\n');

	if (state.signature !== signature || state.items.length !== entries.length) {
		var frag = [];
		state.items = [];
		for (var i = 0; i < entries.length; i++) {
			var item = renderKvEntryNode(entries[i]);
			state.items.push(item);
			frag.push(item.root);
		}
		dom.content(state.grid, frag);
		state.signature = signature;
		return;
	}

	for (var j = 0; j < entries.length; j++) {
		var e = entries[j];
		var it = state.items[j];
		if (it.type === 'subhead')
			continue;
		if (it.type === 'progress_bar') {
			var valStr = String(e.value) + (e.unit ? ' ' + e.unit : '');
			var barSig = valStr + '|' + e.min_value + '|' + e.max_value;
			if (it.lastText !== barSig) {
				var newMeter = qmodem.renderMeter(e.value, e.min_value, e.max_value, e.key, e.unit);
				var newNum = E('span', { 'class': 'qmodem-ov-kv-num' }, [ valStr ]);
				dom.content(it.meterHost, [newMeter, newNum]);
				it.numEl = newNum;
				it.lastText = barSig;
			}
		} else if (it.type === 'thermal_merged' && e.thermal) {
			var th = e.thermal;
			var thSig = th.displayText + '|' + (th.isWarning ? '1' : '0');
			if (it.lastText !== thSig) {
				var rebuilt = renderKvEntryNode(e);
				dom.content(it.valueBox, Array.prototype.slice.call(rebuilt.valueBox.childNodes));
				it.lastText = thSig;
			}
		} else {
			var nextText = translateInfoValue(e.key, e.full_name, e.value, e._rat);
			if (it.lastText !== nextText) {
				setTextIfChanged(it.valueBox, nextText);
				it.lastText = nextText;
			}
		}
	}
}

function buildKpiState() {
	var root = E('fieldset', { 'class': 'cbi-section qmodem-ov-kpi-section' });
	var grid = E('div', { 'class': 'qmodem-ov-kpi-grid' });
	root.appendChild(grid);

	function makeCard(title) {
		var titleEl = E('div', { 'class': 'qmodem-ov-kpi-title' }, title);
		var primaryEl = E('div', { 'class': 'qmodem-ov-kpi-primary' }, '—');
		var secondaryEl = E('div', { 'class': 'qmodem-ov-kpi-sub' }, '');
		var badgeEl = E('span', { 'class': 'qmodem-badge', 'style': 'display:none;' }, '');
		var barHost = E('div', { 'class': 'qmodem-ov-kpi-bar', 'style': 'display:none;' });
		var card = E('div', { 'class': 'qmodem-ov-kpi-card' }, [
			E('div', { 'class': 'qmodem-ov-kpi-head' }, [titleEl, badgeEl]),
			primaryEl,
			barHost,
			secondaryEl
		]);
		grid.appendChild(card);
		return { card: card, titleEl: titleEl, primaryEl: primaryEl, secondaryEl: secondaryEl, badgeEl: badgeEl, barHost: barHost };
	}

	return {
		root: root,
		device: makeCard(_('Device / Status')),
		carrier: makeCard(_('Carrier / Network')),
		thermal: makeCard(_('Temperature')),
		sig1: makeCard(_('RSRP')),
		sig2: makeCard(_('RSRQ')),
		sig3: makeCard(_('SINR'))
	};
}

function updateKpiInPlace(kpi, grouped) {
	var base = grouped['Base Information'] || [];
	var sim = grouped['SIM Information'] || [];
	var net = grouped['Network Information'] || [];
	var cellRaw = grouped['Cell Information'] || [];
	var cell = annotateCellEntries(cellRaw);

	// Card 1: Device / Status (name -> model -> manufacturer)
	var nameEntry = findEntry(base, function(e) { return e.key === 'name' && !isEmptyValue(e.key, e.value); }) ||
		findEntry(base, function(e) { return e.key === 'model' && !isEmptyValue(e.key, e.value); }) ||
		findEntry(base, function(e) { return e.key === 'manufacturer' && !isEmptyValue(e.key, e.value); });
	var connEntry = findEntry(base, function(e) { return e.key === 'connect_status' || e.full_name === 'Connect Status'; });
	var revEntry = findEntry(base, function(e) { return e.key === 'revision' && !isEmptyValue(e.key, e.value); });
	setTextIfChanged(kpi.device.primaryEl, nameEntry ? String(nameEntry.value) : '—');
	setTextIfChanged(kpi.device.secondaryEl, revEntry ? String(revEntry.value) : '');
	if (connEntry && !isEmptyValue(connEntry.key, connEntry.value)) {
		var connRaw = String(connEntry.value);
		var isConnected = connRaw === 'Yes' || connRaw === 'Connected';
		setTextIfChanged(kpi.device.badgeEl, translateInfoValue(connEntry.key, connEntry.full_name, connRaw, ''));
		kpi.device.badgeEl.className = 'qmodem-badge ' + (isConnected ? 'qmodem-badge--success' : 'qmodem-badge--warning');
		kpi.device.badgeEl.style.display = '';
	} else {
		kpi.device.badgeEl.style.display = 'none';
	}

	// Card 2: Carrier / Network (handles all 12 vendors)
	var ispEntry = findEntry(sim, function(e) { return e.key === 'ISP' && !isEmptyValue(e.key, e.value); }) ||
		findEntry(net, function(e) { return e.key === 'Carrier' && !isEmptyValue(e.key, e.value); });
	var cellModeEntry = findEntry(cell, function(e) {
		var k = String(e.key || '').toLowerCase();
		return (k === 'system mode' || k === 'network_mode' || k === 'network mode') && !isEmptyValue(e.key, e.value);
	});
	var netTypeEntry = findEntry(net, function(e) {
		var k = String(e.key || '').toLowerCase();
		return (k === 'network_type' || k === 'network type') && !isEmptyValue(e.key, e.value);
	}) || cellModeEntry;
	var netTypeNorm = netTypeEntry ? qmodem.formatNetworkType(netTypeEntry.value) : '';
	var cellModeNorm = cellModeEntry ? qmodem.formatNetworkType(cellModeEntry.value) : '';
	if (netTypeNorm === '5G NR' && (cellModeNorm === '5G SA' || cellModeNorm === '5G NSA (EN-DC)'))
		netTypeNorm = cellModeNorm;

	var lteBand = findEntry(cell, function(e) {
		return e._rat === 'LTE' && /^(?:band|lte_band|lte band|freq band indicator)$/i.test(String(e.key || '')) && !isEmptyValue(e.key, e.value);
	});
	var nrBand = findEntry(cell, function(e) {
		return e._rat === 'NR' && /^(?:band|nr-sa_band|nr-nsa_band|nr5g band|freq band indicator)$/i.test(String(e.key || '')) && !isEmptyValue(e.key, e.value);
	});
	var anyBand = findEntry(cell, function(e) {
		return /^(?:band|nr-sa_band|nr-nsa_band|lte_band|freq band indicator|nr5g band|lte band)$/i.test(String(e.key || '')) && !isEmptyValue(e.key, e.value);
	});

	var nrBw = findEntry(cell, function(e) {
		return e._rat === 'NR' && /^(?:dl bandwidth|bandwidth|nr-sa_dl|nr-nsa_dl|nr5g bw)$/i.test(String(e.key || '')) && formatBandwidthDisplay(e.value) !== '';
	});
	var anyBw = findEntry(cell, function(e) {
		return /^(?:dl bandwidth|bandwidth|nr-sa_dl|nr-nsa_dl|lte_dl|nr5g bw|lte bw)$/i.test(String(e.key || '')) && formatBandwidthDisplay(e.value) !== '';
	});

	var carrierPrimary = ispEntry ? qmodem.formatPlmn(ispEntry.value) : (netTypeNorm || '—');
	setTextIfChanged(kpi.carrier.primaryEl, carrierPrimary || '—');
	var carrierParts = [];
	if (netTypeNorm && ispEntry)
		carrierParts.push(netTypeNorm);
	if (lteBand && nrBand && lteBand !== nrBand) {
		carrierParts.push(formatBandDisplay(lteBand.value, 'LTE') + ' + ' + formatBandDisplay(nrBand.value, 'NR'));
	} else if (nrBand) {
		carrierParts.push(formatBandDisplay(nrBand.value, 'NR'));
	} else if (anyBand) {
		carrierParts.push(formatBandDisplay(anyBand.value, anyBand._rat));
	}
	var chosenBw = nrBw || anyBw;
	if (chosenBw) {
		var bwText = formatBandwidthDisplay(chosenBw.value);
		if (bwText)
			carrierParts.push(bwText);
	}
	setTextIfChanged(kpi.carrier.secondaryEl, carrierParts.join(' · '));

	// Card 3: Temperature (no NaN, handles "37.5 C" cleanly)
	var thermal = buildThermalSummary(base);
	if (thermal) {
		kpi.thermal.card.style.display = '';
		setTextIfChanged(kpi.thermal.primaryEl, thermal.mainTemp || '—');
		setTextIfChanged(kpi.thermal.secondaryEl, thermal.sensorsClean || '');
		if (thermal.statusLabel) {
			setTextIfChanged(kpi.thermal.badgeEl, thermal.statusLabel);
			kpi.thermal.badgeEl.className = 'qmodem-badge ' + (thermal.isWarning ? 'qmodem-badge--warning' : 'qmodem-badge--neutral');
			kpi.thermal.badgeEl.style.display = '';
		} else {
			kpi.thermal.badgeEl.style.display = 'none';
		}
	} else {
		kpi.thermal.card.style.display = '';
		setTextIfChanged(kpi.thermal.primaryEl, '—');
		setTextIfChanged(kpi.thermal.secondaryEl, '');
		kpi.thermal.badgeEl.style.display = 'none';
	}

	// Cards 4-6: Adaptive 5G/4G/3G/2G Signal Bars
	var s1 = findSignalBar(cell, ['RSRP', 'RSCP', 'RSSI', 'RXLEV']);
	var s2 = findSignalBar(cell, ['RSRQ', 'EC/IO', 'ECN0']);
	var s3Candidates = ['SINR'];
	if (!s1 || s1.key !== 'RSSI')
		s3Candidates.push('RSSI');
	if (!s1 || s1.key !== 'RXLEV')
		s3Candidates.push('RXLEV');
	var s3 = findSignalBar(cell, s3Candidates);

	var slots = [
		{ card: kpi.sig1, found: s1, fallbackTitle: 'RSRP' },
		{ card: kpi.sig2, found: s2, fallbackTitle: 'RSRQ' },
		{ card: kpi.sig3, found: s3, fallbackTitle: 'SINR' }
	];
	slots.forEach(function(slot) {
		if (slot.found && slot.found.entry) {
			var e = slot.found.entry;
			setTextIfChanged(slot.card.titleEl, _(e.key || slot.fallbackTitle));
			setTextIfChanged(slot.card.primaryEl, String(e.value) + (e.unit ? ' ' + e.unit : ''));
			slot.card.barHost.style.display = '';
			dom.content(slot.card.barHost, [qmodem.renderMeter(e.value, e.min_value, e.max_value, e.key, e.unit)]);
			var sub = e.extra_info ? _(e.extra_info) : (e._signalRat && e._signalRat !== 'LTE' && e._signalRat !== 'NR' ? e._signalRat : (e._signalRat || ''));
			setTextIfChanged(slot.card.secondaryEl, sub);
		} else {
			setTextIfChanged(slot.card.titleEl, _(slot.fallbackTitle));
			setTextIfChanged(slot.card.primaryEl, '—');
			slot.card.barHost.style.display = 'none';
			setTextIfChanged(slot.card.secondaryEl, '');
		}
	});
}

return view.extend({
	load: function() {
		return qmodem.getModemSections();
	},

	buildModemView: function(modemId) {
		var warnHost = E('div', { 'class': 'qmodem-ov-warnings' });
		var kpi = buildKpiState();

		var tabsHost = E('div', { 'class': 'qmodem-ov-tabs-host' });
		var group = E('div', { 'data-section-id': 'qmodem_ov_' + modemId });
		var paneStates = {};
		var tabOrder = [];

		PRIMARY_TAB_DEFS.forEach(function(def) {
			var pane = E('div', {
				'class': 'cbi-tabcontainer',
				'data-tab': def.id,
				'data-tab-title': def.title()
			});
			paneStates[def.id] = buildKvPaneState(pane);
			tabOrder.push(def.id);
			group.appendChild(pane);
		});

		tabsHost.appendChild(group);
		ui.tabs.initTabGroup(group.childNodes);

		var copyrightFooter = E('div', {
			'class': 'qmodem-ov-footer',
			'style': 'display: none;'
		});

		var root = E('div', { 'class': 'qmodem-ov-modem-root' }, [
			warnHost,
			kpi.root,
			tabsHost,
			copyrightFooter
		]);

		return {
			modemId: modemId,
			root: root,
			warnHost: warnHost,
			kpi: kpi,
			tabsHost: tabsHost,
			tabGroup: group,
			paneStates: paneStates,
			tabOrder: tabOrder,
			copyrightFooter: copyrightFooter,
			lastWarnSig: ''
		};
	},

	ensureTabPane: function(viewState, className) {
		if (viewState.paneStates[className])
			return viewState.paneStates[className];
		var title = _(className);
		var pane = E('div', {
			'class': 'cbi-tabcontainer',
			'data-tab': className,
			'data-tab-title': title
		});
		viewState.paneStates[className] = buildKvPaneState(pane);
		viewState.tabOrder.push(className);
		if (viewState.tabGroup.getAttribute('data-initialized') === 'true') {
			pane.setAttribute('data-tab-active', 'false');
			viewState.tabGroup.appendChild(pane);
			var menu = viewState.tabGroup.previousElementSibling;
			if (menu && menu.classList && menu.classList.contains('cbi-tabmenu')) {
				menu.appendChild(E('li', {
					'class': 'cbi-tab-disabled',
					'data-tab': className
				}, E('a', {
					'href': '#',
					'click': ui.tabs.switchTab.bind(ui.tabs)
				}, [ title ])));
			}
		} else {
			viewState.tabGroup.appendChild(pane);
			ui.tabs.initTabGroup(viewState.tabGroup.childNodes);
		}
		return viewState.paneStates[className];
	},

	updateModemView: function(viewState, selectEl, updateTimeEl, refreshBtn, reqSeqRef) {
		var modemId = viewState.modemId;
		var seq = ++reqSeqRef.value;

		if (refreshBtn) {
			refreshBtn.disabled = true;
			refreshBtn.classList.add('spinning');
		}

		return Promise.all([
			L.resolveDefault(qmodem.getBaseInfo(modemId), null),
			L.resolveDefault(qmodem.getSimInfo(modemId), null),
			L.resolveDefault(qmodem.getNetworkInfo(modemId), null),
			L.resolveDefault(qmodem.getCellInfo(modemId), null),
			L.resolveDefault(qmodem.getCopyright(modemId), null)
		]).then(function(results) {
			if (seq !== reqSeqRef.value || selectEl.value !== modemId)
				return;

			var allInfo = [];
			var failedCount = 0;
			for (var i = 0; i < 4; i++) {
				if (results[i] && Array.isArray(results[i].modem_info))
					allInfo = allInfo.concat(results[i].modem_info);
				else if (!results[i])
					failedCount++;
			}

			var grouped = {
				'Base Information': [],
				'SIM Information': [],
				'Network Information': [],
				'Cell Information': []
			};
			var warnings = [];
			if (failedCount === 4) {
				warnings.push(_('Failed to load modem information.'));
			} else if (failedCount > 0) {
				warnings.push(_('Some modem information sections failed to refresh.'));
			}

			for (var j = 0; j < allInfo.length; j++) {
				var entry = allInfo[j];
				if (!entry)
					continue;
				if (entry.type === 'warning_message') {
					var wmsg = entry.value || entry.message || entry.full_name || '';
					if (wmsg) {
						var full = (entry.full_name && entry.value && entry.full_name !== entry.value)
							? _(String(entry.full_name)) + ' ' + String(entry.value)
							: _(String(wmsg));
						warnings.push(full);
					}
					continue;
				}
				var cls = entry['class'] || 'Base Information';
				if (!grouped[cls])
					grouped[cls] = [];
				grouped[cls].push(entry);
			}

			var warnSig = warnings.join('\n');
			if (viewState.lastWarnSig !== warnSig) {
				if (warnings.length > 0) {
					dom.content(viewState.warnHost, E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
						warnings.map(function(w) { return E('p', {}, [ w ]); })));
				} else {
					dom.content(viewState.warnHost, []);
				}
				viewState.lastWarnSig = warnSig;
			}

			updateKpiInPlace(viewState.kpi, grouped);

			Object.keys(grouped).forEach(function(clsName) {
				var st = this.ensureTabPane(viewState, clsName);
				var normalized = normalizeSectionEntries(grouped[clsName] || [], clsName);
				updateKvPaneInPlace(st, normalized);
			}, this);

			var copyrightData = results[4];
			if (copyrightData && copyrightData.copyright) {
				var cp = copyrightData.copyright;
				var cpParts = [];
				for (var ck in cp) {
					if (!isEmptyValue(ck, cp[ck]))
						cpParts.push(_(ck) + ': ' + cp[ck]);
				}
				if (cpParts.length > 0) {
					setTextIfChanged(viewState.copyrightFooter, cpParts.join(' | '));
					viewState.copyrightFooter.style.display = '';
				} else {
					viewState.copyrightFooter.style.display = 'none';
				}
			} else {
				viewState.copyrightFooter.style.display = 'none';
			}

			setTextIfChanged(updateTimeEl, _('Last update') + ': ' + formatTimestamp(new Date()));
		}.bind(this)).catch(function(e) {
			if (seq !== reqSeqRef.value || selectEl.value !== modemId)
				return;
			dom.content(viewState.warnHost, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
				[ _('Error loading modem information: %s').format(e.message || String(e)) ]));
			viewState.lastWarnSig = '__err__:' + (e.message || String(e));
		}).finally(function() {
			if (refreshBtn && seq === reqSeqRef.value) {
				refreshBtn.disabled = false;
				refreshBtn.classList.remove('spinning');
			}
		});
	},

	render: function(sections) {
		var self = this;
		var modems = (sections || []).filter(function(m) {
			return m.enabled && m.at_port;
		});

		if (modems.length === 0) {
			return E('div', { 'class': 'cbi-map qmodem-view' }, [
				E('h2', { 'name': 'content' }, _('Modem Overview')),
				E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
					_('No modems configured or all modems are disabled.'))
			]);
		}

		var container = E('div', { 'class': 'cbi-map qmodem-view qmodem-ov-map' }, [
			E('h2', { 'name': 'content' }, _('Modem Overview'))
		]);
		var reqSeqRef = { value: 0 };

		var updateTimeEl = E('span', {
			'class': 'qmodem-topbar-updated',
			'id': 'update_time_display'
		}, _('Last update') + ': -');

		var currentView = null;
		var refreshBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'click': function() {
				if (currentView)
					self.updateModemView(currentView, topbar.select, updateTimeEl, refreshBtn, reqSeqRef);
			}
		}, _('Refresh'));

		var topbar = qmodem.createModemTopbar(modems, {
			selectId: 'modem_selector',
			rightChildren: [updateTimeEl, refreshBtn]
		});
		container.appendChild(topbar.bar);

		var host = E('div', { 'id': 'modem_info_container' });
		container.appendChild(host);

		var lastFetchAt = 0;
		var mountModem = function() {
			var selectedId = topbar.select.value;
			currentView = self.buildModemView(selectedId);
			dom.content(host, currentView.root);
			lastFetchAt = Date.now();
			self.updateModemView(currentView, topbar.select, updateTimeEl, refreshBtn, reqSeqRef);
		};

		topbar.select.addEventListener('change', mountModem);
		mountModem();

		poll.add(function() {
			if (Date.now() - lastFetchAt < 2000)
				return Promise.resolve();
			if (currentView && topbar.select.value === currentView.modemId) {
				lastFetchAt = Date.now();
				return self.updateModemView(currentView, topbar.select, updateTimeEl, refreshBtn, reqSeqRef);
			}
		}, 10);

		return container;
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
