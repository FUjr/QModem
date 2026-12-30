'use strict';
'require baseclass';
'require qmodem.qmodem as qmodem';

qmodem.ensureStylesheet();

var _infoCache = {};
var INFO_CACHE_TTL_MS = 9500;

var STATUS_VALUE_LABELS = {
	'ready': function() { return _('Ready'); },
	'not inserted': function() { return _('Not inserted'); },
	'miss': function() { return _('Not inserted'); },
	'unknown': function() { return _('Unknown'); },
	'Normal': function() { return _('Normal'); },
	'Throttled': function() { return _('Throttled'); },
	'Power saving': function() { return _('Power saving'); },
	'Connected': function() { return _('Connected'); },
	'Disconnected': function() { return _('Disconnected'); },
	'Enabled': function() { return _('Enabled'); },
	'Disabled': function() { return _('Disabled'); },
	'super-speed': function() { return _('USB 3.0 SuperSpeed (5 Gbps)'); },
	'super-speed-plus': function() { return _('USB 3.1 SuperSpeed+ (10 Gbps)'); },
	'high-speed': function() { return _('USB 2.0 High-Speed (480 Mbps)'); },
	'full-speed': function() { return _('USB 1.1 Full-Speed (12 Mbps)'); }
};

function stripTempUnit(s) {
	return String(s || '').replace(/\s*(?:°\s*C|℃|C)\s*$/i, '').trim();
}

function isValidTemp(s) {
	var clean = stripTempUnit(s);
	return Boolean(clean && !/^NaN$/i.test(clean));
}

function findEntry(arr, pred) {
	for (var i = 0; i < arr.length; i++) {
		if (arr[i] && pred(arr[i]))
			return arr[i];
	}
	return null;
}

function ratFromString(s) {
	var u = String(s || '').toUpperCase();
	if (!u) return '';
	if (u.indexOf('WCDMA') !== -1 || u.indexOf('UMTS') !== -1) return 'WCDMA';
	if (u.indexOf('GSM') !== -1) return 'GSM';
	if (u.indexOf('NR') !== -1 || u.indexOf('5G') !== -1) return 'NR';
	if (u.indexOf('LTE') !== -1 || u.indexOf('4G') !== -1) return 'LTE';
	return '';
}

function annotateCellEntries(entries) {
	var currentRat = '';
	return entries.map(function(e) {
		var r = ratFromString(e.key) || ratFromString(e.extra_info);
		if (r && (e.key === e.value || /_INFO$/i.test(String(e.key || '')))) {
			currentRat = r;
			return e;
		}
		var inferred = r || currentRat;
		if (!inferred) {
			var v = ratFromString(e.value);
			if (v && /mode|type/i.test(String(e.key || '')))
				currentRat = v;
		}
		return Object.assign({}, e, { _rat: inferred || currentRat });
	});
}

function formatBandDisplay(val, rat) {
	var s = String(val || '').trim();
	if (!s || qmodem.isPlaceholderValue('band', s))
		return '';
	if (/^[0-9]+$/.test(s)) {
		if (rat === 'NR') return 'N' + s;
		if (rat === 'LTE') return 'B' + s;
	}
	return s;
}

function formatBandwidthDisplay(val) {
	var s = String(val || '').trim();
	if (!s || qmodem.isPlaceholderValue('bandwidth', s))
		return '';
	if (/^[0-9]+(?:\.[0-9]+)?$/.test(s))
		return s + ' MHz';
	return s;
}

function findSignalBar(cellEntries, keys) {
	var bars = cellEntries.filter(function(e) {
		return e && e.type === 'progress_bar' && !qmodem.isPlaceholderValue(e.key, e.value);
	});
	for (var i = 0; i < keys.length; i++) {
		var k = keys[i].toUpperCase();
		var found = findEntry(bars, function(e) {
			return String(e.key || '').toUpperCase() === k;
		});
		if (found)
			return found;
	}
	return null;
}

function buildThermal(baseEntries) {
	var temp = null;
	var sensors = null;
	var statusRaw = null;
	for (var i = 0; i < baseEntries.length; i++) {
		var e = baseEntries[i];
		if (!e || qmodem.isPlaceholderValue(e.key, e.value))
			continue;
		if (e.key === 'temperature' && isValidTemp(e.value))
			temp = String(e.value).trim();
		else if (e.key === 'Thermal Sensors')
			sensors = String(e.value).trim();
		else if (e.key === 'Thermal Status')
			statusRaw = String(e.value).trim();
	}
	if (temp === null && sensors === null && statusRaw === null)
		return null;
	var statusLabel = statusRaw && STATUS_VALUE_LABELS[statusRaw] ? STATUS_VALUE_LABELS[statusRaw]() : (statusRaw || '');
	var isNormal = Boolean(statusRaw && statusRaw.toLowerCase() === 'normal');
	var isWarning = Boolean(statusRaw && /^(?:throttled|warning|critical|overheat|high|hot)$/i.test(statusRaw));
	return {
		mainTemp: temp !== null ? (stripTempUnit(temp) + ' °C') : '',
		statusLabel: statusLabel,
		isNormal: isNormal,
		isWarning: isWarning,
		throttled: isWarning,
		sensorsClean: sensors !== null ? (stripTempUnit(sensors) + ' °C') : ''
	};
}

function translateStatusWord(raw) {
	var s = String(raw || '').trim();
	return STATUS_VALUE_LABELS[s] ? STATUS_VALUE_LABELS[s]() : s;
}

return baseclass.extend({
	title: _('Modem Info'),

	load: function() {
		return L.resolveDefault(qmodem.getModemSections(), []).then(function(sections) {
			var enabledSections = (sections || []).filter(function(s) {
				return s.enabled && s.at_port;
			});
			var now = Date.now();
			var promises = enabledSections.map(function(section) {
				var cached = _infoCache[section.id];
				if (cached && (now - cached.ts) < INFO_CACHE_TTL_MS) {
					return Promise.resolve({ section: section, info: cached.info });
				}
				return L.resolveDefault(qmodem.getInfo(section.id), null).then(function(res) {
					var allInfo = (res && Array.isArray(res.modem_info)) ? res.modem_info : [];
					_infoCache[section.id] = { ts: Date.now(), info: allInfo };
					return {
						section: section,
						info: allInfo
					};
				});
			});
			return Promise.all(promises);
		});
	},

	render: function(data) {
		if (!data || data.length === 0)
			return null;

		var container = E('div', { 'class': 'qmodem-view' });

		try {
			for (var m = 0; m < data.length; m++) {
				var modem = data[m];
				var infoArray = modem.info || [];
				var base = [];
				var sim = [];
				var net = [];
				var cellRaw = [];
				var warnings = [];

				for (var i = 0; i < infoArray.length; i++) {
					var entry = infoArray[i];
					if (!entry) continue;
					if (entry.type === 'warning_message') {
						var wmsg = entry.value || entry.message || entry.full_name || '';
						if (wmsg) warnings.push(_(String(wmsg)));
						continue;
					}
					if (entry['class'] === 'Base Information') base.push(entry);
					else if (entry['class'] === 'SIM Information') sim.push(entry);
					else if (entry['class'] === 'Network Information') net.push(entry);
					else if (entry['class'] === 'Cell Information') cellRaw.push(entry);
				}

				warnings.forEach(function(w) {
					container.appendChild(E('div', { 'class': 'qmodem-notice qmodem-notice--warning' }, [ w ]));
				});

				var cell = annotateCellEntries(cellRaw);
				var connEntry = findEntry(base, function(e) {
					return (e.key === 'connect_status' || e.full_name === 'Connect Status') && !qmodem.isPlaceholderValue(e.key, e.value);
				});
				var connBadge = null;
				if (connEntry) {
					var cRaw = String(connEntry.value).trim();
					var isConnected = (cRaw === 'Yes' || cRaw === 'Connected');
					connBadge = E('span', {
						'class': 'qmodem-badge ' + (isConnected ? 'qmodem-badge--success' : 'qmodem-badge--warning')
					}, [ isConnected ? _('Connected') : _('Disconnected') ]);
				}

				var headerName = (modem.section && (modem.section.displayName || modem.section.name)) || _('Modem');
				var table = E('table', { 'class': 'table' });
				table.appendChild(E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th', 'colspan': '2' }, [
						E('div', { 'class': 'qmodem-st-head' }, [
							E('div', { 'class': 'qmodem-st-head-left' }, [
								E('span', {}, [ headerName ]),
								connBadge || ''
							]),
							E('a', {
								'class': 'qmodem-st-link',
								'href': L.url('admin/modem/qmodem/overview')
							}, [ _('Details') ])
						])
					])
				]));

				var rows = [];

				// Row 1: Carrier / Network (Operator · RAT · Band · BW)
				var ispEntry = findEntry(sim, function(e) { return e.key === 'ISP' && !qmodem.isPlaceholderValue(e.key, e.value); }) ||
					findEntry(net, function(e) { return e.key === 'Carrier' && !qmodem.isPlaceholderValue(e.key, e.value); });
				var cellModeEntry = findEntry(cell, function(e) {
					var k = String(e.key || '').toLowerCase();
					return (k === 'system mode' || k === 'network_mode' || k === 'network mode') && !qmodem.isPlaceholderValue(e.key, e.value);
				});
				var netTypeEntry = findEntry(net, function(e) {
					var k = String(e.key || '').toLowerCase();
					return (k === 'network_type' || k === 'network type') && !qmodem.isPlaceholderValue(e.key, e.value);
				}) || cellModeEntry;
				var netTypeNorm = netTypeEntry ? qmodem.formatNetworkType(netTypeEntry.value) : '';
				var cellModeNorm = cellModeEntry ? qmodem.formatNetworkType(cellModeEntry.value) : '';
				if (netTypeNorm === '5G NR' && (cellModeNorm === '5G SA' || cellModeNorm === '5G NSA (EN-DC)'))
					netTypeNorm = cellModeNorm;

				var lteBand = findEntry(cell, function(e) {
					return e._rat === 'LTE' && /^(?:band|lte_band|lte band|freq band indicator)$/i.test(String(e.key || '')) && !qmodem.isPlaceholderValue(e.key, e.value);
				});
				var nrBand = findEntry(cell, function(e) {
					return e._rat === 'NR' && /^(?:band|nr-sa_band|nr-nsa_band|nr5g band|freq band indicator)$/i.test(String(e.key || '')) && !qmodem.isPlaceholderValue(e.key, e.value);
				});
				var anyBand = findEntry(cell, function(e) {
					return /^(?:band|nr-sa_band|nr-nsa_band|lte_band|freq band indicator|nr5g band|lte band)$/i.test(String(e.key || '')) && !qmodem.isPlaceholderValue(e.key, e.value);
				});
				var nrBw = findEntry(cell, function(e) {
					return e._rat === 'NR' && /^(?:dl bandwidth|bandwidth|nr-sa_dl|nr-nsa_dl|nr5g bw)$/i.test(String(e.key || '')) && formatBandwidthDisplay(e.value) !== '';
				});
				var anyBw = findEntry(cell, function(e) {
					return /^(?:dl bandwidth|bandwidth|nr-sa_dl|nr-nsa_dl|lte_dl|nr5g bw|lte bw)$/i.test(String(e.key || '')) && formatBandwidthDisplay(e.value) !== '';
				});

				var carrierParts = [];
				if (ispEntry) carrierParts.push(qmodem.formatPlmn(ispEntry.value));
				if (netTypeNorm) carrierParts.push(netTypeNorm);
				if (lteBand && nrBand && lteBand !== nrBand)
					carrierParts.push(formatBandDisplay(lteBand.value, 'LTE') + ' + ' + formatBandDisplay(nrBand.value, 'NR'));
				else if (nrBand)
					carrierParts.push(formatBandDisplay(nrBand.value, 'NR'));
				else if (anyBand)
					carrierParts.push(formatBandDisplay(anyBand.value, anyBand._rat));
				var chosenBw = nrBw || anyBw;
				if (chosenBw) {
					var bwText = formatBandwidthDisplay(chosenBw.value);
					if (bwText) carrierParts.push(bwText);
				}
				if (carrierParts.length > 0)
					rows.push([ _('Carrier / Network'), carrierParts.join(' · ') ]);

				// Row 2: APN / PDP
				var apnEntry = findEntry(net, function(e) { return e.key === 'Active APN' && !qmodem.isPlaceholderValue(e.key, e.value); }) ||
					findEntry(net, function(e) { return e.key === 'APN' && !qmodem.isPlaceholderValue(e.key, e.value); });
				var pdpEntry = findEntry(net, function(e) { return e.key === 'PDP Context' && !qmodem.isPlaceholderValue(e.key, e.value); });
				var apnParts = [];
				if (apnEntry) apnParts.push(String(apnEntry.value).trim());
				if (pdpEntry) apnParts.push(String(pdpEntry.value).trim());
				if (apnParts.length > 0)
					rows.push([ _('APN / PDP'), apnParts.join(' · ') ]);

				// Row 3: Signal (up to 3 adaptive bars)
				var s1 = findSignalBar(cell, ['RSRP', 'RSCP', 'RSSI', 'RXLEV']);
				var s2 = findSignalBar(cell, ['RSRQ', 'EC/IO', 'ECN0']);
				var s3Keys = ['SINR'];
				if (!s1 || String(s1.key || '').toUpperCase() !== 'RSSI') s3Keys.push('RSSI');
				if (!s1 || String(s1.key || '').toUpperCase() !== 'RXLEV') s3Keys.push('RXLEV');
				var s3 = findSignalBar(cell, s3Keys);
				var sigEntries = [s1, s2, s3].filter(Boolean);
				if (sigEntries.length > 0) {
					rows.push([
						_('Signal'),
						E('div', { 'class': 'qmodem-st-signal-grid' }, sigEntries.map(function(se) {
							var valText = String(se.value) + (se.unit ? ' ' + se.unit : '');
							return E('div', { 'class': 'qmodem-st-sig-item' }, [
								E('div', { 'class': 'qmodem-st-sig-top' }, [
									E('span', { 'class': 'qmodem-st-sig-label' }, [ se.key ]),
									E('span', { 'class': 'qmodem-st-sig-val' }, [ valText ])
								]),
								qmodem.renderMeter(se.value, se.min_value, se.max_value, se.key, se.unit)
							]);
						}))
					]);
				}

				// Row 4: Temperature (merged peak + badge + sensor breakdown)
				var thermal = buildThermal(base);
				if (thermal) {
					var tNodes = [];
					if (thermal.mainTemp) tNodes.push(E('strong', {}, [ thermal.mainTemp ]));
					if (thermal.statusLabel && thermal.isWarning) {
						tNodes.push(E('span', {
							'class': 'qmodem-badge qmodem-badge--warning'
						}, [ thermal.statusLabel ]));
					}
					if (thermal.sensorsClean) tNodes.push(E('span', { 'class': 'qmodem-muted' }, [ thermal.sensorsClean ]));
					if (tNodes.length === 0 && thermal.statusLabel)
						tNodes.push(E('span', { 'class': 'qmodem-muted' }, [ thermal.statusLabel ]));
					rows.push([ _('Temperature'), E('div', { 'class': 'qmodem-st-thermal' }, tNodes) ]);
				}

				// Row 5: Device (negotiated link speed, data protocol, and/or abnormal SIM status)
				var linkEntry = findEntry(base, function(e) { return e.key === 'Link Speed' && !qmodem.isPlaceholderValue(e.key, e.value); }) ||
					findEntry(base, function(e) { return e.key === 'USB Speed' && !qmodem.isPlaceholderValue(e.key, e.value); });
				var protoEntry = findEntry(base, function(e) { return e.key === 'Data Protocol' && !qmodem.isPlaceholderValue(e.key, e.value); });
				var simStatusEntry = findEntry(sim, function(e) { return e.key === 'SIM Status' && !qmodem.isPlaceholderValue(e.key, e.value); });
				var simRaw = simStatusEntry ? String(simStatusEntry.value).trim() : '';
				var devNodes = [];
				var devParts = [];
				if (linkEntry)
					devParts.push(translateStatusWord(linkEntry.value));
				if (protoEntry)
					devParts.push(String(protoEntry.value).trim());
				if (devParts.length > 0)
					devNodes.push(E('span', {}, [ devParts.join(' · ') ]));
				if (simRaw && simRaw.toLowerCase() !== 'ready') {
					devNodes.push(E('span', { 'class': 'qmodem-badge qmodem-badge--warning' }, [
						_('SIM Status') + ': ' + translateStatusWord(simRaw)
					]));
				}
				if (devNodes.length > 0)
					rows.push([ _('Device'), E('div', { 'class': 'qmodem-st-thermal' }, devNodes) ]);

				if (rows.length === 0) {
					table.appendChild(E('tr', { 'class': 'tr' }, [
						E('td', { 'class': 'td left', 'colspan': '2' }, [ _('No modem information available') ])
					]));
				} else {
					rows.forEach(function(r) {
						table.appendChild(E('tr', { 'class': 'tr' }, [
							E('td', { 'class': 'td left', 'width': '33%' }, [ r[0] ]),
							E('td', { 'class': 'td left' }, [ r[1] ])
						]));
					});
				}

				container.appendChild(table);
			}

			return container;
		} catch (e) {
			return E('div', { 'class': 'qmodem-notice qmodem-notice--warning' }, _('No modem information available'));
		}
	}
});
