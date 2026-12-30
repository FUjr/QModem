'use strict';
'require view';
'require ui';
'require dom';
'require qmodem.qmodem as qmodem';

qmodem.ensureStylesheet();

var SCS_LABELS = {
	'0': '15 kHz',
	'1': '30 kHz',
	'2': '60 kHz',
	'3': '120 kHz',
	'4': '240 kHz',
	'15': '15 kHz',
	'30': '30 kHz',
	'60': '60 kHz',
	'120': '120 kHz',
	'240': '240 kHz'
};

var SCS_CODE = {
	'0': '0', '15': '0',
	'1': '1', '30': '1',
	'2': '2', '60': '2',
	'3': '3', '120': '3',
	'4': '4', '240': '4'
};

function isLuhnValid(digits) {
	if (!/^[0-9]{15}$/.test(digits))
		return false;
	var sum = 0;
	for (var i = 0; i < 15; i++) {
		var d = digits.charCodeAt(i) - 48;
		if (i % 2 === 1) {
			d *= 2;
			if (d > 9) d -= 9;
		}
		sum += d;
	}
	return (sum % 10) === 0;
}

function normalizeCell(rat, raw) {
	raw = raw || {};
	var rsrp = (raw.rsrp !== undefined && raw.rsrp !== '') ? raw.rsrp : raw.ss_rsrp;
	var sinr = (raw.sinr !== undefined && raw.sinr !== '') ? raw.sinr : raw.ss_sinr;
	var arfcn = (raw.arfcn !== undefined && raw.arfcn !== '') ? raw.arfcn : raw.earfcn;
	var pci = (raw.pci !== undefined && raw.pci !== '') ? raw.pci : raw.bsic;
	var rssi = (raw.rssi !== undefined && raw.rssi !== '') ? raw.rssi : ((raw.rxlev !== undefined && raw.rxlev !== '') ? raw.rxlev : raw.rscp);
	var scsRaw = (raw.scs !== undefined && raw.scs !== null) ? String(raw.scs).trim() : '';
	var scsClean = scsRaw.toLowerCase().replace(/\s*khz$/, '');
	var scsText = SCS_LABELS[scsClean] || scsRaw;
	var extras = [];
	var mccStr = (raw.mcc !== undefined && raw.mcc !== null) ? String(raw.mcc).trim() : '';
	var mncStr = (raw.mnc !== undefined && raw.mnc !== null) ? String(raw.mnc).trim() : '';
	if (/^[0-9]$/.test(mncStr))
		mncStr = '0' + mncStr;
	if (mccStr && mncStr && mccStr !== '-' && mncStr !== '-') {
		extras.push(qmodem.formatPlmn(mccStr + mncStr));
	} else {
		if (mccStr && mccStr !== '-') extras.push('MCC: ' + mccStr);
		if (mncStr && mncStr !== '-') extras.push('MNC: ' + mncStr);
	}
	var NR_RB_TO_MHZ = {
		'0': { '25': 5, '52': 10, '79': 15, '106': 20, '133': 25, '160': 30, '216': 40, '242': 45, '270': 50 },
		'1': { '11': 5, '24': 10, '38': 15, '51': 20, '65': 25, '78': 30, '106': 40, '119': 45, '133': 50, '162': 60, '189': 70, '217': 80, '245': 90, '273': 100 },
		'2': { '11': 10, '18': 15, '24': 20, '31': 25, '38': 30, '51': 40, '58': 45, '65': 50, '79': 60, '93': 70, '107': 80, '121': 90, '135': 100 },
		'3': { '32': 50, '66': 100, '132': 200, '264': 400 }
	};
	['neighbourcell', 'tac', 'lac', 'cellid', 'bandwidth', 'ecno', 'srxlev'].forEach(function(k) {
		var v = raw[k];
		if (v !== undefined && v !== null && String(v).trim() !== '' && String(v).trim() !== '-') {
			var sv = String(v).trim();
			if (k === 'bandwidth' && rat === 'NR' && /^[0-9]+$/.test(sv)) {
				var scsIdx = SCS_CODE[scsClean];
				var mhz = (scsIdx !== undefined && NR_RB_TO_MHZ[scsIdx]) ? NR_RB_TO_MHZ[scsIdx][sv] : undefined;
				extras.push(mhz !== undefined ? ('BW: ' + mhz + ' MHz (' + sv + ' RB)') : ('BW: ' + sv + ' RB'));
			} else {
				extras.push(k.toUpperCase() + ': ' + sv);
			}
		}
	});
	var rsrpNum = parseFloat(rsrp);
	var rsrqNum = parseFloat(raw.rsrq);
	var sinrNum = parseFloat(sinr);
	var rssiNum = parseFloat(rssi);

	return {
		rat: rat,
		ratValue: rat === 'NR' ? '1' : '0',
		lockable: rat === 'NR' || rat === 'LTE',
		band: (raw.band !== undefined && raw.band !== null) ? String(raw.band).trim() : '',
		arfcn: (arfcn !== undefined && arfcn !== null) ? String(arfcn).trim() : '',
		pci: (pci !== undefined && pci !== null) ? String(pci).trim() : '',
		scs: scsClean,
		scsText: scsText,
		rsrp: (rsrp !== undefined && rsrp !== null) ? String(rsrp).trim() : '',
		rsrpNum: isNaN(rsrpNum) ? -999 : rsrpNum,
		rsrq: (raw.rsrq !== undefined && raw.rsrq !== null) ? String(raw.rsrq).trim() : '',
		rsrqNum: isNaN(rsrqNum) ? -999 : rsrqNum,
		sinr: (sinr !== undefined && sinr !== null) ? String(sinr).trim() : '',
		sinrNum: isNaN(sinrNum) ? -999 : sinrNum,
		rssi: (rssi !== undefined && rssi !== null) ? String(rssi).trim() : '',
		rssiNum: isNaN(rssiNum) ? -999 : rssiNum,
		extras: extras
	};
}

function parseLockStatusChips(status, bootHook) {
	var chips = [];
	status = status || {};
	if (status.Status === 'scan-only') {
		chips.push({ label: _('Read-only scan'), cls: 'qmodem-badge--neutral' });
	} else if (status.NR || status.LTE) {
		if (status.NR) {
			var nrLocked = String(status.NR).toLowerCase().indexOf('lock') !== -1 && String(status.NR).toLowerCase() !== 'unlock';
			var nrDetail = [];
			if (status.NR_Band) nrDetail.push('N' + String(status.NR_Band).replace(/^[Nn]/, ''));
			if (status.NR_Freq) nrDetail.push('ARFCN ' + status.NR_Freq);
			if (status.NR_PCI) nrDetail.push('PCI ' + status.NR_PCI);
			if (status.NR_SCS !== undefined && status.NR_SCS !== '') nrDetail.push(SCS_LABELS[String(status.NR_SCS)] || String(status.NR_SCS));
			chips.push({
				label: 'NR: ' + (nrLocked ? (_('Locked') + (nrDetail.length ? ' (' + nrDetail.join(', ') + ')' : '')) : _('Unlocked')),
				cls: nrLocked ? 'qmodem-badge--warning' : 'qmodem-badge--success'
			});
		}
		if (status.LTE) {
			var lteLocked = String(status.LTE).toLowerCase().indexOf('lock') !== -1 && String(status.LTE).toLowerCase() !== 'unlock';
			var lteDetail = [];
			if (status.LTE_Band) lteDetail.push('B' + String(status.LTE_Band).replace(/^[Bb]/, ''));
			if (status.LTE_Freq) lteDetail.push('ARFCN ' + status.LTE_Freq);
			if (status.LTE_PCI) lteDetail.push('PCI ' + status.LTE_PCI);
			chips.push({
				label: 'LTE: ' + (lteLocked ? (_('Locked') + (lteDetail.length ? ' (' + lteDetail.join(', ') + ')' : '')) : _('Unlocked')),
				cls: lteLocked ? 'qmodem-badge--warning' : 'qmodem-badge--success'
			});
		}
	} else if (status.Status) {
		var fbLocked = String(status.Status).toLowerCase() === 'lock';
		var fbParts = [];
		if (status.Rat) fbParts.push(status.Rat);
		if (status['NR BAND']) fbParts.push(status['NR BAND']);
		if (status.ARFCN) fbParts.push('ARFCN ' + status.ARFCN);
		if (status.PCI) fbParts.push('PCI ' + status.PCI);
		chips.push({
			label: (fbLocked ? _('Locked') : _('Unlocked')) + (fbLocked && fbParts.length ? ' (' + fbParts.join(', ') + ')' : ''),
			cls: fbLocked ? 'qmodem-badge--warning' : 'qmodem-badge--success'
		});
	} else if (status.lockcell_status) {
		var qLocked = String(status.lockcell_status).toLowerCase() !== 'unlock';
		var qParts = [];
		if (status.arfcn) qParts.push('ARFCN ' + status.arfcn);
		if (status.pci) qParts.push('PCI ' + status.pci);
		chips.push({
			label: status.lockcell_status + (qParts.length ? ' (' + qParts.join(', ') + ')' : ''),
			cls: qLocked ? 'qmodem-badge--warning' : 'qmodem-badge--success'
		});
	}

	if (bootHook && bootHook.enabled) {
		chips.push({
			label: _('Boot Hook') + ': ' + _('Enabled') + ' (' + (bootHook.delay || '15') + 's)',
			cls: 'qmodem-badge--info'
		});
	}
	return chips;
}

function isRowLocked(cell, status) {
	if (!status || !cell.pci || !cell.arfcn)
		return false;
	if (cell.rat === 'NR' && String(status.NR || '').toLowerCase() === 'locked') {
		return String(status.NR_PCI || '') === cell.pci && String(status.NR_Freq || '') === cell.arfcn;
	}
	if (cell.rat === 'LTE' && String(status.LTE || '').toLowerCase() === 'locked') {
		return String(status.LTE_PCI || '') === cell.pci && String(status.LTE_Freq || '') === cell.arfcn;
	}
	if (String(status.Status || '').toLowerCase() === 'lock' && String(status.Rat || '').toUpperCase() === cell.rat) {
		return String(status.PCI || '') === cell.pci && String(status.ARFCN || '') === cell.arfcn;
	}
	if (status.lockcell_status && String(status.lockcell_status).toLowerCase() !== 'unlock') {
		return String(status.pci || '') === cell.pci && String(status.arfcn || '') === cell.arfcn;
	}
	return false;
}

function extractServingCell(cellInfoRes) {
	var arr = (cellInfoRes && Array.isArray(cellInfoRes.modem_info)) ? cellInfoRes.modem_info : [];
	if (arr.length === 0)
		return null;
	var mode = '', band = '', arfcn = '', pci = '', scs = '', rsrp = '', rsrq = '', sinr = '';
	arr.forEach(function(e) {
		if (!e || qmodem.isPlaceholderValue(e.key, e.value)) return;
		var k = String(e.key || '');
		if (!mode && (k === 'network_mode' || k === 'System mode' || k === 'Network Mode')) mode = String(e.value);
		else if (!band && /^(?:Band|NR-SA_BAND|NR-NSA_BAND|LTE_BAND|Freq band indicator)$/i.test(k)) band = String(e.value);
		else if (!arfcn && /^(?:ARFCN|EARFCN|ARFCN\/EARFCN)$/i.test(k)) arfcn = String(e.value);
		else if (!pci && /^(?:Physical Cell ID|PCI)$/i.test(k)) pci = String(e.value);
		else if (!scs && /^SCS$/i.test(k)) scs = String(e.value);
		else if (!rsrp && /^RSRP$/i.test(k)) rsrp = String(e.value) + (e.unit ? ' ' + e.unit : '');
		else if (!rsrq && /^RSRQ$/i.test(k)) rsrq = String(e.value) + (e.unit ? ' ' + e.unit : '');
		else if (!sinr && /^SINR$/i.test(k)) sinr = String(e.value) + (e.unit ? ' ' + e.unit : '');
	});
	var modeText = mode ? qmodem.formatNetworkType(mode) : '';
	var modeUpper = (modeText + ' ' + mode).toUpperCase();
	var rat = '';
	if (modeUpper.indexOf('5G') !== -1 || modeUpper.indexOf('NR') !== -1) rat = 'NR';
	else if (modeUpper.indexOf('LTE') !== -1 || modeUpper.indexOf('4G') !== -1) rat = 'LTE';
	else if (modeUpper.indexOf('WCDMA') !== -1 || modeUpper.indexOf('UMTS') !== -1) rat = 'WCDMA';
	else if (modeUpper.indexOf('GSM') !== -1) rat = 'GSM';

	var bandClean = String(band || '').trim().replace(/^[NnBb]\s*/, '');
	var bandText = bandClean ? ((rat === 'NR' && /^[0-9]+$/.test(bandClean)) ? 'N' + bandClean : ((rat === 'LTE' && /^[0-9]+$/.test(bandClean)) ? 'B' + bandClean : String(band).trim())) : '';
	var scsClean = String(scs || '').trim().toLowerCase().replace(/\s*khz$/, '');
	var scsText = SCS_LABELS[scsClean] || String(scs || '').trim();
	var arfcnClean = String(arfcn || '').trim();
	var pciClean = String(pci || '').trim();

	var parts = [];
	if (modeText) parts.push(modeText);
	if (bandText) parts.push(bandText);
	if (arfcnClean) parts.push('ARFCN ' + arfcnClean);
	if (pciClean) parts.push('PCI ' + pciClean);
	if (rsrp) parts.push('RSRP ' + rsrp);
	if (rsrq) parts.push('RSRQ ' + rsrq);
	if (sinr) parts.push('SINR ' + sinr);
	if (!parts.length)
		return null;

	return {
		rat: rat,
		ratValue: rat === 'NR' ? '1' : '0',
		modeText: modeText,
		band: bandClean,
		bandText: bandText,
		arfcn: arfcnClean,
		pci: pciClean,
		scs: scsClean,
		scsClean: scsClean,
		scsText: scsText,
		rsrp: rsrp,
		rsrq: rsrq,
		sinr: sinr,
		summary: parts.join(' · '),
		lockable: (rat === 'NR' || rat === 'LTE') && /^[0-9]+$/.test(arfcnClean) && /^[0-9]+$/.test(pciClean)
	};
}

return view.extend({
	load: function() {
		return qmodem.getModemSections();
	},

	render: function(modems) {
		var enabledModems = (modems || []).filter(function(m) { return m.enabled && m.at_port; });
		if (enabledModems.length === 0) {
			return E('div', { 'class': 'cbi-map qmodem-view' }, [
				E('h2', { 'name': 'content' }, _('Advanced Configuration')),
				E('div', { 'class': 'qmodem-notice qmodem-notice--warning' }, _('No modem configured.'))
			]);
		}

		var container = E('div', { 'class': 'cbi-map qmodem-view' }, [
			E('h2', { 'name': 'content' }, _('Advanced Configuration'))
		]);

		var self = this;
		var requestSeq = 0;
		var tabContainer = E('div', { 'id': 'tab_container' });
		var topbar = qmodem.createModemTopbar(enabledModems, { selectId: 'modem_selector' });
		container.appendChild(topbar.bar);
		container.appendChild(tabContainer);

		var updateTabs = function() {
			var selectedId = topbar.select.value;
			var selectedModem = enabledModems.find(function(m) { return m.id === selectedId; });
			var seq = ++requestSeq;
			if (!selectedModem)
				return;

			dom.content(tabContainer, E('div', { 'class': 'spinning qmodem-tab-pane' }, _('Loading...')));

			Promise.all([
				qmodem.getDisabledFeatures(selectedModem.id),
				L.resolveDefault(qmodem.get5gLan(selectedModem.id), { supported: false })
			]).then(function(results) {
				if (seq !== requestSeq || topbar.select.value !== selectedModem.id)
					return;
				var disabledFeatures = (results[0] && results[0].disabled_features) || [];
				var has5gLan = !!(results[1] && results[1].supported === true);
				dom.content(tabContainer, self.createTabInterface(selectedModem, disabledFeatures, has5gLan));
			}).catch(function(e) {
				if (seq !== requestSeq || topbar.select.value !== selectedModem.id)
					return;
				dom.content(tabContainer, E('div', { 'class': 'qmodem-notice qmodem-notice--error' }, [
					E('p', {}, _('Error loading features: %s').format(e.message || String(e))),
					E('button', {
						'type': 'button',
						'class': 'btn cbi-button cbi-button-action',
						'click': updateTabs
					}, _('Retry'))
				]));
			});
		};

		topbar.select.addEventListener('change', updateTabs);
		updateTabs();

		return container;
	},

	createTabInterface: function(modem, disabledFeatures, has5gLan) {
		var self = this;
		var wrapper = E('div', {});

		var features = {
			'DialMode': { name: _('Dial Mode'), handler: function() { return self.createDialModeTab(modem); } },
			'RatPrefer': { name: _('Network Preference'), handler: function() { return self.createRatPreferTab(modem); } },
			'IMEI': { name: _('Set IMEI'), handler: function() { return self.createImeiTab(modem); } },
			'NeighborCell': { name: _('Neighbor Cell'), handler: function() { return self.createNeighborCellTab(modem); } },
			'LockBand': { name: _('Lock Band'), handler: function() { return self.createLockBandTab(modem); } },
			'RebootModem': { name: _('Reboot Modem'), handler: function() { return self.createRebootModemTab(modem); } }
		};
		if (has5gLan) {
			features['5GLAN'] = { name: _('5G LAN'), handler: function() { return self.create5gLanTab(modem); } };
		}

		var enabledFeatures = {};
		Object.keys(features).forEach(function(key) {
			if (!disabledFeatures.includes(key))
				enabledFeatures[key] = features[key];
		});

		if (Object.keys(enabledFeatures).length === 0) {
			return E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
				_('No features available for this modem.'));
		}

		var group = E('div', { 'data-section-id': 'qmodem_adv_' + modem.id });
		wrapper.appendChild(group);

		Object.keys(enabledFeatures).forEach(function(key) {
			var feature = enabledFeatures[key];
			var pane = E('div', {
				'class': 'cbi-tabcontainer qmodem-tab-pane',
				'data-tab': key,
				'data-tab-title': feature.name
			}, [ E('div', { 'class': 'spinning' }, _('Loading...')) ]);

			pane.addEventListener('cbi-tab-active', function() {
				if (pane.dataset.loaded)
					return;
				pane.dataset.loaded = 'true';
				dom.content(pane, feature.handler());
			});

			group.appendChild(pane);
		});

		ui.tabs.initTabGroup(group.childNodes);
		return wrapper;
	},

	createDialModeTab: function(modem) {
		var self = this;
		var container = E('div', {});
		container.appendChild(E('div', { 'class': 'cbi-tab-descr' },
			_('Configure the modem dial mode (QMI/MBIM/ECM/NCM, etc.). Changes require modem reboot to take effect.')));

		var currentModeValue = E('strong', {}, _('Loading...'));
		var modeSelectionField = E('div', { 'class': 'cbi-value-field' }, [
			E('div', { 'class': 'spinning' }, _('Loading available modes...'))
		]);
		var seqRef = { value: 0 };

		var submitButton = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'disabled': true,
			'click': function() {
				var checked = modeSelectionField.querySelector('input[type="radio"]:checked');
				if (!checked) {
					ui.addNotification(null, E('p', _('Please select a mode')), 'error');
					return;
				}
				var selectedMode = checked.value;
				qmodem.confirmModal(
					_('Confirm Dial Mode Change'),
					_('Switch dial mode to %s? A modem reboot is required for the change to take effect.').format(selectedMode.toUpperCase()),
					_('Apply'),
					'cbi-button-action'
				).then(function(confirmed) {
					if (!confirmed)
						return;
					submitButton.disabled = true;
					submitButton.textContent = _('Applying...');
					qmodem.setMode(modem.id, selectedMode).then(function(result) {
						var resObj = (result && result.result && typeof result.result === 'object') ? result.result : null;
						var verdict = qmodem.isAtResultSuccess(resObj);
						if (verdict.ok) {
							ui.addNotification(null, E('p', _('Mode set successfully. Please reboot the modem.')), 'success');
							return self.loadDialMode(modem, currentModeValue, modeSelectionField, submitButton, seqRef);
						}
						ui.addNotification(null, E('p', verdict.message || _('Failed to set mode')), verdict.unsupported ? 'warning' : 'error');
					}).catch(function(e) {
						ui.addNotification(null, E('p', _('Error: %s').format(e.message || String(e))), 'error');
					}).finally(function() {
						if (submitButton.isConnected !== false) {
							submitButton.disabled = false;
							submitButton.textContent = _('Apply');
						}
					});
				});
			}
		}, _('Apply'));

		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Current Mode')),
			E('div', { 'class': 'cbi-value-field' }, currentModeValue)
		]));
		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Select Mode')),
			modeSelectionField
		]));
		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, ''),
			E('div', { 'class': 'cbi-value-field' }, submitButton)
		]));

		self.loadDialMode(modem, currentModeValue, modeSelectionField, submitButton, seqRef);
		return container;
	},

	loadDialMode: function(modem, currentModeValue, modeSelectionField, submitButton, seqRef) {
		var self = this;
		var seq = ++seqRef.value;
		return qmodem.getMode(modem.id).then(function(result) {
			if (seq !== seqRef.value || currentModeValue.isConnected === false)
				return;
			if (!result || !result.mode) {
				currentModeValue.textContent = _('Error loading mode');
				dom.content(modeSelectionField, E('em', {}, _('Failed to load available modes')));
				return;
			}
			var modes = result.mode;
			var currentMode = null;
			var availableModes = Object.keys(modes);
			availableModes.forEach(function(mode) {
				if (modes[mode] === '1' || modes[mode] === 1)
					currentMode = mode;
			});

			currentModeValue.textContent = currentMode ? currentMode.toUpperCase() : _('Unknown');
			if (availableModes.length === 0) {
				dom.content(modeSelectionField, E('em', {}, _('No modes available')));
				return;
			}

			var radioContainer = E('div', { 'class': 'qmodem-field-stack' });
			availableModes.forEach(function(mode) {
				var rid = 'mode_' + modem.id + '_' + mode;
				radioContainer.appendChild(E('div', { 'class': 'qmodem-option-row' }, [
					E('input', {
						'type': 'radio',
						'name': 'mode_' + modem.id,
						'value': mode,
						'id': rid,
						'checked': mode === currentMode ? 'checked' : null
					}),
					E('label', { 'for': rid }, mode.toUpperCase())
				]));
			});
			dom.content(modeSelectionField, radioContainer);
			submitButton.disabled = false;
			submitButton.textContent = _('Apply');
		}).catch(function(e) {
			if (seq !== seqRef.value || currentModeValue.isConnected === false)
				return;
			currentModeValue.textContent = _('Error');
			dom.content(modeSelectionField, E('div', { 'class': 'qmodem-notice qmodem-notice--error' }, [
				E('p', {}, _('Error loading mode: %s').format(e.message || String(e))),
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button',
					'click': function() { self.loadDialMode(modem, currentModeValue, modeSelectionField, submitButton, seqRef); }
				}, _('Retry'))
			]));
		});
	},

	createRatPreferTab: function(modem) {
		var self = this;
		var container = E('div', {});
		container.appendChild(E('div', { 'class': 'cbi-tab-descr' },
			_('Configure network preference (5G/4G/3G priority). Changes may require modem restart.')));

		var currentPrefValue = E('strong', {}, _('Loading...'));
		var prefSelectionField = E('div', { 'class': 'cbi-value-field' }, [
			E('div', { 'class': 'spinning' }, _('Loading available networks...'))
		]);
		var submitButton = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'disabled': true,
			'click': function() {
				var selectedNetworks = [];
				prefSelectionField.querySelectorAll('input[type="checkbox"]:checked').forEach(function(cb) {
					selectedNetworks.push(cb.value);
				});
				if (selectedNetworks.length === 0) {
					ui.addNotification(null, E('p', _('Please select at least one network type')), 'error');
					return;
				}
				submitButton.disabled = true;
				submitButton.textContent = _('Applying...');

				qmodem.setNetworkPrefer(modem.id, selectedNetworks).then(function(result) {
					var resObj = (result && result.result && typeof result.result === 'object')
						? result.result
						: (result && typeof result.result === 'string' ? { result: result.result } : null);
					var verdict = qmodem.isAtResultSuccess(resObj, { allowEmpty: true });
					if (!verdict.ok)
						throw new Error(verdict.message || (resObj && (resObj.set_network_prefer || resObj.error || resObj.status)) || _('Failed to set network preference'));
					if (result) {
						ui.addNotification(null, E('p', [ _('Network preference set successfully') ]), 'success');
						// Refresh the preference display
						self.loadNetworkPrefer(modem, currentPrefValue, prefSelectionField, submitButton);
					} else {
						ui.addNotification(null, E('p', [ _('Failed to set network preference') ]), 'error');
						submitButton.disabled = false;
						submitButton.textContent = _('Apply');
					}
				}).catch(function(e) {
					ui.addNotification(null, E('p', [ _('Error: %s').format(e.message) ]), 'error');
					submitButton.disabled = false;
					submitButton.textContent = _('Apply');
				});
			}
		}, _('Apply'));

		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Current Preference')),
			E('div', { 'class': 'cbi-value-field' }, currentPrefValue)
		]));
		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Select Networks')),
			prefSelectionField
		]));
		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, ''),
			E('div', { 'class': 'cbi-value-field' }, submitButton)
		]));

		self.loadNetworkPrefer(modem, currentPrefValue, prefSelectionField, submitButton);
		return container;
	},

	loadNetworkPrefer: function(modem, currentPrefValue, prefSelectionField, submitButton) {
		var self = this;
		this._prefSeq = (this._prefSeq || 0) + 1;
		var seq = this._prefSeq;
		return qmodem.getNetworkPrefer(modem.id).then(function(result) {
			if (seq !== self._prefSeq || currentPrefValue.isConnected === false)
				return;
			if (!result || !result.network_prefer) {
				currentPrefValue.textContent = _('Error loading preference');
				dom.content(prefSelectionField, E('em', {}, _('Failed to load network preferences')));
				submitButton.disabled = false;
				submitButton.textContent = _('Apply');
				return;
			}
			var networkPrefer = result.network_prefer;
			var currentNetworks = [];
			var availableNetworks = Object.keys(networkPrefer);
			availableNetworks.forEach(function(network) {
				if (networkPrefer[network] === '1' || networkPrefer[network] === 1)
					currentNetworks.push(network);
			});

			var networkLabels = {
				'3G': _('3G'),
				'4G': _('4G (LTE)'),
				'5G': _('5G (NR)'),
				'5G_SA': _('5G SA'),
				'5G_NSA': _('5G NSA')
			};
			currentPrefValue.textContent = currentNetworks.length > 0
				? currentNetworks.map(function(n) { return networkLabels[n] || n; }).join(', ')
				: _('None');

			if (availableNetworks.length === 0) {
				dom.content(prefSelectionField, E('em', {}, _('No network types available')));
				return;
			}

			var checkboxContainer = E('div', { 'class': 'qmodem-field-stack' });
			availableNetworks.forEach(function(network) {
				var cid = 'network_' + modem.id + '_' + network;
				checkboxContainer.appendChild(E('div', { 'class': 'qmodem-option-row' }, [
					E('input', {
						'type': 'checkbox',
						'name': 'network_' + modem.id,
						'value': network,
						'id': cid,
						'checked': (networkPrefer[network] === '1' || networkPrefer[network] === 1) ? 'checked' : null
					}),
					E('label', { 'for': cid }, networkLabels[network] || network)
				]));
			});
			dom.content(prefSelectionField, checkboxContainer);
			submitButton.disabled = false;
			submitButton.textContent = _('Apply');
		}).catch(function(e) {
			if (seq !== self._prefSeq || currentPrefValue.isConnected === false)
				return;
			currentPrefValue.textContent = _('Error');
			submitButton.disabled = false;
			submitButton.textContent = _('Apply');
			dom.content(prefSelectionField, E('div', { 'class': 'qmodem-notice qmodem-notice--error' }, [
				E('p', {}, _('Error loading network preference: %s').format(e.message || String(e))),
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button',
					'click': function() { self.loadNetworkPrefer(modem, currentPrefValue, prefSelectionField, submitButton); }
				}, _('Retry'))
			]));
		});
	},

	createImeiTab: function(modem) {
		var self = this;
		var container = E('div', {});
		container.appendChild(E('div', { 'class': 'cbi-tab-descr' },
			_('View and modify the modem IMEI number. IMEI must be 15 digits. Changes require modem reboot to take effect.')));

		var seqRef = { value: 0 };
		var currentImeiValue = E('strong', { 'class': 'qmodem-mono' }, _('Loading...'));
		var luhnHint = E('div', { 'class': 'cbi-value-description' }, _('Enter exactly 15 digits'));
		var imeiInput = E('input', {
			'type': 'text',
			'inputmode': 'numeric',
			'class': 'cbi-input-text qmodem-input-mono',
			'id': 'imei_input_' + modem.id,
			'placeholder': '123456789012345',
			'maxlength': '15'
		});

		var submitButton = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'disabled': true,
			'click': function() {
				var newImei = imeiInput.value.trim();
				if (!/^[0-9]{15}$/.test(newImei)) {
					ui.addNotification(null, E('p', _('IMEI must be exactly 15 digits')), 'error');
					return;
				}
				var warnMsg = isLuhnValid(newImei)
					? _('Are you sure you want to change the IMEI to %s? This requires modem reboot.').format(newImei)
					: _('IMEI %s fails the Luhn check-digit verification. Are you sure you want to proceed?').format(newImei);
				qmodem.confirmModal(_('Confirm IMEI Change'), warnMsg, _('Apply'), 'cbi-button-action').then(function(confirmed) {
					if (!confirmed)
						return;
					submitButton.disabled = true;
					submitButton.textContent = _('Setting...');
					qmodem.setImei(modem.id, newImei).then(function(result) {
						var resObj = (result && result.result && typeof result.result === 'object') ? result.result : null;
						var verdict = qmodem.isAtResultSuccess(resObj);
						if (verdict.ok) {
							ui.addNotification(null, E('p', [ _('IMEI set successfully. Please reboot the modem for changes to take effect.') ]), 'success');
							return self.loadImei(modem, currentImeiValue, imeiInput, submitButton, seqRef);
						}
						ui.addNotification(null, E('p', [ verdict.message || _('Failed to set IMEI') ]), 'error');
					}).catch(function(e) {
						ui.addNotification(null, E('p', [ _('Error: %s').format(e.message || String(e)) ]), 'error');
					}).finally(function() {
						if (submitButton.isConnected !== false) {
							submitButton.disabled = false;
							submitButton.textContent = _('Apply');
						}
					});
				});
			}
		}, _('Apply'));

		imeiInput.addEventListener('input', function() {
			this.value = this.value.replace(/[^0-9]/g, '');
			if (this.value.length === 15) {
				this.classList.remove('cbi-input-invalid');
				submitButton.disabled = false;
				luhnHint.textContent = isLuhnValid(this.value)
					? _('Valid 15-digit IMEI (Luhn check passed).')
					: _('15 digits entered (Luhn check digit mismatch — please double-check).');
			} else {
				this.classList.add('cbi-input-invalid');
				submitButton.disabled = true;
				luhnHint.textContent = _('Enter exactly 15 digits');
			}
		});

		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Current IMEI')),
			E('div', { 'class': 'cbi-value-field' }, currentImeiValue)
		]));
		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title', 'for': imeiInput.id }, _('New IMEI')),
			E('div', { 'class': 'cbi-value-field' }, [imeiInput, luhnHint])
		]));
		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, ''),
			E('div', { 'class': 'cbi-value-field' }, [
				submitButton,
				E('div', { 'class': 'qmodem-notice qmodem-notice--warning' }, [
					E('strong', {}, _('Warning:')), ' ',
					_('Changing IMEI may be illegal in some countries. Use at your own risk.')
				])
			])
		]));

		self.loadImei(modem, currentImeiValue, imeiInput, submitButton, seqRef);
		return container;
	},

	loadImei: function(modem, currentImeiValue, imeiInput, submitButton, seqRef) {
		var seq = ++seqRef.value;
		return qmodem.getImei(modem.id).then(function(result) {
			if (seq !== seqRef.value || currentImeiValue.isConnected === false)
				return;
			if (!result || !result.imei) {
				currentImeiValue.textContent = _('Error loading IMEI');
				return;
			}
			currentImeiValue.textContent = result.imei || _('Not available');
			if (result.imei && result.imei.length === 15) {
				imeiInput.value = result.imei;
				imeiInput.dispatchEvent(new Event('input'));
			}
		}).catch(function(e) {
			if (seq !== seqRef.value || currentImeiValue.isConnected === false)
				return;
			currentImeiValue.textContent = _('Error');
			ui.addNotification(null, E('p', _('Error loading IMEI: %s').format(e.message || String(e))), 'error');
		});
	},

	createNeighborCellTab: function(modem) {
		var self = this;
		var container = E('div', {});
		container.appendChild(E('div', { 'class': 'cbi-tab-descr' },
			_('Scan neighboring cell towers and lock modem to a specific cell. Results are sorted by signal strength (RSRP) by default.')));

		var scanSeqRef = { value: 0 };
		var state = {
			cells: [],
			servingCell: null,
			cellSource: 'neighbor',
			qscanSupported: true,
			qscanMeta: null,
			qscanModeUserSet: false,
			qscanTimer: null,
			qscanElapsedTimer: null,
			lockcellStatus: {},
			bootHook: {},
			canLock: false,
			ratFilter: 'ALL',
			search: '',
			sortKey: 'rsrp',
			sortDir: 'desc'
		};

		var servingBar = E('div', { 'class': 'qmodem-adv-serving', 'style': 'display:none;' });
		var statusStrip = E('div', { 'class': 'qmodem-adv-status-strip' }, [
			E('span', { 'class': 'qmodem-badge qmodem-badge--neutral' }, _('Loading...'))
		]);
		var readOnlyNotice = E('div', { 'class': 'qmodem-notice qmodem-notice--info', 'style': 'display:none;' },
			_('Read-only neighbor cell scan only (cell lock is not supported on this modem).'));

		var scanButton = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'click': function() { runScan(); }
		}, _('Scan Neighbor Cells'));

		var qscanModeSelect = E('select', {
			'class': 'cbi-input-select',
			'id': 'qscan_mode_' + modem.id,
			'aria-label': _('Scan Mode'),
			'change': function() { state.qscanModeUserSet = true; }
		}, [
			E('option', { 'value': 'nr' }, _('NR5G (AT+QSCAN=2)')),
			E('option', { 'value': 'lte' }, _('LTE (AT+QSCAN=1)')),
			E('option', { 'value': 'all', 'selected': 'selected' }, _('All RATs (AT+QSCAN=3)'))
		]);

		var qscanButton = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-neutral',
			'click': function() { runFullQscan(); }
		}, _('Full Cell Scan (QSCAN)'));

		var filterHost = E('div', { 'class': 'qmodem-adv-filters' });
		var searchInput = E('input', {
			'type': 'text',
			'class': 'cbi-input-text qmodem-adv-search',
			'placeholder': _('Filter PCI / ARFCN / Band')
		});
		searchInput.addEventListener('input', function() {
			state.search = this.value.trim().toLowerCase();
			renderTable();
		});

		var toolbar = E('div', { 'class': 'qmodem-adv-toolbar' }, [
			E('div', { 'class': 'qmodem-btn-group' }, [scanButton, qscanModeSelect, qscanButton, filterHost]),
			searchInput
		]);
		var neighborList = E('div', {});

		// Lock cell settings panel
		var settingsSection = E('div', { 'class': 'qmodem-adv-settings-box', 'style': 'display:none;' });
		settingsSection.appendChild(E('h4', { 'class': 'qmodem-tab-heading', 'style': 'margin-top:0;' }, _('Lock Cell Settings')));
		settingsSection.appendChild(E('div', { 'class': 'cbi-value-description' },
			_('Configure cell lock parameters manually or use "Fill" / "Lock" on a scanned row.')));

		var bandRow = E('div', { 'class': 'cbi-value', 'style': 'display:none;' });
		var scsRow = E('div', { 'class': 'cbi-value', 'style': 'display:none;' });
		var ratSelect = E('select', {
			'class': 'cbi-input-select',
			'id': 'rat_select_' + modem.id,
			'change': function() {
				var isNR = this.value === '1';
				bandRow.style.display = isNR ? '' : 'none';
				scsRow.style.display = isNR ? '' : 'none';
			}
		}, [
			E('option', { 'value': '0' }, 'LTE'),
			E('option', { 'value': '1' }, 'NR')
		]);
		var pciInput = E('input', { 'type': 'text', 'inputmode': 'numeric', 'class': 'cbi-input-text qmodem-input-mono', 'id': 'pci_input_' + modem.id, 'placeholder': _('Physical Cell ID') });
		var arfcnInput = E('input', { 'type': 'text', 'inputmode': 'numeric', 'class': 'cbi-input-text qmodem-input-mono', 'id': 'arfcn_input_' + modem.id, 'placeholder': _('Absolute Radio Frequency Channel Number') });
		var bandInput = E('input', { 'type': 'text', 'class': 'cbi-input-text qmodem-input-mono', 'id': 'band_input_' + modem.id, 'placeholder': 'N41 / 41' });
		var scsSelect = E('select', { 'class': 'cbi-input-select', 'id': 'scs_select_' + modem.id }, [
			E('option', { 'value': '0' }, '15 kHz'),
			E('option', { 'value': '1' }, '30 kHz'),
			E('option', { 'value': '2' }, '60 kHz'),
			E('option', { 'value': '3' }, '120 kHz'),
			E('option', { 'value': '4' }, '240 kHz')
		]);
		var bootHookCheckbox = E('input', { 'type': 'checkbox', 'id': 'boot_hook_lockcell_' + modem.id });

		[pciInput, arfcnInput].forEach(function(inp) {
			inp.addEventListener('input', function() {
				var v = this.value.trim();
				if (v === '' || /^[0-9]+$/.test(v))
					this.classList.remove('cbi-input-invalid');
				else
					this.classList.add('cbi-input-invalid');
			});
		});

		bandRow.appendChild(E('label', { 'class': 'cbi-value-title', 'for': bandInput.id }, _('Band')));
		bandRow.appendChild(E('div', { 'class': 'cbi-value-field' }, [
			bandInput,
			E('div', { 'class': 'cbi-value-description' }, _('Required for NR unless backend can unambiguously infer it from ARFCN.'))
		]));
		scsRow.appendChild(E('label', { 'class': 'cbi-value-title', 'for': scsSelect.id }, _('SCS')));
		scsRow.appendChild(E('div', { 'class': 'cbi-value-field' }, scsSelect));

		function applyLockConfig(config, triggerBtn, defaultLabel) {
			var handedToScan = false;
			triggerBtn.disabled = true;
			triggerBtn.textContent = _('Applying...');
			return qmodem.setNeighborCell(modem.id, config).then(function(result) {
				var resObj = (result && result.result && typeof result.result === 'object') ? result.result : null;
				var verdict = qmodem.isAtResultSuccess(resObj);
				if (verdict.ok) {
					ui.addNotification(null, E('p', [ _('Lock cell configuration applied successfully') ]), 'success');
					handedToScan = (triggerBtn === scanButton);
					return runScan();
				} else {
					ui.addNotification(null, E('p', [ verdict.message || _('Failed to apply lock cell configuration') ]), verdict.unsupported ? 'warning' : 'error');
				}
			}).catch(function(e) {
				ui.addNotification(null, E('p', [ _('Error: %s').format(e.message || String(e)) ]), 'error');
			}).finally(function() {
				if (!handedToScan && triggerBtn.isConnected !== false) {
					triggerBtn.disabled = false;
					triggerBtn.textContent = defaultLabel;
				}
			});
		}

		var unlockButton = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-reset',
			'click': function() {
				qmodem.confirmModal(
					_('Unlock Cell'),
					_('Clear active cell locks on both NR and LTE?'),
					_('Unlock Cell'),
					'cbi-button-reset'
				).then(function(confirmed) {
					if (!confirmed)
						return;
					unlockButton.disabled = true;
					unlockButton.textContent = _('Unlocking...');
					qmodem.setNeighborCell(modem.id, {
						rat: '0', pci: '', arfcn: '', band: '', scs: '', en_boot_hook: '0'
					}).then(function(result) {
						var resObj = (result && result.result && typeof result.result === 'object') ? result.result : null;
						var verdict = qmodem.isAtResultSuccess(resObj, { multiRatUnlock: true });
						if (verdict.ok) {
							ui.addNotification(null, E('p', [ _('Cell unlocked successfully') ]), 'success');
							return runScan();
						} else {
							ui.addNotification(null, E('p', [ verdict.message || _('Failed to unlock cell') ]), verdict.unsupported ? 'warning' : 'error');
						}
					}).catch(function(e) {
						ui.addNotification(null, E('p', [ _('Error: %s').format(e.message || String(e)) ]), 'error');
					}).finally(function() {
						if (unlockButton.isConnected !== false) {
							unlockButton.disabled = false;
							unlockButton.textContent = _('Unlock Cell');
						}
					});
				});
			}
		}, _('Unlock Cell'));

		var submitButton = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'click': function() {
				var normBand = ratSelect.value === '1' ? bandInput.value.trim().replace(/^[NnBb]\s*/, '') : '';
				var config = {
					rat: ratSelect.value,
					pci: pciInput.value.trim(),
					arfcn: arfcnInput.value.trim(),
					band: normBand,
					scs: ratSelect.value === '1' ? scsSelect.value : '',
					en_boot_hook: bootHookCheckbox.checked ? '1' : '0'
				};
				if (!/^[0-9]+$/.test(config.pci) || !/^[0-9]+$/.test(config.arfcn)) {
					ui.addNotification(null, E('p', [ _('Numeric PCI and ARFCN are required') ]), 'error');
					return;
				}
				applyLockConfig(config, submitButton, _('Apply'));
			}
		}, _('Apply'));

		settingsSection.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title', 'for': ratSelect.id }, _('RAT')),
			E('div', { 'class': 'cbi-value-field' }, ratSelect)
		]));
		settingsSection.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title', 'for': pciInput.id }, _('PCI')),
			E('div', { 'class': 'cbi-value-field' }, pciInput)
		]));
		settingsSection.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title', 'for': arfcnInput.id }, _('ARFCN')),
			E('div', { 'class': 'cbi-value-field' }, arfcnInput)
		]));
		settingsSection.appendChild(bandRow);
		settingsSection.appendChild(scsRow);
		settingsSection.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title', 'for': bootHookCheckbox.id }, _('Boot Hook')),
			E('div', { 'class': 'cbi-value-field' }, [
				E('div', { 'class': 'qmodem-option-row' }, [
					bootHookCheckbox,
					E('label', { 'for': bootHookCheckbox.id }, _('Reapply lock cell command after modem initialization'))
				])
			])
		]));
		settingsSection.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, ''),
			E('div', { 'class': 'cbi-value-field qmodem-btn-group' }, [unlockButton, submitButton])
		]));

		function fillForm(cell, shouldScroll) {
			ratSelect.value = cell.ratValue;
			pciInput.value = cell.pci;
			arfcnInput.value = cell.arfcn;
			bandInput.value = cell.band;
			if (SCS_CODE[cell.scs] !== undefined)
				scsSelect.value = SCS_CODE[cell.scs];
			pciInput.classList.remove('cbi-input-invalid');
			arfcnInput.classList.remove('cbi-input-invalid');
			bandRow.style.display = cell.ratValue === '1' ? '' : 'none';
			scsRow.style.display = cell.ratValue === '1' ? '' : 'none';
			if (shouldScroll && settingsSection.scrollIntoView) {
				settingsSection.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
				settingsSection.classList.remove('qmodem-flash-highlight');
				void settingsSection.offsetWidth;
				settingsSection.classList.add('qmodem-flash-highlight');
				setTimeout(function() {
					if (settingsSection.isConnected !== false)
						settingsSection.classList.remove('qmodem-flash-highlight');
				}, 1600);
			}
			ui.addTimeLimitedNotification(null, E('p', _('Cell parameters copied to settings')), 3000, 'info');
		}

		function openQuickLockModal(cell) {
			var mBand = E('input', { 'type': 'text', 'class': 'cbi-input-text qmodem-input-mono', 'value': cell.band || '', 'placeholder': 'N41 / 41' });
			var mScs = E('select', { 'class': 'cbi-input-select' }, [
				E('option', { 'value': '0' }, '15 kHz'),
				E('option', { 'value': '1' }, '30 kHz'),
				E('option', { 'value': '2' }, '60 kHz'),
				E('option', { 'value': '3' }, '120 kHz'),
				E('option', { 'value': '4' }, '240 kHz')
			]);
			if (SCS_CODE[cell.scs] !== undefined)
				mScs.value = SCS_CODE[cell.scs];
			var mHook = E('input', { 'type': 'checkbox', 'id': 'quick_hook_' + modem.id, 'checked': bootHookCheckbox.checked ? 'checked' : null });

			var body = [
				E('p', {}, _('Confirm locking modem to %s cell PCI %s / ARFCN %s.').format(cell.rat, cell.pci, cell.arfcn))
			];
			if (cell.rat === 'NR') {
				body.push(E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Band')),
					E('div', { 'class': 'cbi-value-field' }, mBand)
				]));
				body.push(E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('SCS')),
					E('div', { 'class': 'cbi-value-field' }, mScs)
				]));
			}
			body.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title', 'for': mHook.id }, _('Boot Hook')),
				E('div', { 'class': 'cbi-value-field qmodem-option-row' }, [
					mHook,
					E('label', { 'for': mHook.id }, _('Reapply lock cell command after modem initialization'))
				])
			]));

			qmodem.confirmModal(_('Lock Cell'), body, _('Lock'), 'cbi-button-action').then(function(confirmed) {
				if (!confirmed)
					return;
				var normBand = cell.rat === 'NR' ? mBand.value.trim().replace(/^[NnBb]\s*/, '') : '';
				var cfg = {
					rat: cell.ratValue,
					pci: cell.pci,
					arfcn: cell.arfcn,
					band: normBand,
					scs: cell.rat === 'NR' ? mScs.value : '',
					en_boot_hook: mHook.checked ? '1' : '0'
				};
				applyLockConfig(cfg, scanButton, _('Scan Neighbor Cells'));
			});
		}

		function renderStatus() {
			var chips = parseLockStatusChips(state.lockcellStatus, state.bootHook);
			if (chips.length === 0) {
				dom.content(statusStrip, E('span', { 'class': 'qmodem-badge qmodem-badge--neutral' }, [ _('No status information available') ]));
				return;
			}
			dom.content(statusStrip, chips.map(function(ch) {
				return E('span', { 'class': 'qmodem-badge ' + ch.cls }, [ ch.label ]);
			}));
			if (state.bootHook && state.bootHook.enabled !== undefined)
				bootHookCheckbox.checked = !!state.bootHook.enabled;
		}

		function renderFilters() {
			var counts = { ALL: state.cells.length, NR: 0, LTE: 0, WCDMA: 0, GSM: 0 };
			state.cells.forEach(function(c) { counts[c.rat] = (counts[c.rat] || 0) + 1; });
			var defs = [{ id: 'ALL', label: _('All') + ' (' + counts.ALL + ')' }];
			['NR', 'LTE', 'WCDMA', 'GSM'].forEach(function(r) {
				if (counts[r] > 0)
					defs.push({ id: r, label: r + ' (' + counts[r] + ')' });
			});
			dom.content(filterHost, defs.map(function(d) {
				return E('button', {
					'type': 'button',
					'class': 'qmodem-adv-pill' + (state.ratFilter === d.id ? ' is-active' : ''),
					'click': function() {
						state.ratFilter = d.id;
						renderFilters();
						renderTable();
					}
				}, d.label);
			}));
		}

		function renderServingBar() {
			var serving = state.servingCell;
			if (!serving) {
				servingBar.style.display = 'none';
				return;
			}
			var children = [
				E('span', { 'class': 'qmodem-badge qmodem-badge--info' }, [ _('Serving Cell') ]),
				E('span', { 'class': 'qmodem-mono' }, [ serving.summary ])
			];
			if (state.canLock && serving.lockable && serving.arfcn && serving.pci) {
				children.push(E('div', { 'class': 'qmodem-adv-serving-actions' }, [
					E('button', {
						'type': 'button',
						'class': 'btn cbi-button',
						'click': function() { fillForm(serving, true); }
					}, [ _('Fill') ]),
					E('button', {
						'type': 'button',
						'class': 'btn cbi-button cbi-button-action',
						'click': function() { openQuickLockModal(serving); }
					}, [ _('Lock') ])
				]));
			}
			dom.content(servingBar, children);
			servingBar.style.display = '';
		}

		function renderTable() {
			var serving = state.servingCell;
			var filtered = state.cells.filter(function(c) {
				if (state.ratFilter !== 'ALL' && c.rat !== state.ratFilter)
					return false;
				if (state.search) {
					var hay = (c.rat + ' ' + c.band + ' ' + c.arfcn + ' ' + c.pci + ' ' + c.extras.join(' ')).toLowerCase();
					if (hay.indexOf(state.search) === -1)
						return false;
				}
				return true;
			});

			filtered.sort(function(a, b) {
				var k = state.sortKey;
				var av = (k === 'rsrp') ? a.rsrpNum : (k === 'rsrq' ? a.rsrqNum : (k === 'sinr' ? a.sinrNum : (k === 'pci' ? (parseInt(a.pci, 10) || 0) : (parseInt(a.arfcn, 10) || 0))));
				var bv = (k === 'rsrp') ? b.rsrpNum : (k === 'rsrq' ? b.rsrqNum : (k === 'sinr' ? b.sinrNum : (k === 'pci' ? (parseInt(b.pci, 10) || 0) : (parseInt(b.arfcn, 10) || 0))));
				return state.sortDir === 'asc' ? (av - bv) : (bv - av);
			});

			if (state.cells.length === 0) {
				var emptyChildren = [
					E('p', {}, [ _('No neighbor cells found. Make sure the modem has network signal. On 5G NR SA, AT+QENG="neighbourcell" may return empty; try Full Cell Scan (QSCAN) on Qualcomm modems.') ])
				];
				if (state.qscanSupported) {
					emptyChildren.push(E('div', { 'style': 'margin-top:0.5rem;' }, [
						E('button', {
							'type': 'button',
							'class': 'btn cbi-button cbi-button-action',
							'click': function() { runFullQscan(); }
						}, [ _('Run Full Cell Scan (QSCAN)') ])
					]));
				}
				dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--info' }, emptyChildren));
				return;
			}
			if (filtered.length === 0) {
				dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--info' },
					_('No neighbor cells match the current filter.')));
				return;
			}

			function makeSortTh(label, key) {
				var arrow = state.sortKey === key ? (state.sortDir === 'desc' ? ' ▼' : ' ▲') : '';
				return E('th', {
					'class': 'th is-sortable',
					'click': function() {
						if (state.sortKey === key)
							state.sortDir = state.sortDir === 'desc' ? 'asc' : 'desc';
						else {
							state.sortKey = key;
							state.sortDir = (key === 'pci' || key === 'arfcn') ? 'asc' : 'desc';
						}
						renderTable();
					}
				}, [ label + arrow ]);
			}

			var headerRow = E('tr', { 'class': 'tr' }, [
				E('th', { 'class': 'th' }, [ _('RAT') ]),
				E('th', { 'class': 'th' }, [ _('Band') ]),
				makeSortTh(_('ARFCN'), 'arfcn'),
				makeSortTh(_('PCI'), 'pci'),
				makeSortTh(_('RSRP'), 'rsrp'),
				makeSortTh(_('RSRQ'), 'rsrq'),
				makeSortTh(_('SINR'), 'sinr'),
				E('th', { 'class': 'th' }, [ _('Extra') ]),
				state.canLock ? E('th', { 'class': 'th' }, [ _('Action') ]) : ''
			]);

			var tbody = E('tbody', {});
			filtered.forEach(function(cell) {
				var isServing = Boolean(serving && cell.arfcn && cell.pci && cell.arfcn === serving.arfcn && cell.pci === serving.pci);
				var effectiveCell = cell;
				if (isServing && !cell.band && serving.band) {
					effectiveCell = Object.assign({}, cell, { band: serving.band });
				}
				var locked = isRowLocked(effectiveCell, state.lockcellStatus);
				var ratCls = effectiveCell.rat === 'NR' ? 'qmodem-badge--nr' : (effectiveCell.rat === 'LTE' ? 'qmodem-badge--lte' : (effectiveCell.rat === 'WCDMA' ? 'qmodem-badge--wcdma' : 'qmodem-badge--gsm'));
				var bandText = effectiveCell.band ? ((effectiveCell.rat === 'NR' && /^[0-9]+$/.test(effectiveCell.band)) ? 'N' + effectiveCell.band : ((effectiveCell.rat === 'LTE' && /^[0-9]+$/.test(effectiveCell.band)) ? 'B' + effectiveCell.band : effectiveCell.band)) : '—';
				if (effectiveCell.scsText && effectiveCell.rat === 'NR')
					bandText = bandText + ' · ' + effectiveCell.scsText;

				var rsrpNode = effectiveCell.rsrp !== '' ? E('div', { 'style': 'min-width:120px;' }, [
					E('div', { 'class': 'qmodem-mono' }, [ effectiveCell.rsrp + ' dBm' ]),
					qmodem.renderMeter(effectiveCell.rsrp, -140, -44, 'RSRP', 'dBm')
				]) : '—';
				var rsrqNode = effectiveCell.rsrq !== '' ? E('span', { 'class': 'qmodem-mono' }, [ effectiveCell.rsrq + ' dB' ]) : '—';
				var sinrNode = effectiveCell.sinr !== '' ? E('span', { 'class': 'qmodem-mono' }, [ effectiveCell.sinr + ' dB' ]) : (effectiveCell.rssi !== '' ? E('span', { 'class': 'qmodem-mono' }, [ 'RSSI ' + effectiveCell.rssi ]) : '—');
				var extraNode = effectiveCell.extras.length > 0 ? E('span', { 'class': 'qmodem-cell-meta' }, [ effectiveCell.extras.join(' · ') ]) : '—';

				var tds = [
					E('td', { 'class': 'td', 'data-title': _('RAT') }, [
						E('div', { 'class': 'qmodem-chip-list' }, [
							E('span', { 'class': 'qmodem-badge ' + ratCls }, [ effectiveCell.rat ]),
							isServing ? E('span', { 'class': 'qmodem-badge qmodem-badge--info' }, [ _('Serving') ]) : '',
							locked ? E('span', { 'class': 'qmodem-badge qmodem-badge--warning' }, [ _('Locked') ]) : ''
						])
					]),
					E('td', { 'class': 'td qmodem-mono', 'data-title': _('Band') }, [ bandText ]),
					E('td', { 'class': 'td qmodem-mono', 'data-title': _('ARFCN') }, [ effectiveCell.arfcn || '—' ]),
					E('td', { 'class': 'td qmodem-mono', 'data-title': _('PCI') }, [ effectiveCell.pci || '—' ]),
					E('td', { 'class': 'td', 'data-title': _('RSRP') }, [ rsrpNode ]),
					E('td', { 'class': 'td', 'data-title': _('RSRQ') }, [ rsrqNode ]),
					E('td', { 'class': 'td', 'data-title': _('SINR') }, [ sinrNode ]),
					E('td', { 'class': 'td', 'data-title': _('Extra') }, [ extraNode ])
				];

				if (state.canLock) {
					tds.push(E('td', { 'class': 'td', 'data-title': _('Action') }, effectiveCell.lockable ? E('div', { 'class': 'qmodem-actions-inline' }, [
						E('button', {
							'type': 'button',
							'class': 'btn cbi-button',
							'click': function() { fillForm(effectiveCell, true); }
						}, [ _('Fill') ]),
						E('button', {
							'type': 'button',
							'class': 'btn cbi-button cbi-button-action',
							'click': function() { openQuickLockModal(effectiveCell); }
						}, [ _('Lock') ])
					]) : '—'));
				}

				tbody.appendChild(E('tr', {
					'class': 'tr' + (locked ? ' qmodem-row-locked' : '')
				}, tds));
			});

			var listNodes = [];
			if (state.cellSource === 'qscan_cached') {
				var cacheDetails = [];
				if (state.qscanMeta && state.qscanMeta.mode)
					cacheDetails.push(qscanModeLabel(state.qscanMeta.mode));
				var metaTs = state.qscanMeta && Number(state.qscanMeta.updated_at || state.qscanMeta.started_at || 0);
				if (metaTs > 0)
					cacheDetails.push(new Date(metaTs * 1000).toLocaleTimeString());
				var cacheMsg = cacheDetails.length > 0
					? _('AT+QENG returned no neighbor cells; showing cached QSCAN results (%s).').format(cacheDetails.join(', '))
					: _('AT+QENG returned no neighbor cells; showing cached QSCAN results.');
				listNodes.push(E('div', { 'class': 'qmodem-notice qmodem-notice--info', 'style': 'display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:0.5rem;' }, [
					E('span', {}, [ cacheMsg ]),
					E('button', {
						'type': 'button',
						'class': 'btn cbi-button',
						'click': function() { runFullQscan(); }
					}, [ _('Refresh QSCAN') ])
				]));
			}
			listNodes.push(E('div', { 'class': 'qmodem-table-wrap' }, [
				E('table', { 'class': 'table qmodem-table' }, [
					E('thead', {}, headerRow),
					tbody
				])
			]));
			dom.content(neighborList, listNodes);
		}

		function qscanTimeoutSec(mode) {
			return mode === 'all' ? 420 : 240;
		}

		function qscanModeLabel(mode) {
			if (mode === 'nr') return _('NR5G (AT+QSCAN=2)');
			if (mode === 'lte') return _('LTE (AT+QSCAN=1)');
			return _('All RATs (AT+QSCAN=3)');
		}

		function stopQscanTimers() {
			if (state.qscanTimer !== null) {
				window.clearTimeout(state.qscanTimer);
				state.qscanTimer = null;
			}
			if (state.qscanElapsedTimer !== null) {
				window.clearInterval(state.qscanElapsedTimer);
				state.qscanElapsedTimer = null;
			}
		}

		function mapQscanCells(list) {
			return list.map(function(c) {
				var rat = String(c.rat || 'LTE').toUpperCase();
				if (rat.indexOf('NR') !== -1) rat = 'NR';
				else if (rat.indexOf('LTE') !== -1) rat = 'LTE';
				else if (rat.indexOf('WCDMA') !== -1) rat = 'WCDMA';
				return normalizeCell(rat, c);
			});
		}

		function monoNowMs() {
			return (typeof performance !== 'undefined' && performance && typeof performance.now === 'function')
				? performance.now()
				: Date.now();
		}

		function extractQscanElapsedSec(obj, fallbackSec) {
			if (obj && typeof obj === 'object') {
				if (obj.elapsed_s !== undefined && obj.elapsed_s !== null && obj.elapsed_s !== '') {
					var e = Number(obj.elapsed_s);
					if (isFinite(e) && e >= 0)
						return e;
				}
				var st = Number(obj.server_time);
				var sa = Number(obj.started_at);
				if (isFinite(st) && isFinite(sa) && st > 0 && sa > 0 && st >= sa)
					return st - sa;
			}
			var fb = Number(fallbackSec);
			return (isFinite(fb) && fb >= 0) ? fb : 0;
		}

		function attachQscanPoller(seq, mode, initialElapsedSec, timeoutSec, expectedScanId) {
			stopQscanTimers();
			var effMode = (mode === 'nr' || mode === 'lte' || mode === 'all') ? mode : (qscanModeSelect.value || 'all');
			var effTimeout = (typeof timeoutSec === 'number' && timeoutSec > 0) ? timeoutSec : qscanTimeoutSec(effMode);
			var initSec = (typeof initialElapsedSec === 'number' && isFinite(initialElapsedSec) && initialElapsedSec >= 0) ? initialElapsedSec : 0;
			var localStartMs = monoNowMs() - initSec * 1000;
			var deadlineMs = localStartMs + (effTimeout + 25) * 1000;
			var expectedId = (typeof expectedScanId === 'string' && expectedScanId) ? expectedScanId : null;

			qscanButton.disabled = true;
			qscanButton.classList.add('spinning');
			qscanButton.textContent = _('QSCAN Running...');
			qscanModeSelect.disabled = true;

			var progressText = E('span', {}, [
				_('Cell scan in progress (%s, %ds / ~%ds)...').format(
					qscanModeLabel(effMode),
					Math.max(0, Math.floor((monoNowMs() - localStartMs) / 1000)),
					effTimeout
				)
			]);
			dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--info' }, [ progressText ]));

			state.qscanElapsedTimer = window.setInterval(function() {
				if (seq !== scanSeqRef.value || neighborList.isConnected === false) {
					stopQscanTimers();
					return;
				}
				progressText.textContent = _('Cell scan in progress (%s, %ds / ~%ds)...').format(
					qscanModeLabel(effMode),
					Math.max(0, Math.floor((monoNowMs() - localStartMs) / 1000)),
					effTimeout
				);
			}, 1000);

			function finish(noticeText, level) {
				stopQscanTimers();
				if (qscanButton.isConnected !== false) {
					qscanButton.disabled = false;
					qscanButton.classList.remove('spinning');
					qscanButton.textContent = _('Full Cell Scan (QSCAN)');
					qscanModeSelect.disabled = false;
				}
				if (noticeText && seq === scanSeqRef.value && neighborList.isConnected !== false) {
					dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--' + (level || 'info') }, [ noticeText ]));
				}
			}

			function pollOnce() {
				if (seq !== scanSeqRef.value || neighborList.isConnected === false)
					return finish(null);
				return qmodem.getCellScan(modem.id).then(function(res) {
					if (seq !== scanSeqRef.value || neighborList.isConnected === false)
						return finish(null);
					if (!res || typeof res !== 'object')
						return finish(_('Full cell scan failed.'), 'error');
					var st = res.status;
					var resId = (typeof res.scan_id === 'string' && res.scan_id) ? res.scan_id : null;
					if (st === 'unsupported') {
						state.qscanSupported = false;
						qscanButton.style.display = 'none';
						qscanModeSelect.style.display = 'none';
						return finish(_('Full cell scan (QSCAN) is not supported on this modem.'), 'warning');
					}
					if (!expectedId) {
						if (st === 'running' && resId)
							expectedId = resId;
						else if (st === 'done')
							return finish(_('Full cell scan task could not be verified. Please start a new scan.'), 'warning');
					}
					if (expectedId && resId !== expectedId)
						return finish(_('Full cell scan was superseded by another scan task.'), 'warning');
					if (st === 'idle')
						return finish(_('Full cell scan did not complete.'), 'warning');
					if (st === 'running') {
						if (res.mode && (res.mode === 'nr' || res.mode === 'lte' || res.mode === 'all'))
							effMode = res.mode;
						if (res.timeout_s && Number(res.timeout_s) > 0) {
							effTimeout = Number(res.timeout_s);
							deadlineMs = localStartMs + (effTimeout + 25) * 1000;
						}
						if (monoNowMs() >= deadlineMs)
							return finish(_('Full cell scan timed out.'), 'warning');
						state.qscanTimer = window.setTimeout(pollOnce, 3000);
						return;
					}
					if (st === 'timeout')
						return finish(_('Full cell scan timed out with no complete results. If many global bands are unlocked, narrow bands in Band Lock and try again.'), 'warning');
					if (st !== 'done')
						return finish(_('Full cell scan failed.'), 'error');
					var list = Array.isArray(res.cells) ? res.cells : [];
					if (list.length === 0)
						return finish(_('Full cell scan completed, but no cells were reported.'), 'info');
					state.cells = mapQscanCells(list);
					state.cellSource = 'qscan';
					state.qscanMeta = res;
					state.ratFilter = 'ALL';
					renderFilters();
					renderTable();
					return finish(null);
				}).catch(function(e) {
					return finish(_('Error polling full cell scan: %s').format(e.message || String(e)), 'error');
				});
			}

			state.qscanTimer = window.setTimeout(pollOnce, 2500);
		}

		function runFullQscan() {
			return qmodem.confirmModal(
				_('Start Full Cell Scan (QSCAN)'),
				_('Full cell scan takes 2–7 minutes and occupies the modem AT port while running. Overview/status pages will display cached data until scanning completes. If all global bands are unlocked, scanning may time out; narrowing bands in Band Lock first makes QSCAN faster and more reliable.'),
				_('Start Scan'),
				'cbi-button-action'
			).then(function(confirmed) {
				if (!confirmed)
					return;
				stopQscanTimers();
				var seq = ++scanSeqRef.value;
				var mode = qscanModeSelect.value || 'all';
				var timeoutSec = qscanTimeoutSec(mode);
				qscanButton.disabled = true;
				qscanButton.classList.add('spinning');
				qscanButton.textContent = _('QSCAN Running...');
				qscanModeSelect.disabled = true;
				dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--info' },
					[ _('Starting cell scan (%s, up to %ds)...').format(qscanModeLabel(mode), timeoutSec) ]));

				return qmodem.startCellScan(modem.id, mode).then(function(startRes) {
					if (seq !== scanSeqRef.value || neighborList.isConnected === false) {
						stopQscanTimers();
						return;
					}
					var inner = (startRes && typeof startRes === 'object' && startRes.result && typeof startRes.result === 'object')
						? startRes.result
						: startRes;
					if (inner && typeof inner === 'object' && inner.status === 'unsupported') {
						state.qscanSupported = false;
						qscanButton.style.display = 'none';
						qscanModeSelect.style.display = 'none';
						qscanButton.disabled = false;
						qscanButton.classList.remove('spinning');
						qscanButton.textContent = _('Full Cell Scan (QSCAN)');
						qscanModeSelect.disabled = false;
						dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
							[ _('Full cell scan (QSCAN) is not supported on this modem.') ]));
						return;
					}
					var srvScanId = (inner && typeof inner === 'object' && typeof inner.scan_id === 'string' && inner.scan_id) ? inner.scan_id : null;
					if (!inner || typeof inner !== 'object' || inner.status !== 'running' || !srvScanId) {
						qscanButton.disabled = false;
						qscanButton.classList.remove('spinning');
						qscanButton.textContent = _('Full Cell Scan (QSCAN)');
						qscanModeSelect.disabled = false;
						var errMsg = (inner && typeof inner === 'object' && (inner.error || inner.message))
							? String(inner.error || inner.message)
							: (inner && typeof inner === 'object' && inner.status === 'running' && !srvScanId)
								? _('missing scan task ID')
								: (inner && typeof inner === 'object' && inner.status)
									? String(inner.status)
									: _('unexpected response');
						dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
							[ _('Failed to start full cell scan: %s').format(errMsg) ]));
						return;
					}
					var srvMode = inner.mode || mode;
					var srvTimeout = (Number(inner.timeout_s) > 0) ? Number(inner.timeout_s) : qscanTimeoutSec(srvMode);
					var initElapsed = extractQscanElapsedSec(inner, 0);
					attachQscanPoller(seq, srvMode, initElapsed, srvTimeout, srvScanId);
				}).catch(function(e) {
					stopQscanTimers();
					if (qscanButton.isConnected !== false) {
						qscanButton.disabled = false;
						qscanButton.classList.remove('spinning');
						qscanButton.textContent = _('Full Cell Scan (QSCAN)');
						qscanModeSelect.disabled = false;
					}
					if (seq === scanSeqRef.value && neighborList.isConnected !== false) {
						dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
							[ _('Failed to start full cell scan: %s').format(e.message || String(e)) ]));
					}
				});
			});
		}

		function runScan() {
			stopQscanTimers();
			var seq = ++scanSeqRef.value;
			var scanInProgress = false;
			scanButton.disabled = true;
			scanButton.classList.add('spinning');
			scanButton.textContent = _('Scanning...');
			dom.content(neighborList, E('div', { 'class': 'spinning' }, [ _('Scanning neighbor cells...') ]));

			// Check QSCAN status FIRST so we never contend with an active AT+QSCAN session.
			return L.resolveDefault(qmodem.getCellScan(modem.id), null).then(function(preScan) {
				if (seq !== scanSeqRef.value || neighborList.isConnected === false)
					return null;
				if (preScan && preScan.status === 'unsupported') {
					state.qscanSupported = false;
					qscanButton.style.display = 'none';
					qscanModeSelect.style.display = 'none';
				} else if (preScan && preScan.status === 'running') {
					scanInProgress = true;
					var srvMode = preScan.mode || qscanModeSelect.value || 'all';
					var srvTimeout = Number(preScan.timeout_s) > 0 ? Number(preScan.timeout_s) : qscanTimeoutSec(srvMode);
					var initElapsed = extractQscanElapsedSec(preScan, 0);
					var srvScanId = (typeof preScan.scan_id === 'string' && preScan.scan_id) ? preScan.scan_id : null;
					attachQscanPoller(seq, srvMode, initElapsed, srvTimeout, srvScanId);
					return null;
				}
				return qmodem.getNeighborCell(modem.id);
			}).then(function(result) {
				if (scanInProgress || result === null || seq !== scanSeqRef.value || neighborList.isConnected === false)
					return;
				if (!result || !result.neighborcell || typeof result.neighborcell !== 'object') {
					dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
						[ _('No result returned from neighbor cell scan') ]));
					return;
				}
				var nc = result.neighborcell;
				if (nc.scan_in_progress === true) {
					scanInProgress = true;
					attachQscanPoller(seq, qscanModeSelect.value || 'all', 0, qscanTimeoutSec(qscanModeSelect.value || 'all'), null);
					return;
				}
				state.lockcellStatus = nc.lockcell_status || {};
				state.bootHook = nc.lockcell_boot_hook || {};
				var feat = nc.Feature;
				state.canLock = !(feat && typeof feat === 'object' && !feat['Lock PCI']);
				if (state.lockcellStatus && state.lockcellStatus.Status === 'scan-only')
					state.canLock = false;

				settingsSection.style.display = state.canLock ? '' : 'none';
				readOnlyNotice.style.display = state.canLock ? 'none' : '';

				var cells = [];
				['NR', 'LTE', 'WCDMA', 'GSM'].forEach(function(r) {
					if (Array.isArray(nc[r])) {
						nc[r].forEach(function(c) { cells.push(normalizeCell(r, c)); });
					}
				});
				state.cells = cells;
				state.cellSource = 'neighbor';
				if (state.ratFilter !== 'ALL' && !cells.some(function(c) { return c.rat === state.ratFilter; }))
					state.ratFilter = 'ALL';

				renderStatus();
				renderFilters();
				renderTable();
			}).catch(function(e) {
				if (seq !== scanSeqRef.value || neighborList.isConnected === false)
					return;
				dom.content(neighborList, E('div', { 'class': 'qmodem-notice qmodem-notice--error' }, [
					E('p', {}, [ _('Error scanning neighbor cells: %s').format(e.message || String(e)) ]),
					E('button', { 'type': 'button', 'class': 'btn cbi-button', 'click': runScan }, [ _('Retry') ])
				]));
			}).finally(function() {
				if (seq === scanSeqRef.value && scanButton.isConnected !== false) {
					scanButton.disabled = false;
					scanButton.classList.remove('spinning');
					scanButton.textContent = _('Scan Neighbor Cells');
				}
				// Sequential non-blocking serving cell summary & cached QSCAN check (skip while QSCAN owns AT port)
				if (!scanInProgress && seq === scanSeqRef.value && servingBar.isConnected !== false) {
					Promise.all([
						L.resolveDefault(qmodem.getCellInfo(modem.id), null),
						L.resolveDefault(qmodem.getCellScan(modem.id), null)
					]).then(function(extras) {
						if (seq !== scanSeqRef.value || servingBar.isConnected === false)
							return;
						var cellRes = extras[0];
						var scanRes = extras[1];
						state.servingCell = extractServingCell(cellRes);
						renderServingBar();

						if (!state.qscanModeUserSet && state.servingCell && state.servingCell.rat === 'NR') {
							qscanModeSelect.value = 'nr';
						}

						var qscanChanged = false;
						if (scanRes && scanRes.status === 'unsupported') {
							if (state.qscanSupported) {
								state.qscanSupported = false;
								qscanChanged = true;
							}
							qscanButton.style.display = 'none';
							qscanModeSelect.style.display = 'none';
						} else if (state.cells.length === 0 && scanRes && scanRes.status === 'done' && Array.isArray(scanRes.cells) && scanRes.cells.length > 0) {
							state.cells = mapQscanCells(scanRes.cells);
							state.cellSource = 'qscan_cached';
							state.qscanMeta = scanRes;
							state.ratFilter = 'ALL';
							renderFilters();
							renderTable();
							return;
						}
						if (state.cells.length > 0 || qscanChanged)
							renderTable();
					}).catch(function() {});
				}
			});
		}

		container.appendChild(servingBar);
		container.appendChild(statusStrip);
		container.appendChild(readOnlyNotice);
		container.appendChild(toolbar);
		container.appendChild(neighborList);
		container.appendChild(settingsSection);

		runScan();
		return container;
	},

	createLockBandTab: function(modem) {
		var self = this;
		var container = E('div', {});
		container.appendChild(E('div', { 'class': 'cbi-tab-descr' },
			_('Lock modem to specific frequency bands. Select bands for each network type (UMTS/LTE/NR).')));

		var lockbandContent = E('div', {}, [ E('div', { 'class': 'spinning' }, _('Loading band configuration...')) ]);
		container.appendChild(lockbandContent);
		self.loadLockBand(modem, lockbandContent, { value: 0 });
		return container;
	},

	loadLockBand: function(modem, lockbandContent, seqRef) {
		var self = this;
		var seq = ++seqRef.value;
		return qmodem.getLockBand(modem.id).then(function(result) {
			if (seq !== seqRef.value || lockbandContent.isConnected === false)
				return;
			var lockband = (result && (result.lockband || result)) || null;
			if (!lockband || typeof lockband !== 'object') {
				dom.content(lockbandContent, E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
					_('No result returned from getLockBand')));
				return;
			}
			var bandClasses = Object.keys(lockband).filter(function(key) {
				return lockband[key] && typeof lockband[key] === 'object' &&
					(Array.isArray(lockband[key].available_band) || lockband[key].lock_band !== undefined);
			});
			if (bandClasses.length === 0) {
				dom.content(lockbandContent, E('div', { 'class': 'qmodem-notice qmodem-notice--info' },
					_('No bands available for this modem')));
				return;
			}

			var frag = E('div', {});
			bandClasses.forEach(function(bandClass) {
				var bandData = lockband[bandClass];
				var availableBands = Array.isArray(bandData.available_band) ? bandData.available_band : [];
				if (availableBands.length === 0)
					return;
				var lockedBands = bandData.lock_band || [];
				if (typeof lockedBands === 'string')
					lockedBands = lockedBands.split(',').filter(function(b) { return b.length > 0; });
				if (!Array.isArray(lockedBands))
					lockedBands = [];
				var lockedSet = lockedBands.map(String);

				var countBadge = E('span', { 'class': 'qmodem-badge qmodem-badge--neutral' }, '');
				var lockedDisplay = E('div', { 'class': 'cbi-value-description' }, '');
				var grid = E('div', { 'class': 'qmodem-band-grid' });

				function updateSummary() {
					countBadge.textContent = lockedSet.length + ' / ' + availableBands.length;
					if (lockedSet.length === 0) {
						lockedDisplay.textContent = _('None (All bands unlocked)');
					} else {
						lockedDisplay.textContent = lockedSet.map(function(id) {
							var found = availableBands.find(function(b) { return String(b.band_id) === String(id); });
							return found ? found.band_name : id;
						}).join(', ');
					}
				}

				availableBands.forEach(function(band) {
					var bid = String(band.band_id);
					var cbId = 'band_' + modem.id + '_' + bandClass + '_' + bid;
					var cb = E('input', {
						'type': 'checkbox',
						'value': bid,
						'id': cbId,
						'checked': lockedSet.includes(bid) ? 'checked' : null,
						'change': function() {
							if (this.checked) {
								if (!lockedSet.includes(bid)) lockedSet.push(bid);
							} else {
								lockedSet = lockedSet.filter(function(x) { return x !== bid; });
							}
							updateSummary();
						}
					});
					grid.appendChild(E('label', { 'class': 'qmodem-band-item', 'for': cbId }, [cb, band.band_name]));
				});
				updateSummary();

				var selectAllBtn = E('button', {
					'type': 'button',
					'class': 'btn cbi-button',
					'click': function() {
						lockedSet = availableBands.map(function(b) { return String(b.band_id); });
						grid.querySelectorAll('input[type="checkbox"]').forEach(function(cb) { cb.checked = true; });
						updateSummary();
					}
				}, _('Select All'));

				var clearBtn = E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-reset',
					'click': function() {
						lockedSet = [];
						grid.querySelectorAll('input[type="checkbox"]').forEach(function(cb) { cb.checked = false; });
						updateSummary();
					}
				}, _('Clear / Unlock All'));

				var applyBtn = E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-action',
					'click': function() {
						var sorted = lockedSet.slice().sort(function(a, b) {
							var na = parseInt(a, 10), nb = parseInt(b, 10);
							if (!isNaN(na) && !isNaN(nb) && na !== nb) return na - nb;
							return String(a).localeCompare(String(b));
						});
						applyBtn.disabled = true;
						applyBtn.textContent = _('Applying...');
						qmodem.setLockBand(modem.id, {
							band_class: bandClass,
							lock_band: sorted.join(',')
						}).then(function(res) {
							var resObj = (res && res.result && typeof res.result === 'object')
								? res.result
								: (res && typeof res.result === 'string' ? { result: res.result } : null);
							var verdict = qmodem.isAtResultSuccess(resObj);
							if (verdict.ok) {
								ui.addNotification(null, E('p', [ _('Lock band configuration applied for %s').format(bandClass) ]), 'success');
								return self.loadLockBand(modem, lockbandContent, seqRef);
							} else {
								ui.addNotification(null, E('p', [ verdict.message || _('Failed to apply lock band configuration') ]), 'error');
							}
						}).catch(function(e) {
							ui.addNotification(null, E('p', [ _('Error: %s').format(e.message || String(e)) ]), 'error');
						}).finally(function() {
							if (applyBtn.isConnected !== false) {
								applyBtn.disabled = false;
								applyBtn.textContent = _('Apply');
							}
						});
					}
				}, _('Apply'));

				frag.appendChild(E('div', { 'class': 'qmodem-band-card' }, [
					E('div', { 'class': 'qmodem-band-card-head' }, [
						E('div', { 'class': 'qmodem-actions-inline' }, [E('strong', {}, [ bandClass ]), countBadge]),
						E('div', { 'class': 'qmodem-btn-group' }, [selectAllBtn, clearBtn, applyBtn])
					]),
					lockedDisplay,
					E('div', { 'style': 'margin-top:0.5rem;' }, grid)
				]));
			});
			dom.content(lockbandContent, frag);
		}).catch(function(e) {
			if (seq !== seqRef.value || lockbandContent.isConnected === false)
				return;
			dom.content(lockbandContent, E('div', { 'class': 'qmodem-notice qmodem-notice--error' }, [
				E('p', {}, _('Error loading lock band configuration: %s').format(e.message || String(e))),
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button',
					'click': function() { self.loadLockBand(modem, lockbandContent, seqRef); }
				}, _('Retry'))
			]));
		});
	},

	createRebootModemTab: function(modem) {
		var self = this;
		var container = E('div', {});
		container.appendChild(E('div', { 'class': 'cbi-tab-descr' },
			_('Reboot the modem device. Soft reboot restarts the modem firmware, hard reboot power cycles the modem.')));
		var rebootField = E('div', { 'class': 'cbi-value-field' }, [
			E('div', { 'class': 'spinning' }, _('Loading reboot capabilities...'))
		]);
		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Reboot Options')),
			rebootField
		]));
		self.loadRebootCaps(modem, rebootField, { value: 0 });
		return container;
	},

	loadRebootCaps: function(modem, rebootField, seqRef) {
		var self = this;
		var seq = ++seqRef.value;
		return qmodem.getRebootCaps(modem.id).then(function(result) {
			if (seq !== seqRef.value || rebootField.isConnected === false)
				return;
			var caps = result && result.reboot_caps;
			if (!caps) {
				dom.content(rebootField, E('em', {}, _('Failed to load reboot capabilities')));
				return;
			}
			var hasSoft = caps.soft_reboot_caps === '1' || caps.soft_reboot_caps === 1;
			var hasHard = caps.hard_reboot_caps === '1' || caps.hard_reboot_caps === 1;
			if (!hasSoft && !hasHard) {
				dom.content(rebootField, E('em', {}, _('No reboot methods available for this modem')));
				return;
			}

			function makeRebootBtn(method, label, btnCls, waitSec, confirmText) {
				var btn = E('button', {
					'type': 'button',
					'class': 'btn cbi-button ' + btnCls,
					'click': function() {
						qmodem.confirmModal(label, confirmText, label, btnCls).then(function(confirmed) {
							if (!confirmed)
								return;
							btn.disabled = true;
							btn.textContent = _('Rebooting...');
							qmodem.doReboot(modem.id, method).then(function(res) {
								if (res && res.result && res.result.status === '1') {
									ui.addNotification(null, E('p', method === 'hard'
										? _('Hard reboot initiated successfully. The modem is restarting...')
										: _('Soft reboot initiated successfully. The modem is restarting...')), 'success');
									var left = waitSec;
									var tick = function() {
										if (btn.isConnected === false)
											return;
										if (left <= 0) {
											btn.disabled = false;
											btn.textContent = label;
											return;
										}
										btn.textContent = label + ' (' + left + 's)';
										left--;
										setTimeout(tick, 1000);
									};
									tick();
								} else {
									ui.addNotification(null, E('p', method === 'hard'
										? _('Failed to initiate hard reboot')
										: _('Failed to initiate soft reboot')), 'error');
									btn.disabled = false;
									btn.textContent = label;
								}
							}).catch(function(e) {
								ui.addNotification(null, E('p', _('Error: %s').format(e.message || String(e))), 'error');
								if (btn.isConnected !== false) {
									btn.disabled = false;
									btn.textContent = label;
								}
							});
						});
					}
				}, label);
				return btn;
			}

			var btns = E('div', { 'class': 'qmodem-btn-group' });
			var descs = E('div', { 'style': 'margin-top:0.65rem;' });
			if (hasSoft) {
				btns.appendChild(makeRebootBtn('soft', _('Soft Reboot'), 'cbi-button-action', 10,
					_('Are you sure you want to perform a soft reboot? The modem will restart and may lose connection temporarily.')));
				descs.appendChild(E('div', { 'class': 'cbi-value-description' }, [
					E('strong', {}, _('Soft Reboot') + ': '),
					_('Restarts the modem firmware without power cycling. Faster but may not resolve all issues.')
				]));
			}
			if (hasHard) {
				btns.appendChild(makeRebootBtn('hard', _('Hard Reboot'), 'cbi-button-negative', 15,
					_('Are you sure you want to perform a hard reboot? This will power cycle the modem and may cause a longer disconnection.')));
				descs.appendChild(E('div', { 'class': 'cbi-value-description' }, [
					E('strong', {}, _('Hard Reboot') + ': '),
					_('Power cycles the modem completely. Takes longer but ensures a full restart.')
				]));
			}
			dom.content(rebootField, [btns, descs]);
		}).catch(function(e) {
			if (seq !== seqRef.value || rebootField.isConnected === false)
				return;
			dom.content(rebootField, E('div', { 'class': 'qmodem-notice qmodem-notice--error' }, [
				E('p', {}, _('Error loading reboot capabilities: %s').format(e.message || String(e))),
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button',
					'click': function() { self.loadRebootCaps(modem, rebootField, seqRef); }
				}, _('Retry'))
			]));
		});
	},

	create5gLanTab: function(modem) {
		var container = E('div', {});
		container.appendChild(E('div', { 'class': 'cbi-tab-descr' },
			_('Enable or disable 5G LAN bridging feature when supported by the modem firmware.')));

		var seqRef = { value: 0 };
		var statusEl = E('span', {}, _('Loading...'));
		var toggle = E('input', { 'type': 'checkbox', 'id': 'lan5g_toggle_' + modem.id });
		var applyBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'disabled': true,
			'click': function() {
				var nextEnabled = !!toggle.checked;
				var keepDisabled = false;
				applyBtn.disabled = true;
				applyBtn.textContent = _('Applying...');
				qmodem.set5gLan(modem.id, nextEnabled).then(function(res) {
					if (!res || res.error || res.supported === false || res.enabled === undefined) {
						if (res && res.supported === false)
							keepDisabled = true;
						ui.addNotification(null, E('p', [ (res && res.error) || _('Failed to apply 5G LAN configuration') ]), 'error');
						return;
					}
					var applied = (res.enabled === true || res.enabled === '1' || res.enabled === 1);
					toggle.checked = applied;
					statusEl.textContent = applied ? _('Enabled') : _('Disabled');
					ui.addNotification(null, E('p', [ _('5G LAN configuration applied') ]), 'success');
					return refresh5gLan();
				}).catch(function(e) {
					ui.addNotification(null, E('p', [ _('Error: %s').format(e.message || String(e)) ]), 'error');
				}).finally(function() {
					if (applyBtn.isConnected !== false) {
						applyBtn.disabled = keepDisabled;
						applyBtn.textContent = _('Apply');
					}
				});
			}
		}, _('Apply'));

		function refresh5gLan() {
			var seq = ++seqRef.value;
			return qmodem.get5gLan(modem.id).then(function(res) {
				if (seq !== seqRef.value || statusEl.isConnected === false)
					return;
				if (!res || res.supported !== true) {
					applyBtn.disabled = true;
					statusEl.textContent = (res && res.error) || _('5G LAN is not supported by this modem');
					return;
				}
				if (res.error) {
					applyBtn.disabled = true;
					statusEl.textContent = _('Error: %s').format(res.error);
					return;
				}
				toggle.checked = (res.enabled === true || res.enabled === '1' || res.enabled === 1);
				statusEl.textContent = toggle.checked ? _('Enabled') : _('Disabled');
				applyBtn.disabled = false;
			}).catch(function(e) {
				if (seq !== seqRef.value || statusEl.isConnected === false)
					return;
				applyBtn.disabled = true;
				statusEl.textContent = _('Error: %s').format(e.message || String(e));
			});
		}
		refresh5gLan();

		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Status')),
			E('div', { 'class': 'cbi-value-field' }, statusEl)
		]));
		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title', 'for': toggle.id }, _('Enable 5G LAN')),
			E('div', { 'class': 'cbi-value-field qmodem-option-row' }, [
				toggle,
				E('label', { 'for': toggle.id }, _('Enable 5G LAN'))
			])
		]));
		container.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, ''),
			E('div', { 'class': 'cbi-value-field' }, applyBtn)
		]));
		return container;
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
