'use strict';
'require view';
'require ui';
'require dom';
'require qmodem.qmodem as qmodem';

return view.extend({
	load: function() {
		qmodem.ensureStylesheet();
		return qmodem.getModemSections();
	},

	render: function(modems) {
		qmodem.ensureStylesheet();
		var enabledModems = (modems || []).filter(function(m) { return m.enabled; });
		if (enabledModems.length === 0) {
			return E('div', { 'class': 'cbi-map qmodem-view' }, [
				E('h2', { 'name': 'content' }, _('SIM Switch')),
				E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
					_('No modem configured.'))
			]);
		}

		this.reqSeq = 0;

		var container = E('div', { 'class': 'cbi-map qmodem-view' });
		container.appendChild(E('h2', { 'name': 'content' }, _('SIM Switch')));
		container.appendChild(E('div', { 'class': 'cbi-map-descr' },
			_('Switch between SIM card slots. Note: Some modems may require a reboot after switching SIM slots.')));

		var topbar = qmodem.createModemTopbar(enabledModems, {
			selectId: 'modem_selector'
		});
		container.appendChild(topbar.bar);

		var interfaceContainer = E('div', { 'id': 'sim_switch_container' });
		container.appendChild(interfaceContainer);

		var self = this;
		var updateInterface = function() {
			var selectedId = topbar.select.value;
			var selectedModem = enabledModems.find(function(m) { return m.id === selectedId; });
			if (selectedModem) {
				dom.content(interfaceContainer, self.createSimSwitchInterface(selectedModem));
			}
		};

		topbar.select.addEventListener('change', updateInterface);
		updateInterface();

		return container;
	},

	createSimSwitchInterface: function(modem) {
		var self = this;
		var seq = ++this.reqSeq;
		var section = E('fieldset', { 'class': 'cbi-section' });
		var body = E('div', { 'class': 'cbi-section-node' });
		section.appendChild(body);

		var statusField = E('div', { 'class': 'cbi-value-field' }, [
			E('div', { 'class': 'spinning' }, _('Loading...'))
		]);
		body.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('SIM Switch Status')),
			statusField
		]));

		var buttonsField = E('div', { 'class': 'cbi-value-field' });
		body.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Select SIM Slot')),
			buttonsField
		]));

		var resultField = E('div', { 'class': 'cbi-value-field', 'id': 'sim_result_' + modem.id });
		var resultSection = E('div', {
			'class': 'cbi-value',
			'id': 'sim_result_section_' + modem.id,
			'style': 'display: none;'
		}, [
			E('label', { 'class': 'cbi-value-title' }, _('Result')),
			resultField
		]);
		body.appendChild(resultSection);

		Promise.all([
			L.resolveDefault(qmodem.callGetSimSwitchCapabilities(modem.id), null),
			L.resolveDefault(qmodem.getSimSlot(modem.id), null)
		]).then(function(results) {
			if (seq !== self.reqSeq || section.isConnected === false)
				return;

			var supportResult = results[0];
			var slotResult = results[1];

			var supported = supportResult && supportResult.supportSwitch === '1';
			var rawSlot = slotResult ? slotResult.sim_slot : null;
			var currentSlot = (rawSlot !== undefined && rawSlot !== null && rawSlot !== '' && rawSlot !== 'unknown')
				? String(rawSlot) : 'N/A';
			var slots = (supportResult && Array.isArray(supportResult.simSlots)) ? supportResult.simSlots : [];
			var hideButtons = !supported || currentSlot === 'N/A' || slots.length === 0;
			var currentSlotEl = E('span', { 'class': 'qmodem-badge qmodem-badge--info' },
				self.formatSlotDisplay(currentSlot));

			var statusInfo = [];
			statusInfo.push(E('div', {}, [
				E('strong', {}, _('Support') + ': '),
				E('span', {
					'class': 'qmodem-badge ' + (supported ? 'qmodem-badge--success' : 'qmodem-badge--warning')
				}, supported ? _('Supported') : _('Not Supported'))
			]));
			statusInfo.push(E('div', { 'class': 'qmodem-cell-meta' }, [
				E('strong', {}, _('Current SIM Slot') + ': '),
				currentSlotEl
			]));
			var extraInfo = supportResult && supportResult.ExtraInfo;
			if (extraInfo) {
				statusInfo.push(E('div', { 'class': 'qmodem-notice qmodem-notice--info' }, [
					E('p', {}, [
						E('strong', {}, _('Note') + ': '),
						E('span', {}, _(extraInfo))
					])
				]));
			}
			dom.content(statusField, statusInfo);

			var btnGroup = E('div', { 'class': 'qmodem-btn-group' });
			var btns = [];
			if (!hideButtons) {
				slots.forEach(function(slotVal) {
					var isActive = String(currentSlot) === String(slotVal);
					var btn = E('button', {
						'type': 'button',
						'class': 'btn cbi-button ' + (isActive ? 'cbi-button-positive' : 'cbi-button-action'),
						'data-slot': String(slotVal),
						'disabled': isActive ? 'disabled' : null,
						'click': function() {
							self.confirmAndSwitch(modem.id, String(slotVal), btns, currentSlotEl, resultSection, resultField, seq);
						}
					}, _('Slot %s').format(slotVal));
					btns.push(btn);
					btnGroup.appendChild(btn);
				});
			}

			var out = [];
			if (btns.length > 0)
				out.push(btnGroup);
			if (!supported) {
				out.push(E('div', { 'class': 'qmodem-muted' },
					[ _('This modem does not support SIM switching.') ]));
			} else if (slots.length === 0) {
				out.push(E('div', { 'class': 'qmodem-muted' },
					[ _('No switchable SIM slots reported by this modem.') ]));
			} else if (hideButtons) {
				out.push(E('div', { 'class': 'qmodem-muted' },
					[ _('Unable to detect current SIM slot.') ]));
			}
			dom.content(buttonsField, out);
		}).catch(function(e) {
			if (seq !== self.reqSeq || section.isConnected === false)
				return;
			dom.content(statusField, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
				[ _('Error loading SIM switch information: %s').format(e.message || e) ]));
			dom.content(buttonsField, []);
		});

		return section;
	},

	formatSlotDisplay: function(slot) {
		if (slot === undefined || slot === null || slot === '' || slot === 'N/A' || slot === 'unknown')
			return 'N/A';
		return _('Slot %s').format(slot);
	},

	applyActiveSlot: function(btns, currentSlotEl, activeSlot) {
		if (currentSlotEl && currentSlotEl.isConnected !== false)
			currentSlotEl.textContent = this.formatSlotDisplay(activeSlot);
		(btns || []).forEach(function(b) {
			var isActive = String(b.getAttribute('data-slot')) === String(activeSlot);
			b.className = 'btn cbi-button ' + (isActive ? 'cbi-button-positive' : 'cbi-button-action');
			b.disabled = isActive;
		});
	},

	confirmAndSwitch: function(modemId, slot, buttons, currentSlotEl, resultSection, resultField, seq) {
		var self = this;
		qmodem.confirmModal(
			_('Switch SIM Slot'),
			_('Switch modem to Slot %s? The cellular connection will be redialed and some modems may require a reboot.').format(slot),
			_('Switch'),
			'cbi-button-action'
		).then(function(confirmed) {
			if (!confirmed || seq !== self.reqSeq)
				return;
			self.switchSimSlot(modemId, slot, buttons, currentSlotEl, resultSection, resultField, seq);
		});
	},

	switchSimSlot: function(modemId, slot, buttons, currentSlotEl, resultSection, resultField, seq) {
		var self = this;
		resultSection.style.display = '';
		dom.content(resultField, E('div', { 'class': 'spinning' }, _('Switching SIM slot...')));

		(buttons || []).forEach(function(b) { b.disabled = true; });

		qmodem.setSimSlot(modemId, slot).then(function(result) {
			if (seq !== self.reqSeq)
				return;

			var switched = result && (result.success === true || String(result.switch_status) === '0' || String(result.result) === '0');
			var redialFailed = switched && result.redial !== undefined && String(result.redial) !== '0';

			if (switched && !redialFailed) {
				dom.content(resultField, E('div', { 'class': 'qmodem-notice qmodem-notice--success' }, [
					E('p', {}, _('SIM slot switched to Slot %s successfully.').format(slot)),
					E('p', { 'class': 'qmodem-muted' },
						_('Note: Some modems may require a reboot for the change to take effect.'))
				]));
				self.applyActiveSlot(buttons, currentSlotEl, slot);
			} else if (redialFailed) {
				dom.content(resultField, E('div', { 'class': 'qmodem-notice qmodem-notice--warning' }, [
					E('p', {}, _('SIM slot switched to Slot %s, but automatic redial failed. Please redial manually or reboot the modem.').format(slot))
				]));
				self.applyActiveSlot(buttons, currentSlotEl, slot);
			} else {
				(buttons || []).forEach(function(b) { b.disabled = b.classList.contains('cbi-button-positive'); });
				dom.content(resultField, E('div', { 'class': 'qmodem-notice qmodem-notice--warning' }, [
					E('p', {}, _('Failed to switch SIM slot. Please check modem status.'))
				]));
			}

			if (switched) {
				window.setTimeout(function() {
					if (seq !== self.reqSeq || !currentSlotEl || currentSlotEl.isConnected === false)
						return;
					qmodem.getSimSlot(modemId).then(function(slotResult) {
						if (seq !== self.reqSeq || !currentSlotEl || currentSlotEl.isConnected === false)
							return;
						var rawLive = slotResult ? slotResult.sim_slot : null;
						if (rawLive !== undefined && rawLive !== null && rawLive !== '' && rawLive !== 'unknown') {
							self.applyActiveSlot(buttons, currentSlotEl, String(rawLive));
						}
					}).catch(function() {});
				}, 1500);
			}
		}).catch(function(e) {
			if (seq !== self.reqSeq)
				return;
			(buttons || []).forEach(function(b) { b.disabled = b.classList.contains('cbi-button-positive'); });
			dom.content(resultField, E('div', { 'class': 'qmodem-notice qmodem-notice--error' }, [
				E('p', {}, [ _('Error switching SIM slot: %s').format(e.message || e) ])
			]));
		});
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
