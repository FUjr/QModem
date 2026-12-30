'use strict';
'require view';
'require form';
'require uci';
'require rpc';
'require ui';
'require qmodem.qmodem as qmodem';
'require dom';
'require poll';

var callInitAction = rpc.declare({
	object: 'luci',
	method: 'setInitAction',
	params: ['name', 'action'],
	expect: { '': {} },
	reject: true
});

var callGetNetworkInterfaces = rpc.declare({
	object: 'qmodem',
	method: 'get_network_interfaces'
});

var APN_PRESETS = [
	['', function() { return _('Auto Choose'); }],
	['cmnet', function() { return _('China Mobile (CN)'); }],
	['3gnet', function() { return _('China Unicom (CN)'); }],
	['ctnet', function() { return _('China Telecom (CN)'); }],
	['cbnet', function() { return _('China Broadcast (CN)'); }],
	['5gscuiot', function() { return _('Skytone (CN)'); }],
	['gprs.swisscom.ch', function() { return _('Swisscom (CH)'); }],
	['internet', function() { return _('Generic / Salt / Sunrise / O2 / 1&1 / Smart / Megafon'); }],
	['web.vodafone.de', function() { return _('Vodafone (DE)'); }],
	['internet.telekom', function() { return _('Telekom (DE)'); }],
	['internet.eplus.de', function() { return _('E-Plus (DE)'); }],
	['A1.net', function() { return _('A1 (AT)'); }],
	['drei.at', function() { return _('Drei (AT)'); }],
	['internet.t-mobile.at', function() { return _('Magenta (AT)'); }],
	['http.globe.com.ph', function() { return _('Globe Prepaid (PH)'); }],
	['internet.globe.com.ph', function() { return _('Globe Postpaid (PH)'); }],
	['internet.dito.ph', function() { return _('Dito Telecomunity (PH)'); }],
	['celcom3g', function() { return _('Celcom (MY)'); }],
	['diginet', function() { return _('DiGi (MY)'); }],
	['unet', function() { return _('Maxis | Hotlink (MY)'); }],
	['hos', function() { return _('Maxis UT (MY)'); }],
	['yes4g', function() { return _('YES (MY)'); }],
	['my3g', function() { return _('UMobile (MY)'); }],
	['unifi', function() { return _('Unifi (MY)'); }],
	['internet.beeline.ru', function() { return _('Beeline (RU)'); }],
	['internet.mts.ru', function() { return _('MTS (RU)'); }],
	['internet.tele2.ru', function() { return _('Tele2 (RU)'); }],
	['internet.yota', function() { return _('Yota (RU)'); }],
	['m.tinkoff', function() { return _('T-mobile (RU)'); }],
	['internet.rtk.ru', function() { return _('Rostelecom (RU)'); }],
	['internet.sberbank-tele.com', function() { return _('Sber Mobile (RU)'); }]
];

function addApnPresets(opt) {
	APN_PRESETS.forEach(function(item) {
		opt.value(item[0], item[1]());
	});
}

function normalizeDnsList(vals) {
	if (Array.isArray(vals))
		return vals.filter(function(item) { return !!item; });
	if (typeof vals === 'string' && vals.length)
		return vals.trim().split(/\s+/).filter(function(item) { return !!item; });
	return [];
}

function hasExplicitSplitDns(section_id) {
	return normalizeDnsList(uci.get('qmodem', section_id, 'dns_v4')).length > 0 ||
		normalizeDnsList(uci.get('qmodem', section_id, 'dns_v6')).length > 0;
}

function splitLegacyDns(section_id, isV6) {
	var legacy = normalizeDnsList(uci.get('qmodem', section_id, 'dns_list'));
	return legacy.filter(function(item) {
		return isV6 ? item.indexOf(':') !== -1 : item.indexOf(':') === -1;
	});
}

function preserveOtherStackAndClearLegacy(section_id, editedOpt) {
	var legacy = normalizeDnsList(uci.get('qmodem', section_id, 'dns_list'));
	if (!legacy.length)
		return;
	var otherOpt = editedOpt === 'dns_v4' ? 'dns_v6' : 'dns_v4';
	var otherExisting = normalizeDnsList(uci.get('qmodem', section_id, otherOpt));
	if (!otherExisting.length) {
		var otherFromLegacy = splitLegacyDns(section_id, otherOpt === 'dns_v6');
		if (otherFromLegacy.length)
			uci.set('qmodem', section_id, otherOpt, otherFromLegacy);
	}
	uci.unset('qmodem', section_id, 'dns_list');
}

function statusBadge(result) {
	var cls = 'qmodem-badge qmodem-badge--warning';
	var label = _('Unknown');
	if (result && result.connection_status !== undefined && result.connection_status !== null) {
		var s = String(result.connection_status).toLowerCase();
		if (s === 'yes' || s === 'connected' || s === '1' || s === 'true') {
			cls = 'qmodem-badge qmodem-badge--success';
			label = _('Connected');
		} else if (s === 'no' || s === 'disconnected' || s === '0' || s === 'false') {
			cls = 'qmodem-badge qmodem-badge--danger';
			label = _('Disconnected');
		}
	}
	return E('span', { 'class': cls }, label);
}

return view.extend({
	load: function() {
		qmodem.ensureStylesheet();
		return Promise.all([
			uci.load('qmodem'),
			L.resolveDefault(qmodem.rcStatus('qmodem_network'), false),
			L.resolveDefault(callGetNetworkInterfaces(), { interfaces: [] })
		]).then(L.bind(function(results) {
			this.rcStatusData = results[1];
			this.networkInterfaces = (results[2] && Array.isArray(results[2].interfaces)) ? results[2].interfaces : [];
			this.connectionStatusData = {};

			var sections = uci.sections('qmodem', 'modem-device');
			var statusPromises = sections.map(function(section) {
				return L.resolveDefault(qmodem.getConnectStatus(section['.name']), null)
					.then(function(status) {
						return { section_id: section['.name'], status: status };
					});
			});

			return Promise.all(statusPromises).then(L.bind(function(statuses) {
				statuses.forEach(L.bind(function(item) {
					this.connectionStatusData[item.section_id] = item.status;
				}, this));
				return results;
			}, this));
		}, this));
	},

	buildRcActionButton: function(action, label, btnClass, id, okMsg, failPrefix) {
		var self = this;
		return E('button', {
			'type': 'button',
			'class': 'btn cbi-button ' + btnClass,
			'id': id,
			'click': ui.createHandlerFn(this, function() {
				return callInitAction('qmodem_network', action).then(function(res) {
					if (res && res.result === true) {
						ui.addNotification(null, E('p', {}, [ okMsg ]), 'info');
					} else {
						var detail = (res && res.error) ? (': ' + res.error) : '';
						ui.addNotification(null, E('p', {}, [ failPrefix + detail ]), 'error');
					}
					return self.updateRcStatus();
				}).catch(function(err) {
					ui.addNotification(null, E('p', {}, [ failPrefix + ': ' + (err.message || err) ]), 'error');
					return self.updateRcStatus();
				});
			})
		}, label);
	},

	renderRcControls: function(status) {
		if (!status)
			return [];
		var enabled = status.enabled === true || status.enabled === 'true';
		var running = status.running === true || status.running === 'true';
		var buttons = [];

		if (!running) {
			buttons.push(this.buildRcActionButton(
				'start', _('Start'), 'cbi-button-action', 'rc-start-button',
				_('QModem Network started successfully'), _('Failed to start QModem Network')
			));
		} else {
			buttons.push(this.buildRcActionButton(
				'stop', _('Stop'), 'cbi-button-reset', 'rc-stop-button',
				_('QModem Network stopped successfully'), _('Failed to stop QModem Network')
			));
			buttons.push(this.buildRcActionButton(
				'restart', _('Restart'), 'cbi-button-apply', 'rc-restart-button',
				_('QModem Network restarted successfully'), _('Failed to restart QModem Network')
			));
		}

		if (!enabled) {
			buttons.push(this.buildRcActionButton(
				'enable', _('Enable'), 'cbi-button-apply', 'rc-enable-button',
				_('QModem Network enabled successfully'), _('Failed to enable QModem Network')
			));
		} else {
			buttons.push(this.buildRcActionButton(
				'disable', _('Disable'), 'cbi-button-negative', 'rc-disable-button',
				_('QModem Network disabled successfully'), _('Failed to disable QModem Network')
			));
		}

		return buttons;
	},

	renderRcStatusBadges: function(status) {
		if (!status)
			return E('span', { 'class': 'qmodem-muted' }, _('Failed to load status'));
		var enabled = status.enabled === true || status.enabled === 'true';
		var running = status.running === true || status.running === 'true';
		return E('div', { 'class': 'qmodem-btn-group' }, [
			E('span', {
				'class': 'qmodem-badge ' + (enabled ? 'qmodem-badge--success' : 'qmodem-badge--neutral')
			}, enabled ? _('Enabled') : _('Disabled')),
			E('span', {
				'class': 'qmodem-badge ' + (running ? 'qmodem-badge--success' : 'qmodem-badge--warning')
			}, running ? _('Running') : _('Stopped'))
		]);
	},

	render: function() {
		qmodem.ensureStylesheet();
		var m, s, o;

		m = new form.Map('qmodem', _('QModem Configuration'));

		s = m.section(form.NamedSection, 'main', 'main', _('Global Configuration'));

		o = s.option(form.Flag, 'enable_dial', _('Enable Dial (Global)'));
		o.default = '1';
		o.rmempty = false;

		var rcStatus = s.option(form.DummyValue, '_rc_status', _('QModem Network'));
		rcStatus.rawhtml = true;
		rcStatus.cfgvalue = L.bind(function() {
			var status = this.rcStatusData && this.rcStatusData.qmodem_network ? this.rcStatusData.qmodem_network : null;
			return E('div', { 'id': 'rc-status-container' }, [ this.renderRcStatusBadges(status) ]);
		}, this);

		var rcControl = s.option(form.DummyValue, '_rc_control', _('Control'));
		rcControl.rawhtml = true;
		rcControl.cfgvalue = L.bind(function() {
			var status = this.rcStatusData && this.rcStatusData.qmodem_network ? this.rcStatusData.qmodem_network : null;
			return E('div', { 'id': 'rc-control-container', 'class': 'qmodem-btn-group' }, this.renderRcControls(status));
		}, this);

		s = m.section(form.GridSection, 'modem-device', _('Dial Configuration'));
		s.anonymous = false;
		s.addremove = false;
		s.modaltitle = L.bind(function(section_id) {
			var name = uci.get('qmodem', section_id, 'name');
			var alias = uci.get('qmodem', section_id, 'alias');
			return _('Dial Configuration') + ': ' + (alias || name || section_id);
		}, this);

		// CRITICAL form.js guard: table-only columns MUST set modalonly = false;
		// DOM-returning DummyValue columns MUST also set editable = true so CBIGridSection calls opt.render().
		o = s.option(form.DummyValue, '_status_indicator', _('Dial Status'));
		o.rawhtml = true;
		o.editable = true;
		o.modalonly = false;
		o.cfgvalue = L.bind(function(section_id) {
			var result = this.connectionStatusData ? this.connectionStatusData[section_id] : null;
			return E('div', { 'id': 'status-indicator-' + section_id }, [ statusBadge(result) ]);
		}, this);

		o = s.option(form.Flag, 'enable_dial', _('Enable Dial'));
		o.default = '0';
		o.rmempty = false;
		o.editable = true;
		o.modalonly = false;

		o = s.option(form.DummyValue, 'name', _('Modem Model'));
		o.modalonly = false;
		o.cfgvalue = function(section_id) {
			var name = uci.get('qmodem', section_id, 'name') || '';
			return name.toUpperCase();
		};

		o = s.option(form.DummyValue, '_alias_display', _('Modem Alias'));
		o.modalonly = false;
		o.cfgvalue = function(section_id) {
			return uci.get('qmodem', section_id, 'alias') || '-';
		};

		o = s.option(form.DummyValue, 'state', _('State'));
		o.modalonly = false;
		o.cfgvalue = function(section_id) {
			var state = uci.get('qmodem', section_id, 'state');
			return state ? (state === 'enabled' ? _('Enabled') : (state === 'disabled' ? _('Disabled') : _(state.toUpperCase()))) : _('Unknown');
		};

		o = s.option(form.DummyValue, '_dial_log', _('Dial Log'));
		o.rawhtml = true;
		o.editable = true;
		o.modalonly = false;
		o.cfgvalue = L.bind(function(section_id) {
			var enable_dial = uci.get('qmodem', section_id, 'enable_dial');
			if (enable_dial === '0')
				return E('span', { 'class': 'qmodem-muted' }, '-');

			return E('div', { 'class': 'qmodem-btn-group' }, [
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-action',
					'click': ui.createHandlerFn(this, function(sid) {
						this.showDialLogDialog(sid);
					}, section_id)
				}, _('View Log'))
			]);
		}, this);

		o = s.option(form.DummyValue, '_dial_controls', _('Dial Control'));
		o.rawhtml = true;
		o.editable = true;
		o.modalonly = false;
		o.cfgvalue = function(section_id) {
			var enable_dial = uci.get('qmodem', section_id, 'enable_dial');
			if (enable_dial === '0')
				return E('span', { 'class': 'qmodem-muted' }, _('Dial disabled for this modem'));

			return E('div', {
				'class': 'qmodem-btn-group',
				'id': 'dial-controls-' + section_id,
				'data-section': section_id
			}, [ E('span', { 'class': 'qmodem-muted' }, _('Loading...')) ]);
		};

		// ============ Tabbed Modal Configuration (ALL s.taboption MUST set modalonly = true) ============
		s.tab('general', _('General Settings'));
		s.tab('apn_auth', _('APN & Auth'));
		s.tab('ipv6_bridge', _('IPv6 & Bridge'));
		s.tab('at_hooks', _('AT Hooks'));

		// Tab 1: General Settings
		o = s.taboption('general', form.Value, 'alias', _('Modem Alias'));
		o.rmempty = true;
		o.modalonly = true;

		o = s.taboption('general', form.Value, 'metric', _('Metric'));
		o.description = _('The metric value is used to determine the priority of the route. The smaller the value, the higher the priority. Cannot duplicate.');
		o.default = '10';
		o.rmempty = true;
		o.modalonly = true;

		o = s.taboption('general', form.Flag, 'use_ubus', _('Use Ubus'));
		o.default = '1';
		o.rmempty = false;
		o.modalonly = true;

		o = s.taboption('general', form.DynamicList, 'dns_v4', _('IPv4 DNS'));
		o.placeholder = _('If not set, operator-leased IPv4 DNS servers are used.');
		o.datatype = 'ip4addr';
		o.rmempty = true;
		o.modalonly = true;
		o.load = function(section_id) {
			var vals = normalizeDnsList(uci.get('qmodem', section_id, 'dns_v4'));
			if (vals.length)
				return vals;
			if (hasExplicitSplitDns(section_id))
				return [];
			return splitLegacyDns(section_id, false);
		};
		o.write = function(section_id, formvalue) {
			preserveOtherStackAndClearLegacy(section_id, 'dns_v4');
			return form.DynamicList.prototype.write.apply(this, [section_id, formvalue]);
		};
		o.remove = function(section_id) {
			preserveOtherStackAndClearLegacy(section_id, 'dns_v4');
			return form.DynamicList.prototype.remove.apply(this, [section_id]);
		};

		o = s.taboption('general', form.DynamicList, 'dns_v6', _('IPv6 DNS'));
		o.placeholder = _('If not set, operator-leased IPv6 DNS servers are used.');
		o.datatype = 'ip6addr';
		o.rmempty = true;
		o.modalonly = true;
		o.load = function(section_id) {
			var vals = normalizeDnsList(uci.get('qmodem', section_id, 'dns_v6'));
			if (vals.length)
				return vals;
			if (hasExplicitSplitDns(section_id))
				return [];
			return splitLegacyDns(section_id, true);
		};
		o.write = function(section_id, formvalue) {
			preserveOtherStackAndClearLegacy(section_id, 'dns_v6');
			return form.DynamicList.prototype.write.apply(this, [section_id, formvalue]);
		};
		o.remove = function(section_id) {
			preserveOtherStackAndClearLegacy(section_id, 'dns_v6');
			return form.DynamicList.prototype.remove.apply(this, [section_id]);
		};

		o = s.taboption('general', form.Flag, 'do_not_add_dns', _('Do Not modify resolv.conf'));
		o.description = _('quectel-CM will append the DNS server to the resolv.conf file by default. If you do not want to modify the resolv.conf file, please check this option.');
		o.default = '1';
		o.rmempty = false;
		o.modalonly = true;

		// Tab 2: APN & Auth
		o = s.taboption('apn_auth', form.Value, 'pdp_index', _('PDP Context Index'));
		o.rmempty = true;
		o.modalonly = true;

		o = s.taboption('apn_auth', form.ListValue, 'pdp_type', _('PDP Type'));
		o.value('ip', _('IPv4'));
		o.value('ipv6', _('IPv6'));
		o.value('ipv4v6', _('IPv4/IPv6'));
		o.value('ethernet', _('Ethernet'));
		o.default = 'ipv4v6';
		o.rmempty = false;
		o.modalonly = true;

		o = s.taboption('apn_auth', form.Value, 'apn', _('APN'));
		o.placeholder = _('Auto Choose');
		o.rmempty = true;
		o.modalonly = true;
		addApnPresets(o);

		o = s.taboption('apn_auth', form.Value, 'apn2', _('APN') + ' 2');
		o.description = _('If slot 2 config is not set, will use slot 1 config.');
		o.placeholder = _('Auto Choose');
		o.rmempty = true;
		o.modalonly = true;
		addApnPresets(o);

		o = s.taboption('apn_auth', form.Flag, 'force_set_apn', _('Force Set APN'));
		o.description = _('If enabled, the APN will be set even if it matches the current configuration (only works with tom modified version of quectel-cm).');
		o.default = '0';
		o.rmempty = false;
		o.modalonly = true;

		o = s.taboption('apn_auth', form.ListValue, 'auth', _('Authentication Type'));
		o.value('none', _('NONE'));
		o.value('MsChapV2', _('MsChapV2'));
		o.value('pap', 'PAP');
		o.value('chap', 'CHAP');
		o.default = 'none';
		o.rmempty = false;
		o.modalonly = true;

		o = s.taboption('apn_auth', form.Value, 'username', _('PAP/CHAP Username'));
		o.rmempty = true;
		o.modalonly = true;
		o.depends('auth', 'pap');
		o.depends('auth', 'chap');
		o.depends('auth', 'MsChapV2');

		o = s.taboption('apn_auth', form.Value, 'password', _('PAP/CHAP Password'));
		o.password = true;
		o.rmempty = true;
		o.modalonly = true;
		o.depends('auth', 'pap');
		o.depends('auth', 'chap');
		o.depends('auth', 'MsChapV2');

		o = s.taboption('apn_auth', form.Value, 'pincode', _('PIN Code'));
		o.description = _('If the PIN code is not set, leave it blank.');
		o.rmempty = true;
		o.modalonly = true;

		// Tab 3: IPv6 & Bridge
		o = s.taboption('ipv6_bridge', form.Flag, 'en_bridge', _('Bridge Mode'));
		o.description = _('Caution: Only available for Quectel SDX 5G modems.');
		o.default = '0';
		o.rmempty = false;
		o.modalonly = true;

		o = s.taboption('ipv6_bridge', form.Value, 'bridge_port', _('Bridge Port'));
		o.description = _('Device-level bridge port for passthrough. If set, it overrides the slot default bridge port.');
		o.rmempty = true;
		o.modalonly = true;
		if (this.networkInterfaces && this.networkInterfaces.length > 0) {
			this.networkInterfaces.forEach(function(iface) {
				o.value(iface.id, iface.label);
			});
		}

		o = s.taboption('ipv6_bridge', form.Flag, 'donot_nat', _('Do Not NAT (Only for Quectel Modem)'));
		o.description = _('If enabled, will turn off NAT function on Quectel modem.');
		o.default = '0';
		o.rmempty = false;
		o.modalonly = true;

		o = s.taboption('ipv6_bridge', form.Flag, 'ra_master', _('RA Master'));
		o.description = _('Caution: Enabling this option will make it the IPv6 RA Master, and only one interface can be configured as such.');
		o.default = '0';
		o.rmempty = false;
		o.modalonly = true;

		o = s.taboption('ipv6_bridge', form.Flag, 'extend_prefix', _('Extend Prefix'));
		o.description = _('Once checked, the prefix will be applied to the lan zone.');
		o.default = '0';
		o.rmempty = false;
		o.modalonly = true;

		// Tab 4: AT Hooks
		o = s.taboption('at_hooks', form.Value, 'post_init_delay', _('Post Init Delay') + ' ' + _('(beta)'));
		o.description = _('Delay of executing AT command after modem initialization, in seconds.') + ' ' + _('(still in beta)');
		o.placeholder = _('Enter delay in seconds');
		o.default = '0';
		o.datatype = 'uinteger';
		o.rmempty = true;
		o.modalonly = true;

		o = s.taboption('at_hooks', form.DynamicList, 'post_init_at_cmds', _('Post Init AT Commands') + ' ' + _('(beta)'));
		o.description = _('AT commands to execute after modem initialization.') + ' ' + _('(still in beta)');
		o.placeholder = _('Enter AT commands');
		o.rmempty = true;
		o.modalonly = true;

		o = s.taboption('at_hooks', form.Value, 'pre_dial_delay', _('Pre Dial Delay') + ' ' + _('(beta)'));
		o.description = _('Delay of executing AT command before dialing, in seconds.') + ' ' + _('(still in beta)');
		o.placeholder = _('Enter delay in seconds');
		o.default = '0';
		o.datatype = 'uinteger';
		o.rmempty = true;
		o.modalonly = true;

		o = s.taboption('at_hooks', form.DynamicList, 'pre_dial_at_cmds', _('Pre Dial AT Commands') + ' ' + _('(beta)'));
		o.description = _('AT commands to execute before dialing.') + ' ' + _('(still in beta)');
		o.placeholder = _('Enter AT commands');
		o.rmempty = true;
		o.modalonly = true;

		return m.render().then(L.bind(function(rendered) {
			if (rendered && rendered.classList)
				rendered.classList.add('qmodem-view');
			this.startDialStatusPolling();
			this.startStatusIndicatorPolling();
			this.startRcStatusPolling();
			return rendered;
		}, this));
	},

	updateDialControls: function(section_id, isRunning) {
		var container = document.getElementById('dial-controls-' + section_id);
		if (!container)
			return;

		var buttons = [];
		if (isRunning) {
			buttons.push(
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-reset',
					'click': ui.createHandlerFn(this, function(sid) {
						return qmodem.modemHang(sid).then(L.bind(function(result) {
							if (result && result.result && result.result.status === '1') {
								ui.addNotification(null, E('p', _('Hang command sent successfully')), 'info');
								setTimeout(L.bind(function() {
									this.updateDialControlsForSection(sid);
								}, this), 1000);
							} else {
								ui.addNotification(null, E('p', _('Failed to send hang command')), 'error');
							}
						}, this)).catch(function(err) {
							ui.addNotification(null, E('p', _('Error:') + ' ' + (err.message || err)), 'error');
						});
					}, section_id)
				}, _('Hang')),
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-apply',
					'click': ui.createHandlerFn(this, function(sid) {
						return qmodem.modemRedial(sid).then(L.bind(function(result) {
							if (result && result.result && result.result.status === '1') {
								ui.addNotification(null, E('p', _('Redial command sent successfully')), 'info');
								setTimeout(L.bind(function() {
									this.updateDialControlsForSection(sid);
								}, this), 1000);
							} else {
								ui.addNotification(null, E('p', _('Failed to send redial command')), 'error');
							}
						}, this)).catch(function(err) {
							ui.addNotification(null, E('p', _('Error:') + ' ' + (err.message || err)), 'error');
						});
					}, section_id)
				}, _('ReDial'))
			);
		} else {
			buttons.push(
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-action',
					'click': ui.createHandlerFn(this, function(sid) {
						return qmodem.modemDial(sid).then(L.bind(function(result) {
							if (result && result.result && result.result.status === '1') {
								ui.addNotification(null, E('p', _('Dial command sent successfully')), 'info');
								setTimeout(L.bind(function() {
									this.updateDialControlsForSection(sid);
								}, this), 1000);
							} else {
								ui.addNotification(null, E('p', _('Failed to send dial command')), 'error');
							}
						}, this)).catch(function(err) {
							ui.addNotification(null, E('p', _('Error:') + ' ' + (err.message || err)), 'error');
						});
					}, section_id)
				}, _('Dial'))
			);
		}
		dom.content(container, buttons);
	},

	updateDialControlsForSection: function(section_id) {
		return L.resolveDefault(qmodem.getDialStatus(section_id), null).then(L.bind(function(result) {
			if (result && result.running !== undefined) {
				var isRunning = (result.running === 'true' || result.running === true);
				this.updateDialControls(section_id, isRunning);
			}
		}, this));
	},

	updateAllDialControls: function() {
		var self = this;
		var sections = uci.sections('qmodem', 'modem-device');
		var tasks = [];
		sections.forEach(function(section) {
			var enable_dial = uci.get('qmodem', section['.name'], 'enable_dial');
			if (enable_dial !== '0')
				tasks.push(self.updateDialControlsForSection(section['.name']));
		});
		return Promise.all(tasks);
	},

	startDialStatusPolling: function() {
		var lastRun = Date.now();
		this.updateAllDialControls();
		poll.add(L.bind(function() {
			if (Date.now() - lastRun < 2000)
				return Promise.resolve();
			lastRun = Date.now();
			return this.updateAllDialControls();
		}, this), 5);
	},

	updateStatusIndicator: function(section_id) {
		var container = document.getElementById('status-indicator-' + section_id);
		if (!container)
			return Promise.resolve();

		return qmodem.getConnectStatus(section_id).then(L.bind(function(result) {
			if (!this.connectionStatusData)
				this.connectionStatusData = {};
			this.connectionStatusData[section_id] = result;
			dom.content(container, statusBadge(result));
		}, this)).catch(function(err) {
			dom.content(container, E('span', {
				'class': 'qmodem-badge qmodem-badge--warning',
				'title': err.message || String(err)
			}, _('Unknown')));
		});
	},

	updateAllStatusIndicators: function() {
		var self = this;
		var sections = uci.sections('qmodem', 'modem-device');
		return Promise.all(sections.map(function(section) {
			return self.updateStatusIndicator(section['.name']);
		}));
	},

	startStatusIndicatorPolling: function() {
		poll.add(L.bind(function() {
			return this.updateAllStatusIndicators();
		}, this), 5);
	},

	startRcStatusPolling: function() {
		poll.add(L.bind(function() {
			return this.updateRcStatus();
		}, this), 10);
	},

	updateRcStatus: function() {
		var statusContainer = document.getElementById('rc-status-container');
		var controlContainer = document.getElementById('rc-control-container');
		if (!statusContainer || !controlContainer)
			return Promise.resolve();

		return qmodem.rcStatus('qmodem_network').then(L.bind(function(result) {
			this.rcStatusData = result;
			var status = result && result.qmodem_network ? result.qmodem_network : null;
			dom.content(statusContainer, this.renderRcStatusBadges(status));
			dom.content(controlContainer, this.renderRcControls(status));
		}, this)).catch(function(err) {
			dom.content(statusContainer, E('span', { 'class': 'qmodem-muted' },
				_('Error:') + ' ' + (err.message || err)));
		});
	},

	showDialLogDialog: function(section_id) {
		var self = this;
		var name = uci.get('qmodem', section_id, 'name');
		var alias = uci.get('qmodem', section_id, 'alias');
		var title = (alias || name || section_id) + ' - ' + _('Dial Log');
		var loadedLog = '';

		var logContent = E('div', {}, [
			E('div', { 'class': 'spinning' }, _('Loading...'))
		]);

		var downloadBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'disabled': 'disabled',
			'click': function() {
				if (!loadedLog) {
					ui.addNotification(null, E('p', _('No log content to download')), 'warning');
					return;
				}
				var fname = 'dial_log_' + (alias || name || section_id) + '_' +
					new Date().toISOString().replace(/[:.]/g, '-').slice(0, -5) + '.txt';
				var blob = new Blob([loadedLog], { type: 'text/plain' });
				var url = window.URL.createObjectURL(blob);
				var a = document.createElement('a');
				a.href = url;
				a.download = fname;
				document.body.appendChild(a);
				a.click();
				window.setTimeout(function() {
					window.URL.revokeObjectURL(url);
				}, 1000);
				document.body.removeChild(a);
				ui.addNotification(null, E('p', _('Log downloaded successfully')), 'info');
			}
		}, _('Download'));

		var confirmBar = E('div', {
			'class': 'qmodem-dial-log-confirm qmodem-notice qmodem-notice--warning',
			'style': 'display: none;'
		}, [
			E('span', {}, _('Are you sure you want to clear the dial log?')),
			E('div', { 'class': 'qmodem-btn-group' }, [
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-neutral',
					'click': function() {
						confirmBar.style.display = 'none';
					}
				}, _('Cancel')),
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-negative',
					'click': function() {
						qmodem.clearDialLog(section_id).then(function(result) {
							confirmBar.style.display = 'none';
							if (result && result.result && result.result.status === '1') {
								ui.addNotification(null, E('p', _('Log cleared successfully')), 'info');
								loadedLog = '';
								downloadBtn.disabled = true;
								dom.content(logContent, E('div', { 'class': 'qmodem-muted' }, _('No log available')));
							} else {
								ui.addNotification(null, E('p', _('Failed to clear log')), 'error');
							}
						}).catch(function(err) {
							confirmBar.style.display = 'none';
							ui.addNotification(null, E('p', _('Error:') + ' ' + (err.message || err)), 'error');
						});
					}
				}, _('Confirm'))
			])
		]);

		ui.showModal(title, [
			confirmBar,
			logContent,
			E('div', { 'class': 'right qmodem-btn-group' }, [
				downloadBtn,
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-reset',
					'click': function() {
						confirmBar.style.display = '';
					}
				}, _('Clear')),
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-neutral',
					'click': ui.hideModal
				}, _('Close'))
			])
		], 'cbi-modal');

		qmodem.getDialLog(section_id).then(function(result) {
			if (logContent.isConnected === false)
				return;
			if (result && typeof result.log === 'string') {
				if (result.log.trim() === '') {
					loadedLog = '';
					downloadBtn.disabled = true;
					dom.content(logContent, E('div', { 'class': 'qmodem-muted' }, _('No log available')));
				} else {
					loadedLog = result.log;
					downloadBtn.disabled = false;
					var logTa = E('textarea', {
						'class': 'cbi-input-textarea qmodem-dial-log-textarea',
						'readonly': 'readonly',
						'rows': '20'
					});
					logTa.value = result.log;
					dom.content(logContent, logTa);
				}
			} else {
				loadedLog = '';
				downloadBtn.disabled = true;
				dom.content(logContent, E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
					[ _('Failed to load log') ]));
			}
		}).catch(function(err) {
			if (logContent.isConnected === false)
				return;
			loadedLog = '';
			downloadBtn.disabled = true;
			dom.content(logContent, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
				[ _('Error:') + ' ' + (err.message || err) ]));
		});
	}
});
