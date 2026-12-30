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
				E('h2', { 'name': 'content' }, _('AT Debug')),
				E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
					_('No modem configured.'))
			]);
		}

		this.reqSeq = 0;
		this.cmdHistory = [];
		this.historyIdx = -1;

		var container = E('div', { 'class': 'cbi-map qmodem-view' });
		container.appendChild(E('h2', { 'name': 'content' }, _('AT Debug')));
		container.appendChild(E('div', { 'class': 'cbi-map-descr' },
			_('Send diagnostic AT commands directly to the selected modem port.')));

		var topbar = qmodem.createModemTopbar(enabledModems, {
			selectId: 'modem_selector'
		});
		container.appendChild(topbar.bar);

		var interfaceContainer = E('div', { 'id': 'at_interface_container' });
		container.appendChild(interfaceContainer);

		var self = this;
		var updateInterface = function() {
			var selectedId = topbar.select.value;
			var selectedModem = enabledModems.find(function(m) { return m.id === selectedId; });
			if (selectedModem) {
				dom.content(interfaceContainer, self.createAtInterface(selectedModem));
			}
		};

		topbar.select.addEventListener('change', updateInterface);
		updateInterface();

		return container;
	},

	createAtInterface: function(modem) {
		var self = this;
		var seq = ++this.reqSeq;
		var section = E('fieldset', { 'class': 'cbi-section' });
		var body = E('div', { 'class': 'cbi-section-node' });
		section.appendChild(body);

		var portInfo = E('div', { 'class': 'cbi-value-field' }, [
			E('div', { 'class': 'spinning' }, _('Loading...'))
		]);
		body.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Available AT Ports')),
			portInfo
		]));

		Promise.all([
			L.resolveDefault(qmodem.getDisabledFeatures(modem.id), null),
			L.resolveDefault(qmodem.getAtCfg(modem.id), null)
		]).then(function(results) {
			if (seq !== self.reqSeq || section.isConnected === false)
				return;

			var disabledRes = results[0];
			var cfg = results[1];
			var disabledList = (disabledRes && Array.isArray(disabledRes.disabled_features))
				? disabledRes.disabled_features : [];
			if (disabledList.indexOf('AtDebug') !== -1) {
				dom.content(body, E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
					_('AT Debug is disabled for this modem.')));
				return;
			}

			if (!cfg || !cfg.at_cfg) {
				dom.content(portInfo, E('span', { 'class': 'qmodem-muted' },
					_('Failed to load AT configuration')));
				return;
			}

			var info = [];
			info.push(E('div', {}, [
				E('strong', {}, [ _('Current Port') + ': ' ]),
				E('span', { 'class': 'qmodem-mono' }, [ cfg.at_cfg.using_port || 'N/A' ])
			]));
			if (cfg.at_cfg.ports && cfg.at_cfg.ports.length > 0) {
				info.push(E('div', {}, [
					E('strong', {}, [ _('Configured Ports') + ': ' ]),
					E('span', { 'class': 'qmodem-mono' }, [ cfg.at_cfg.ports.join(', ') ])
				]));
			}
			if (cfg.at_cfg.other_ttys && cfg.at_cfg.other_ttys.length > 0) {
				info.push(E('div', {}, [
					E('strong', {}, [ _('Detected Ports') + ': ' ]),
					E('span', { 'class': 'qmodem-mono' }, [ cfg.at_cfg.other_ttys.join(', ') ])
				]));
			}
			dom.content(portInfo, info);

			var ownedPorts = [];
			var seenPort = {};
			var addOwned = function(p) {
				if (p && !seenPort[p]) {
					seenPort[p] = true;
					ownedPorts.push(p);
				}
			};
			addOwned(cfg.at_cfg.using_port);
			if (Array.isArray(cfg.at_cfg.valid_ports))
				cfg.at_cfg.valid_ports.forEach(addOwned);
			if (Array.isArray(cfg.at_cfg.ports))
				cfg.at_cfg.ports.forEach(addOwned);

			var portDropdown = new ui.Dropdown(
				cfg.at_cfg.using_port || (ownedPorts.length > 0 ? ownedPorts[0] : ''),
				ownedPorts.reduce(function(obj, port) {
					obj[port] = port;
					return obj;
				}, {}),
				{
					id: 'at_port_' + modem.id,
					optional: false,
					sort: false
				}
			);

			body.appendChild(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Select AT Port')),
				E('div', { 'class': 'cbi-value-field' }, [ portDropdown.render() ])
			]));

			var ubusId = 'use_ubus_' + modem.id;
			var ubusCheckbox = E('input', {
				'type': 'checkbox',
				'id': ubusId,
				'checked': modem.use_ubus !== '0' ? 'checked' : null
			});
			body.appendChild(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title', 'for': ubusId }, _('Use Ubus AT Daemon')),
				E('div', { 'class': 'cbi-value-field' }, [
					E('label', { 'for': ubusId, 'class': 'qmodem-option-row' }, [
						ubusCheckbox,
						E('span', {}, _('Enable to use Ubus AT daemon instead of direct serial port access'))
					])
				])
			]));

			var cmdInput = E('input', {
				'type': 'text',
				'class': 'cbi-input-text qmodem-input-mono',
				'id': 'at_command_' + modem.id,
				'placeholder': 'AT+CIMI'
			});

			var responseDiv = E('textarea', {
				'id': 'at_response_' + modem.id,
				'class': 'cbi-input-textarea qmodem-debug-output',
				'rows': 18,
				'readonly': 'readonly',
				'placeholder': _('Click "Send AT Command" to execute')
			});

			var runCommand = function() {
				var port = portDropdown.getValue() || '';
				var cmd = cmdInput.value.trim();
				var useUbus = ubusCheckbox.checked ? '1' : '0';

				if (!cmd) {
					responseDiv.value = _('Error: Please enter AT command');
					return;
				}

				if (self.cmdHistory[self.cmdHistory.length - 1] !== cmd) {
					self.cmdHistory.push(cmd);
					if (self.cmdHistory.length > 50)
						self.cmdHistory.shift();
				}
				self.historyIdx = self.cmdHistory.length;

				sendBtn.disabled = true;
				sendBtn.classList.add('spinning');
				sendBtn.textContent = _('Sending command...');
				responseDiv.value = _('Sending command...');

				qmodem.sendAt(modem.id, port, cmd, useUbus).then(function(result) {
					if (seq !== self.reqSeq || responseDiv.isConnected === false)
						return;
					if (result && result.at_cfg) {
						var text = '';
						text += _('Status') + ': ' + (result.at_cfg.status === '1' ? _('Success') : _('Failed')) + '\n';
						text += _('Command') + ': ' + (result.at_cfg.cmd || cmd) + '\n';
						if (result.at_cfg.error)
							text += _('Error') + ': ' + result.at_cfg.error + '\n';
						text += _('Response') + ':\n' + (result.at_cfg.res || _('No response'));
						responseDiv.value = text;
					} else {
						responseDiv.value = _('No response received');
					}
				}).catch(function(e) {
					if (seq !== self.reqSeq || responseDiv.isConnected === false)
						return;
					responseDiv.value = _('Error: %s').format(e.message || e);
				}).finally(function() {
					if (sendBtn.isConnected !== false) {
						sendBtn.disabled = false;
						sendBtn.classList.remove('spinning');
						sendBtn.textContent = _('Send AT Command');
					}
				});
			};

			var sendBtn = E('button', {
				'type': 'button',
				'class': 'btn cbi-button cbi-button-action',
				'click': runCommand
			}, _('Send AT Command'));

			var clearBtn = E('button', {
				'type': 'button',
				'class': 'btn cbi-button cbi-button-reset',
				'click': function() {
					responseDiv.value = '';
				}
			}, _('Clear'));

			var copyBtn = E('button', {
				'type': 'button',
				'class': 'btn cbi-button cbi-button-neutral',
				'click': function() {
					var text = responseDiv.value || '';
					if (!text)
						return;
					if (navigator.clipboard && navigator.clipboard.writeText) {
						navigator.clipboard.writeText(text).then(function() {
							ui.addTimeLimitedNotification(null, E('p', _('Copied to clipboard')), 2500, 'info');
						}).catch(function() {
							responseDiv.select();
						});
					} else {
						responseDiv.select();
					}
				}
			}, _('Copy'));

			cmdInput.addEventListener('keydown', function(ev) {
				if (ev.key === 'Enter') {
					ev.preventDefault();
					if (!sendBtn.disabled)
						runCommand();
				} else if (ev.key === 'ArrowUp') {
					if (self.cmdHistory.length === 0)
						return;
					ev.preventDefault();
					if (self.historyIdx > 0)
						self.historyIdx--;
					cmdInput.value = self.cmdHistory[self.historyIdx] || '';
				} else if (ev.key === 'ArrowDown') {
					if (self.cmdHistory.length === 0)
						return;
					ev.preventDefault();
					if (self.historyIdx < self.cmdHistory.length - 1) {
						self.historyIdx++;
						cmdInput.value = self.cmdHistory[self.historyIdx] || '';
					} else {
						self.historyIdx = self.cmdHistory.length;
						cmdInput.value = '';
					}
				}
			});

			body.appendChild(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title', 'for': 'at_command_' + modem.id }, _('AT Command')),
				E('div', { 'class': 'cbi-value-field qmodem-field-stack' }, [
					cmdInput,
					E('div', { 'class': 'qmodem-btn-group' }, [ sendBtn, clearBtn, copyBtn ])
				])
			]));

			body.appendChild(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title', 'for': 'at_response_' + modem.id }, _('Response')),
				E('div', { 'class': 'cbi-value-field' }, [ responseDiv ])
			]));

			if (cfg.at_cfg.cmds && cfg.at_cfg.cmds.length > 0) {
				var quickWrap = E('div', { 'class': 'qmodem-btn-group' });
				var quickButtons = [];
				cfg.at_cfg.cmds.forEach(function(cmd) {
					if (cmd.name && cmd.value) {
						var qBtn = E('button', {
							'type': 'button',
							'class': 'btn cbi-button cbi-button-neutral',
							'title': cmd.value,
							'click': function() {
								cmdInput.value = cmd.value;
								cmdInput.focus();
							}
						}, [ cmd.name ]);
						quickButtons.push({
							el: qBtn,
							hay: (cmd.name + ' ' + cmd.value).toLowerCase()
						});
						quickWrap.appendChild(qBtn);
					}
				});
				if (quickButtons.length > 0) {
					var filterInput = E('input', {
						'type': 'search',
						'class': 'cbi-input-text',
						'id': 'at_quick_filter_' + modem.id,
						'placeholder': _('Filter quick commands by name or AT command...')
					});
					var countSpan = E('span', { 'class': 'qmodem-quick-count' },
						quickButtons.length + ' / ' + quickButtons.length);
					filterInput.addEventListener('input', function() {
						var q = this.value.trim().toLowerCase();
						var shown = 0;
						quickButtons.forEach(function(item) {
							var match = !q || item.hay.indexOf(q) !== -1;
							item.el.style.display = match ? '' : 'none';
							if (match) shown++;
						});
						countSpan.textContent = shown + ' / ' + quickButtons.length;
					});
					body.appendChild(E('div', { 'class': 'cbi-value' }, [
						E('label', { 'class': 'cbi-value-title', 'for': filterInput.id }, [ _('Quick Commands') ]),
						E('div', { 'class': 'cbi-value-field qmodem-field-stack' }, [
							E('div', { 'class': 'qmodem-quick-filter' }, [ filterInput, countSpan ]),
							quickWrap
						])
					]));
				}
			}
		}).catch(function(e) {
			if (seq !== self.reqSeq || portInfo.isConnected === false)
				return;
			dom.content(portInfo, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
				[ _('Error loading AT configuration: %s').format(e.message || e) ]));
		});

		return section;
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
