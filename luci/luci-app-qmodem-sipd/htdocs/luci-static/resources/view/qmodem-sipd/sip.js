'use strict';
'require view';
'require form';
'require uci';
'require ui';
'require rpc';
'require poll';

const callStatus = rpc.declare({ object: 'qmodem.sip', method: 'status', expect: {} });
const callGenerateCredentials = rpc.declare({
	object: 'qmodem.sip',
	method: 'generate_credentials',
	params: [ 'username', 'group' ],
	expect: {}
});
const callPreview = rpc.declare({
	object: 'qmodem.sip.provision',
	method: 'preview',
	params: [ 'config', 'modem_id', 'interface' ],
	expect: {}
});
const callApply = rpc.declare({
	object: 'qmodem.sip.provision',
	method: 'apply',
	params: [ 'config', 'modem_id', 'interface' ],
	expect: {}
});

function ensureBadgeStyles() {
	if (typeof document === 'undefined' || !document.head || document.querySelector('style[data-qm-pill="1"],link[data-qmodem-css="1"]'))
		return;
	const st = document.createElement('style');
	st.setAttribute('data-qm-pill', '1');
	st.textContent = '.qmodem-badge{display:inline-flex;align-items:center;gap:.3rem;padding:.28rem .72rem;border-radius:999px;font-family:inherit;font-size:.84rem;font-weight:500;line-height:1.35;vertical-align:middle;white-space:nowrap;border:1px solid var(--border-color,var(--border-color-medium,var(--borderColor,rgba(127,127,127,.25))));background:var(--surface-muted,var(--background-color-medium,var(--inputbgColor,rgba(127,127,127,.08))));color:var(--text-strong,var(--text-color-high,var(--textColor,inherit)))}.qmodem-badge--success{background:#2e7d32;border-color:#2e7d32;color:#fff}.qmodem-badge--warning{background:#d97706;border-color:#d97706;color:#fff}.qmodem-badge--info{background:#1565c0;border-color:#1565c0;color:#fff}.qmodem-badge--neutral{background:var(--surface-muted,var(--background-color-medium,var(--inputbgColor,rgba(127,127,127,.08))));border-color:var(--border-color,var(--border-color-medium,var(--borderColor,rgba(127,127,127,.25))));color:var(--muted-text,var(--text-color-medium,var(--textColor,inherit)))}';
	document.head.appendChild(st);
}

function formatDirectionStatus(d) {
	ensureBadgeStyles();
	if (d.running)
		return E('span', { class: 'qmodem-badge ' + (d.registered ? 'qmodem-badge--success' : 'qmodem-badge--info') },
			[ d.registered ? _('Registered') : _('Running') ]);
	if (d.enabled)
		return E('span', { class: 'qmodem-badge qmodem-badge--warning' }, [ _('Waiting') ]);
	return E('span', { class: 'qmodem-badge qmodem-badge--neutral' }, [ _('Disabled') ]);
}

function renderStatusRows(tbody, directions) {
	const list = Array.isArray(directions) ? directions : [];
	if (!list.length) {
		tbody.replaceChildren(E('tr', { class: 'tr placeholder' }, [
			E('td', { class: 'td', colspan: '3' }, [ _('No SIP directions configured.') ])
		]));
		return;
	}
	tbody.replaceChildren(...list.map(d => E('tr', { class: 'tr' }, [
		E('td', { class: 'td', 'data-title': _('Group') }, [ d.group || '—' ]),
		E('td', { class: 'td', 'data-title': _('Direction') }, [ d.direction === 'inbound' ? _('Inbound') : (d.direction === 'outbound' ? _('Outbound') : (d.direction || '—')) ]),
		E('td', { class: 'td', 'data-title': _('Status') }, [ formatDirectionStatus(d) ])
	])));
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('qmodem'),
			uci.load('qmodem_sip'),
			uci.load('network'),
			L.resolveDefault(callStatus(), {})
		]);
	},

	showCredentialsModal: function(groupName, username, password) {
		const copyBtn = E('button', {
			type: 'button',
			class: 'btn cbi-button cbi-button-action',
			click: () => {
				const fallbackCopy = () => {
					const ta = document.createElement('textarea');
					ta.value = password;
					ta.setAttribute('readonly', '');
					ta.style.position = 'fixed';
					ta.style.left = '-9999px';
					document.body.appendChild(ta);
					ta.select();
					let ok = false;
					try { ok = document.execCommand('copy'); } catch (e) { ok = false; }
					document.body.removeChild(ta);
					if (ok)
						ui.addTimeLimitedNotification(null, E('p', {}, [ _('Copied to clipboard') ]), 2500, 'info');
					else
						ui.addNotification(null, E('p', {}, [ _('Failed to copy password. Please select and copy it manually.') ]), 'warning');
				};
				if (navigator.clipboard && navigator.clipboard.writeText && window.isSecureContext) {
					navigator.clipboard.writeText(password).then(() => {
						ui.addTimeLimitedNotification(null, E('p', {}, [ _('Copied to clipboard') ]), 2500, 'info');
					}).catch(fallbackCopy);
				} else {
					fallbackCopy();
				}
			}
		}, [ _('Copy password') ]);

		ui.showModal(_('Inbound softphone credentials'), [
			E('p', {}, [ _('Use these credentials to register a LAN SIP softphone to this modem group. Save the password now; it is not shown again.') ]),
			E('div', { class: 'table' }, [
				E('div', { class: 'tr' }, [
					E('div', { class: 'td left' }, [ E('strong', {}, [ _('Modem group') ]) ]),
					E('div', { class: 'td left' }, [ groupName ])
				]),
				E('div', { class: 'tr' }, [
					E('div', { class: 'td left' }, [ E('strong', {}, [ _('Username') ]) ]),
					E('div', { class: 'td left' }, [ E('code', {}, [ username ]) ])
				]),
				E('div', { class: 'tr' }, [
					E('div', { class: 'td left' }, [ E('strong', {}, [ _('Password') ]) ]),
					E('div', { class: 'td left' }, [ E('code', {}, [ password ]) ])
				])
			]),
			E('div', { class: 'right', style: 'display:flex;gap:.5rem;justify-content:flex-end;' }, [
				copyBtn,
				E('button', { type: 'button', class: 'btn cbi-button cbi-button-neutral', click: ui.hideModal }, [ _('Close') ])
			])
		]);
	},

	render: function(data) {
		const self = this;
		const modems = uci.sections('qmodem', 'modem-device');
		const networks = uci.sections('network', 'interface');
		const initialStatus = data[3] || {};
		const statusBody = E('tbody');
		renderStatusRows(statusBody, initialStatus.directions);

		const text = E('textarea', {
			class: 'cbi-input-textarea',
			style: 'width: 100%; box-sizing: border-box;',
			rows: 8,
			placeholder: _('Paste gateway provisioning JSON here')
		});
		const modem = E('select', { class: 'cbi-input-select' },
			modems.map(m => E('option', { value: m['.name'] }, [ (m.name || m['.name']) + ' (' + m['.name'] + ')' ])));
		const network = E('select', { class: 'cbi-input-select' },
			networks.map(n => E('option', { value: n['.name'] }, [ n['.name'] ])));
		const upload = E('input', {
			type: 'file',
			accept: '.json,application/json',
			change: async ev => {
				const file = ev.target.files[0];
				if (!file)
					return;
				if (file.size > 16384) {
					ui.addNotification(null, E('p', {}, [ _('Configuration file is too large.') ]), 'error');
					return;
				}
				text.value = await file.text();
			}
		});
		const importButton = E('button', {
			type: 'button',
			class: 'btn cbi-button cbi-button-apply',
			click: ui.createHandlerFn(this, async () => {
				if (!text.value.trim()) {
					ui.addNotification(null, E('p', {}, [ _('Please paste or upload a provisioning JSON configuration first.') ]), 'error');
					return;
				}
				if (!modem.value || !network.value) {
					ui.addNotification(null, E('p', {}, [ _('Please select a local modem and network interface.') ]), 'error');
					return;
				}
				try {
					const p = await callPreview(text.value, modem.value, network.value);
					if (!p || p.status !== 'preview')
						throw new Error((p && p.error) || _('Invalid provisioning'));
					ui.showModal(_('Confirm SIP enrollment'), [
						E('p', {}, [ `${p.modem_id} → ${p.username}@${p.server}:${p.port}` ]),
						E('p', {}, [ `${_('Network')}: ${p.interface}; ${_('Voice')}: ${p.voip_enabled ? _('Enabled') : _('Disabled')}; ${_('SMS')}: ${p.sms_enabled ? _('Enabled') : _('Disabled')}` ]),
						E('p', {}, [ _('Only the selected modem group is updated. Existing database SMS mode is preserved.') ]),
						E('div', { class: 'right', style: 'display:flex;gap:.5rem;justify-content:flex-end;' }, [
							E('button', { type: 'button', class: 'btn cbi-button cbi-button-neutral', click: ui.hideModal }, [ _('Cancel') ]),
							E('button', {
								type: 'button',
								class: 'btn cbi-button cbi-button-apply',
								click: ui.createHandlerFn(self, async () => {
									try {
										const r = await callApply(text.value, modem.value, network.value);
										if (!r || r.status !== 'success')
											throw new Error((r && r.error) || _('Enrollment failed'));
										ui.hideModal();
										text.value = '';
										ui.addNotification(null, E('p', {}, [
											_('Enrollment saved. SIP connects independently of voice readiness.')
										]), 'info');
										window.setTimeout(() => location.reload(), 400);
									} catch (e) {
										ui.addNotification(null, E('p', {}, [ e.message || String(e) ]), 'error');
									}
								})
							}, [ _('Apply') ])
						])
					]);
				} catch (e) {
					ui.addNotification(null, E('p', {}, [ e.message || String(e) ]), 'error');
				}
			})
		}, [ _('Preview and enroll') ]);

		const map = new form.Map('qmodem_sip', _('SIP Service'),
			_('Each group binds one local modem. SMS or voice enables its SIP direction. TLS server certificates are verified.'));

		let s = map.section(form.GridSection, 'group', _('Modem groups'));
		s.addremove = true;
		s.anonymous = false;
		let o = s.option(form.ListValue, 'modem_id', _('Local modem'));
		o.rmempty = false;
		modems.forEach(m => o.value(m['.name'], (m.name || m['.name']) + ' (' + m['.name'] + ')'));

		s = map.section(form.GridSection, 'direction', _('SIP directions'));
		s.addremove = true;
		s.anonymous = false;
		o = s.option(form.ListValue, 'group', _('Modem group'));
		o.optional = true;
		o.validate = function(section_id, value) {
			return value ? true : _('Add a modem group first.');
		};
		const origRenderWidget = form.ListValue.prototype.renderWidget;
		o.renderWidget = function(section_id, option_index, cfgvalue) {
			this.keylist = [];
			this.vallist = [];
			const groups = uci.sections('qmodem_sip', 'group');
			const seen = {};
			groups.forEach(g => {
				seen[g['.name']] = true;
				this.value(g['.name']);
			});
			if (cfgvalue && !seen[cfgvalue])
				this.value(cfgvalue);
			return origRenderWidget.call(this, section_id, option_index, cfgvalue);
		};
		uci.sections('qmodem_sip', 'group').forEach(g => o.value(g['.name']));

		o = s.option(form.ListValue, 'direction', _('Direction'));
		o.value('inbound', _('Inbound'));
		o.value('outbound', _('Outbound'));
		o.rmempty = false;
		o.onchange = function(ev, section_id, value) {
			const transportOpt = this.section.getOption('transport');
			const transportEl = this.section.getUIElement(section_id, 'transport');
			if (transportEl) {
				transportEl.setValue(value === 'outbound' ? 'tls' : 'udp_tcp');
				if (transportOpt && transportOpt.triggerValidation)
					transportOpt.triggerValidation(section_id);
			}
		};

		o = s.option(form.Flag, 'sms_enabled', _('SMS'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.Flag, 'voip_enabled', _('Voice'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.ListValue, 'interface', _('Network'));
		networks.forEach(n => o.value(n['.name']));
		o.rmempty = false;

		o = s.option(form.Value, 'listen_port', _('Local SIP port'));
		o.datatype = 'range(1024,65535)';
		o.default = '5060';
		o.placeholder = '5060';
		o.rmempty = false;
		o.modalonly = true;

		o = s.option(form.Value, 'rtp_start', _('Local RTP port'));
		o.datatype = 'range(1024,65534)';
		o.default = '10000';
		o.placeholder = '10000';
		o.rmempty = false;
		o.modalonly = true;

		o = s.option(form.ListValue, 'transport', _('Transport'));
		o.value('udp_tcp', 'UDP/TCP');
		o.value('tls', 'TLS');
		o.default = 'udp_tcp';
		o.description = _('Use UDP/TCP for inbound directions and TLS for outbound directions.');
		o.rmempty = false;
		o.modalonly = true;
		o.validate = function(section_id, value) {
			const dir = this.section.formvalue(section_id, 'direction');
			if (dir === 'inbound' && value !== 'udp_tcp')
				return _('Inbound direction must use UDP/TCP transport.');
			if (dir === 'outbound' && value !== 'tls')
				return _('Outbound direction must use TLS transport.');
			return true;
		};

		o = s.option(form.Value, 'server', _('Server'));
		o.depends('direction', 'outbound');
		o.modalonly = true;

		o = s.option(form.Value, 'port', _('Port'));
		o.datatype = 'range(1,65535)';
		o.default = '5061';
		o.depends('direction', 'outbound');
		o.modalonly = true;

		o = s.option(form.Value, 'username', _('Username'));
		o.modalonly = true;
		o.validate = function(section_id, value) {
			if (value == null || value === '')
				return true;
			if (!/^[A-Za-z0-9._-]{1,63}$/.test(value))
				return _('Use letters, digits, dot, underscore, or hyphen (1-63 characters).');
			return true;
		};

		o = s.option(form.Value, 'password', _('Password'));
		o.password = true;
		o.modalonly = true;
		o.validate = function(section_id, value) {
			if (value == null || value === '')
				return true;
			if (!/^[\x21\x23-\x26\x28-\x5b\x5d-\x7e]{8,127}$/.test(value))
				return _('Password must be 8-127 printable ASCII characters without spaces, quotes, or backslashes.');
			return true;
		};

		o = s.option(form.Value, 'realm', _('Realm'));
		o.depends('direction', 'outbound');
		o.modalonly = true;

		o = s.option(form.Value, 'register_interval', _('Register Interval'));
		o.datatype = 'range(60,3600)';
		o.default = '300';
		o.depends('direction', 'outbound');
		o.modalonly = true;

		o = s.option(form.Value, 'ca_file', _('CA Certificate (optional)'));
		o.placeholder = '/etc/ssl/certs/ca-certificates.crt';
		o.depends('direction', 'outbound');
		o.modalonly = true;
		o.validate = function(section_id, value) {
			if (value == null || value === '')
				return true;
			if (!/^\/[A-Za-z0-9._\/-]+$/.test(value) || value.includes('..'))
				return _('Use an absolute file path without ".." or unsupported characters.');
			return true;
		};

		const inboundGroups = uci.sections('qmodem_sip', 'direction')
			.filter(d => d.direction === 'inbound' && d.group);
		const softphoneCard = E('div', { class: 'cbi-section' }, [
			E('h3', {}, [ _('LAN softphone') ]),
			E('p', { class: 'cbi-section-descr' }, [
				_('Generate a fresh username and password for an inbound SIP direction so a local softphone can register.')
			]),
			inboundGroups.length
				? E('div', { class: 'qmodem-table-wrap', style: 'overflow-x:auto;-webkit-overflow-scrolling:touch;' }, [
					E('table', { class: 'table cbi-section-table' }, [
						E('thead', {}, [
							E('tr', { class: 'tr table-titles' }, [
								E('th', { class: 'th' }, [ _('Modem group') ]),
								E('th', { class: 'th' }, [ _('Username') ]),
								E('th', { class: 'th' }, [ _('Actions') ])
							])
						]),
						E('tbody', {}, inboundGroups.map(d => {
							const userInput = E('input', {
								type: 'text',
								class: 'cbi-input-text',
								value: d.username || d.group,
								placeholder: _('Username')
							});
							const genBtn = E('button', {
								type: 'button',
								class: 'btn cbi-button cbi-button-action',
								click: ui.createHandlerFn(self, async () => {
									const uname = userInput.value.trim();
									if (!uname) {
										ui.addNotification(null, E('p', {}, [ _('Username is required.') ]), 'error');
										return;
									}
									try {
										const res = await callGenerateCredentials(uname, d.group);
										if (!res || res.status !== 'success')
											throw new Error((res && res.error) || _('Failed to generate credentials'));
										self.showCredentialsModal(d.group, res.username, res.password);
									} catch (e) {
										ui.addNotification(null, E('p', {}, [ e.message || String(e) ]), 'error');
									}
								})
							}, [ _('Generate credentials') ]);
							return E('tr', { class: 'tr' }, [
								E('td', { class: 'td left', 'data-title': _('Modem group') }, [ `${d.group} (${d['.name']})` ]),
								E('td', { class: 'td left', 'data-title': _('Username') }, [ userInput ]),
								E('td', { class: 'td right', 'data-title': _('Actions') }, [ genBtn ])
							]);
						}))
					])
				])
				: E('p', { class: 'cbi-value-description' }, [ _('Add an inbound SIP direction above and Save & Apply before generating softphone credentials.') ])
		]);

		let lastPollAt = Date.now();
		this.pollFn = () => {
			if (Date.now() - lastPollAt < 1500)
				return Promise.resolve();
			lastPollAt = Date.now();
			return L.resolveDefault(callStatus(), {}).then(res => {
				renderStatusRows(statusBody, res.directions);
			});
		};
		poll.add(this.pollFn, 5);

		return map.render().then(node => {
			if (typeof document !== 'undefined' && document.head && !document.querySelector('link[data-qmodem-css="1"]')) {
				const link = document.createElement('link');
				link.rel = 'stylesheet';
				link.href = L.resource('qmodem/qmodem-next.css');
				link.setAttribute('data-qmodem-css', '1');
				document.head.appendChild(link);
			}
			node.classList.add('qmodem-view');
			node.appendChild(E('div', { class: 'cbi-section' }, [
				E('h3', {}, [ _('Direction Status') ]),
				E('div', { class: 'qmodem-table-wrap', style: 'overflow-x:auto;-webkit-overflow-scrolling:touch;' }, [
					E('table', { class: 'table cbi-section-table' }, [
						E('thead', {}, [
							E('tr', { class: 'tr table-titles' }, [
								E('th', { class: 'th' }, [ _('Group') ]),
								E('th', { class: 'th' }, [ _('Direction') ]),
								E('th', { class: 'th' }, [ _('Status') ])
							])
						]),
						statusBody
					])
				])
			]));
			node.appendChild(softphoneCard);
			node.appendChild(E('details', { class: 'cbi-section' }, [
				E('summary', { style: 'cursor:pointer;font-weight:600;padding:.75rem var(--section-inset,.75rem);user-select:none;list-style-position:inside;' }, [ _('Quick enrollment') ]),
				E('div', { class: 'cbi-section-node', style: 'padding:0 var(--section-inset,.75rem) .75rem;' }, [
					E('p', { class: 'cbi-section-descr' }, [ _('Import the configuration generated for a gateway modem account.') ]),
					E('div', { class: 'cbi-value' }, [
						E('label', { class: 'cbi-value-title' }, [ _('Local modem') ]),
						E('div', { class: 'cbi-value-field' }, [ modem ])
					]),
					E('div', { class: 'cbi-value' }, [
						E('label', { class: 'cbi-value-title' }, [ _('Network') ]),
						E('div', { class: 'cbi-value-field' }, [ network ])
					]),
					E('div', { class: 'cbi-value' }, [
						E('label', { class: 'cbi-value-title' }, [ _('Provisioning JSON') ]),
						E('div', { class: 'cbi-value-field' }, [ upload, E('br'), text ])
					]),
					E('div', { class: 'qmodem-card-actions', style: 'display:flex;justify-content:flex-end;gap:.5rem;padding:.75rem 0 0;' }, [ importButton ])
				])
			]));
			return node;
		});
	}
});
