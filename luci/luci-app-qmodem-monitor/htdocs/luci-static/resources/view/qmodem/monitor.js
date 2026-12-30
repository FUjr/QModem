'use strict';
'require view';
'require form';
'require uci';
'require rpc';
'require ui';
'require dom';
'require fs';

var callInitAction = rpc.declare({
	object: 'luci',
	method: 'setInitAction',
	params: ['name', 'action'],
	expect: { '': {} },
	reject: true
});

var callRcStatus = rpc.declare({
	object: 'rc',
	method: 'list',
	params: ['name'],
	expect: { }
});

var USER_SCRIPTS_PATH = '/usr/share/qmodem/user_scripts';
var MAX_SCRIPT_BYTES = 32768;

function listUserScripts() {
	return fs.list(USER_SCRIPTS_PATH).then(function(entries) {
		return Array.isArray(entries) ? entries.filter(function(e) {
			return e.type === 'file';
		}) : [];
	}).catch(function() {
		return [];
	});
}

function utf8ByteLength(str) {
	if (typeof TextEncoder !== 'undefined')
		return new TextEncoder().encode(str).length;
	return unescape(encodeURIComponent(str)).length;
}

function sanitizeScriptName(rawName) {
	var clean = String(rawName || '').replace(/[^a-zA-Z0-9._-]/g, '_');
	clean = clean.replace(/^\.+/, '');
	if (!clean)
		return '';
	return clean;
}

function methodLabel(method) {
	switch (method) {
	case 'ping': return _('Ping');
	case 'curl': return _('HTTP Request');
	default: return method || '-';
	}
}

function actionLabel(action) {
	switch (action) {
	case 'switch_sim_slot': return _('Switch SIM Slot');
	case 'send_at_commands': return _('Send AT Commands');
	case 'run_scripts': return _('Run Scripts');
	default: return action || '-';
	}
}

function confirmAction(title, body, confirmLabel) {
	return new Promise(function(resolve) {
		var done = false;
		var finish = function(val) {
			if (done) return;
			done = true;
			ui.hideModal();
			resolve(val);
		};
		ui.showModal(title, [
			E('p', {}, [ body ]),
			E('div', { 'class': 'right', 'style': 'display:flex;gap:.5rem;justify-content:flex-end;' }, [
				E('button', { 'type': 'button', 'class': 'btn cbi-button cbi-button-neutral', 'click': function() { finish(false); } }, _('Cancel')),
				E('button', { 'type': 'button', 'class': 'btn cbi-button cbi-button-negative', 'click': function() { finish(true); } }, confirmLabel)
			])
		]);
	});
}

return view.extend({
	load: function() {
		var self = this;
		return Promise.all([
			uci.load('qmodem'),
			L.resolveDefault(callRcStatus('qmodem_monitor'), null),
			listUserScripts()
		]).then(function(results) {
			self.rcStatusData = results[1];
			self.userScripts = results[2] || [];
			return results;
		});
	},

	buildRcButton: function(action, label, btnClass, id, okMsg, failPrefix) {
		var self = this;
		return E('button', {
			'type': 'button',
			'class': 'btn cbi-button ' + btnClass,
			'id': id,
			'click': ui.createHandlerFn(this, function() {
				return callInitAction('qmodem_monitor', action).then(function(res) {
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

	renderRcStatusNodes: function(status) {
		if (!status)
			return E('span', {}, _('Failed to load status'));
		var enabled = status.enabled === true || status.enabled === 'true';
		var running = status.running === true || status.running === 'true';
		return E('div', { 'style': 'display:flex;gap:.5rem;flex-wrap:wrap;align-items:center;' }, [
			E('span', { 'class': 'qmodem-badge ' + (enabled ? 'qmodem-badge--success' : 'qmodem-badge--neutral') }, enabled ? _('Enabled') : _('Disabled')),
			E('span', { 'class': 'qmodem-badge ' + (running ? 'qmodem-badge--success' : 'qmodem-badge--warning') }, running ? _('Running') : _('Stopped'))
		]);
	},

	renderRcControlButtons: function(status) {
		if (!status)
			return [];
		var enabled = status.enabled === true || status.enabled === 'true';
		var running = status.running === true || status.running === 'true';
		var buttons = [];

		if (!running) {
			buttons.push(this.buildRcButton(
				'start', _('Start'), 'cbi-button-action', 'rc-start-button',
				_('Monitor service started successfully'), _('Failed to start monitor')
			));
		} else {
			buttons.push(this.buildRcButton(
				'stop', _('Stop'), 'cbi-button-reset', 'rc-stop-button',
				_('Monitor service stopped successfully'), _('Failed to stop monitor')
			));
			buttons.push(this.buildRcButton(
				'restart', _('Restart'), 'cbi-button-apply', 'rc-restart-button',
				_('Monitor service restarted successfully'), _('Failed to restart monitor')
			));
		}

		if (!enabled) {
			buttons.push(this.buildRcButton(
				'enable', _('Enable'), 'cbi-button-apply', 'rc-enable-button',
				_('Monitor service enabled successfully'), _('Failed to enable monitor')
			));
		} else {
			buttons.push(this.buildRcButton(
				'disable', _('Disable'), 'cbi-button-negative', 'rc-disable-button',
				_('Monitor service disabled successfully'), _('Failed to disable monitor')
			));
		}
		return buttons;
	},

	renderScriptListNodes: function() {
		var self = this;
		var scripts = this.userScripts || [];
		if (scripts.length === 0) {
			return E('em', {}, _('No scripts uploaded yet'));
		}
		return scripts.map(function(script) {
			var fullPath = USER_SCRIPTS_PATH + '/' + script.name;
			return E('div', {
				'class': 'script-item',
				'style': 'display:flex;align-items:center;gap:.5rem;padding:.4rem 0;border-bottom:1px solid var(--border-color,var(--border-color-medium,var(--borderColor,rgba(127,127,127,.25))));'
			}, [
				E('span', { 'style': 'flex:1;font-family:monospace;word-break:break-all;' }, [ fullPath ]),
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-negative',
					'data-script': script.name,
					'click': ui.createHandlerFn(self, function() {
						return confirmAction(
							_('Delete Script'),
							_('Are you sure you want to delete this script?') + ' ' + fullPath,
							_('Delete')
						).then(function(confirmed) {
							if (!confirmed) return;
							return fs.remove(fullPath).then(function() {
								ui.addNotification(null, E('p', {}, [ _('Script deleted successfully:') + ' ' + script.name ]), 'info');
								return listUserScripts();
							}).then(function(updated) {
								self.userScripts = updated;
								self.refreshScriptSuggestions();
								self.updateScriptList();
							}).catch(function(err) {
								ui.addNotification(null, E('p', {}, [ _('Failed to delete script:') + ' ' + (err.message || err) ]), 'error');
							});
						});
					})
				}, _('Delete'))
			]);
		});
	},

	refreshScriptSuggestions: function() {
		if (!this.scriptOption)
			return;
		this.scriptOption.keylist = [];
		this.scriptOption.vallist = [];
		(this.userScripts || []).forEach(L.bind(function(script) {
			this.scriptOption.value(USER_SCRIPTS_PATH + '/' + script.name);
		}, this));
	},

	updateScriptList: function() {
		var listContainer = document.getElementById('user-scripts-list');
		if (!listContainer)
			return;
		dom.content(listContainer, this.renderScriptListNodes());
	},

	updateRcStatus: function() {
		var self = this;
		return L.resolveDefault(callRcStatus('qmodem_monitor'), null).then(function(result) {
			self.rcStatusData = result;
			var status = result && result.qmodem_monitor ? result.qmodem_monitor : null;
			var statusContainer = document.getElementById('rc-status-container');
			if (statusContainer)
				dom.content(statusContainer, self.renderRcStatusNodes(status));
			var controlContainer = document.getElementById('rc-control-container');
			if (controlContainer)
				dom.content(controlContainer, self.renderRcControlButtons(status));
		});
	},

	render: function() {
		var self = this;
		var status = this.rcStatusData && this.rcStatusData.qmodem_monitor ? this.rcStatusData.qmodem_monitor : null;

		var serviceSection = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Global Monitor Settings')),
			E('div', { 'class': 'cbi-section-node' }, [
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Monitor Service')),
					E('div', { 'class': 'cbi-value-field', 'id': 'rc-status-container' }, [
						this.renderRcStatusNodes(status)
					])
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Service Control')),
					E('div', {
						'class': 'cbi-value-field',
						'id': 'rc-control-container',
						'style': 'display:flex;gap:.5rem;flex-wrap:wrap;align-items:center;'
					}, this.renderRcControlButtons(status))
				])
			])
		]);

		var fileInput = E('input', {
			'type': 'file',
			'id': 'script-file-input',
			'accept': '.sh,.py,.lua'
		});
		var uploadBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'id': 'upload-script-btn',
			'click': ui.createHandlerFn(this, function() {
				var file = fileInput.files && fileInput.files[0];
				if (!file) {
					ui.addNotification(null, E('p', _('Please select a file to upload')), 'error');
					return;
				}
				var validExtensions = ['.sh', '.py', '.lua'];
				var lowerName = file.name.toLowerCase();
				if (!validExtensions.some(function(ext) { return lowerName.endsWith(ext); })) {
					ui.addNotification(null, E('p', _('Invalid file type. Only .sh, .py, and .lua files are allowed.')), 'error');
					return;
				}
				var sanitizedName = sanitizeScriptName(file.name);
				if (!sanitizedName || !validExtensions.some(function(ext) { return sanitizedName.toLowerCase().endsWith(ext); })) {
					ui.addNotification(null, E('p', _('Invalid script filename.')), 'error');
					return;
				}
				if (file.size > MAX_SCRIPT_BYTES) {
					ui.addNotification(null, E('p', _('Script exceeds maximum size of 32 KB.')), 'error');
					return;
				}

				return new Promise(function(resolve, reject) {
					var reader = new FileReader();
					reader.onload = function(e) { resolve(String(e.target.result || '')); };
					reader.onerror = function() { reject(new Error(_('Failed to read selected file.'))); };
					reader.readAsText(file);
				}).then(function(content) {
					// Validate BEFORE calling fs.remove() so invalid uploads never wipe existing scripts.
					if (utf8ByteLength(content) > MAX_SCRIPT_BYTES)
						throw new Error(_('Script exceeds maximum size of 32 KB.'));
					if (content.indexOf('\0') !== -1)
						throw new Error(_('Binary files containing NUL bytes are not allowed.'));

					var destPath = USER_SCRIPTS_PATH + '/' + sanitizedName;
					return fs.remove(destPath).catch(function() {}).then(function() {
						return fs.write(destPath, content, 493);
					}).then(function() {
						fileInput.value = '';
						ui.addNotification(null, E('p', {}, [ _('Script uploaded successfully:') + ' ' + sanitizedName ]), 'info');
						return listUserScripts();
					}).then(function(scripts) {
						self.userScripts = scripts;
						self.refreshScriptSuggestions();
						self.updateScriptList();
					});
				}).catch(function(err) {
					ui.addNotification(null, E('p', {}, [ _('Failed to upload script:') + ' ' + (err.message || err) ]), 'error');
				});
			})
		}, _('Upload'));

		var scriptSection = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('User Scripts Management')),
			E('div', { 'class': 'cbi-section-node' }, [
				E('div', {
					'class': 'qmodem-notice qmodem-notice--warning'
				}, [
					E('p', { 'style': 'margin:0;' }, [
						E('strong', {}, _('Security Warning') + ': '),
						_('User scripts run with root privileges. Only upload scripts from trusted sources. Malicious scripts can damage your system or compromise security. Review script contents before uploading.')
					])
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title', 'for': 'script-file-input' }, _('Upload Script')),
					E('div', { 'class': 'cbi-value-field' }, [
						E('div', { 'style': 'display:flex;gap:.5rem;flex-wrap:wrap;align-items:center;' }, [
							fileInput,
							uploadBtn
						]),
						E('div', { 'class': 'cbi-value-description' },
							_('Scripts will be uploaded to %s. Allowed types: .sh, .py, .lua (max 32 KB).').format(USER_SCRIPTS_PATH))
					])
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Uploaded Scripts')),
					E('div', { 'class': 'cbi-value-field', 'id': 'user-scripts-list' },
						this.renderScriptListNodes())
				])
			])
		]);

		// Single form.Map without duplicate title/NamedSection so View.addFooter() works cleanly.
		var m = new form.Map('qmodem');
		var s = m.section(form.GridSection, 'modem-device', _('Modem Monitor Configuration'));
		s.anonymous = false;
		s.addremove = false;
		s.modaltitle = function(section_id) {
			var name = uci.get('qmodem', section_id, 'name');
			var alias = uci.get('qmodem', section_id, 'alias');
			return _('Monitor Configuration') + ': ' + (alias || name || section_id);
		};

		var o = s.option(form.DummyValue, 'name', _('Modem'));
		o.modalonly = false;
		o.cfgvalue = function(section_id) {
			var name = uci.get('qmodem', section_id, 'name') || '';
			var alias = uci.get('qmodem', section_id, 'alias');
			return alias ? alias + ' (' + name + ')' : name;
		};

		o = s.option(form.Flag, 'monitor_enabled', _('Enable'));
		o.default = '0';
		o.rmempty = false;
		o.editable = true;

		o = s.option(form.DummyValue, '_monitor_method_display', _('Method'));
		o.modalonly = false;
		o.cfgvalue = function(section_id) {
			var method = uci.get('qmodem', section_id, 'monitor_method');
			return method ? methodLabel(method) : '-';
		};

		o = s.option(form.DummyValue, '_monitor_action_display', _('Actions'));
		o.modalonly = false;
		o.cfgvalue = function(section_id) {
			var actions = uci.get('qmodem', section_id, 'monitor_action');
			if (!actions) return '-';
			if (!Array.isArray(actions)) actions = [actions];
			return actions.map(actionLabel).join(', ');
		};

		o = s.option(form.ListValue, 'monitor_method', _('Monitor Method'));
		o.modalonly = true;
		o.default = 'ping';
		o.value('ping', _('Ping'));
		o.value('curl', _('HTTP Request'));
		o.description = _('Ping or HTTP request to check connectivity.');

		o = s.option(form.ListValue, 'monitor_ping_type', _('Ping Type'));
		o.modalonly = true;
		o.value('ip', _('IP Address / Domain'));
		o.value('gateway', _('Gateway'));
		o.value('dns', _('DNS Server'));
		o.default = 'gateway';
		o.depends('monitor_method', 'ping');

		o = s.option(form.Value, 'monitor_ping_dest', _('Target IP / Domain'));
		o.modalonly = true;
		o.datatype = 'host';
		o.placeholder = '8.8.8.8 or www.example.com';
		o.description = _('Enter an IP address or domain name. Note: Using a domain name may cause false disconnection detection if DNS resolution fails.');
		o.depends({ 'monitor_method': 'ping', 'monitor_ping_type': 'ip' });

		o = s.option(form.ListValue, 'monitor_ping_ip_version', _('IP Version'));
		o.modalonly = true;
		o.value('4', 'IPv4');
		o.value('6', 'IPv6');
		o.default = '4';
		o.depends({ 'monitor_method': 'ping', 'monitor_ping_type': 'gateway' });
		o.depends({ 'monitor_method': 'ping', 'monitor_ping_type': 'dns' });

		o = s.option(form.Value, 'monitor_http_url', _('URL'));
		o.modalonly = true;
		o.placeholder = 'http://www.example.com';
		o.default = 'http://www.baidu.com';
		o.depends('monitor_method', 'curl');

		o = s.option(form.Value, 'monitor_interval', _('Check Interval (seconds)'));
		o.modalonly = true;
		o.datatype = 'range(5,3600)';
		o.default = '15';
		o.placeholder = '15';

		o = s.option(form.Value, 'monitor_threshold', _('Failure Threshold'));
		o.modalonly = true;
		o.datatype = 'range(1,100)';
		o.default = '3';
		o.placeholder = '3';
		o.description = _('Number of consecutive failures before triggering actions');

		o = s.option(form.MultiValue, 'monitor_action', _('Actions'));
		o.modalonly = true;
		o.value('switch_sim_slot', _('Switch SIM Slot'));
		o.value('send_at_commands', _('Send AT Commands'));
		o.value('run_scripts', _('Run Scripts'));
		o.description = _('Actions to perform when monitor threshold is reached');

		o = s.option(form.DynamicList, 'at_command', _('AT Commands'));
		o.modalonly = true;
		o.placeholder = 'AT+CFUN=1,1';
		o.description = _('AT commands to send when action is triggered');
		o.depends({ 'monitor_action': /send_at_commands/ });

		o = s.option(form.DynamicList, 'script', _('Script Paths'));
		o.modalonly = true;
		o.placeholder = '/usr/share/qmodem/user_scripts/my_script.sh';
		o.description = _('Scripts to execute when action is triggered. You can upload scripts in the User Scripts Management section above.');
		o.depends({ 'monitor_action': /run_scripts/ });
		this.scriptOption = o;
		this.refreshScriptSuggestions();

		return m.render().then(function(mapNode) {
			if (typeof document !== 'undefined' && document.head && !document.querySelector('link[data-qmodem-css="1"]')) {
				var link = document.createElement('link');
				link.rel = 'stylesheet';
				link.href = L.resource('qmodem/qmodem-next.css');
				link.setAttribute('data-qmodem-css', '1');
				document.head.appendChild(link);
			}
			return E('div', { 'class': 'cbi-map qmodem-view' }, [
				E('h2', { 'name': 'content' }, _('QModem Monitor Configuration')),
				E('div', { 'class': 'cbi-map-descr' }, _('Configure monitoring methods and actions for modem connectivity.')),
				serviceSection,
				scriptSection,
				mapNode
			]);
		});
	}
});
