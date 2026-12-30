'use strict';
'require view';
'require form';
'require uci';
'require ui';
'require qmodem.qmodem as qmodem';

var ALLOWED_CUSTOM_PREFIXES = [
	'/usr/share/sms_forwarder/',
	'/etc/sms_forwarder/',
	'/etc/qmodem/'
];

function apiTypeLabel(apiType) {
	switch (apiType) {
		case 'tgbot': return _('Telegram Bot');
		case 'webhook': return _('Webhook');
		case 'serverchan': return _('ServerChan');
		case 'pushdeer': return _('PushDeer');
		case 'feishu': return _('Feishu Bot');
		case 'sip': return _('SIP Message');
		case 'custom': return _('Custom Script');
		default: return apiType;
	}
}

return view.extend({
	load: function() {
		qmodem.ensureStylesheet();
		return Promise.all([
			uci.load('sms_forwarder'),
			qmodem.getModemSections()
		]);
	},

	render: function(data) {
		qmodem.ensureStylesheet();
		var modems = data[1] || [];
		var m, s, o;

		m = new form.Map('sms_forwarder', _('SMS Forwarder Configuration'),
			_('Configure SMS forwarding to various notification services'));
		this.map = m;

		s = m.section(form.NamedSection, 'sms_forward', 'sms_forward', _('Global Settings'));

		o = s.option(form.Flag, 'enable', _('Enable SMS Forwarder'));
		o.default = '0';
		o.rmempty = false;

		o = s.option(form.ListValue, 'log_level', _('Log Level'));
		o.value('error', _('Error'));
		o.value('warn', _('Warning'));
		o.value('info', _('Info'));
		o.value('debug', _('Debug'));
		o.default = 'info';

		s = m.section(form.GridSection, 'sms_forward_instance', _('Forward Instances'),
			_('Configure SMS forwarding instances for different modems and services'));

		s.addremove = true;
		s.anonymous = true;
		s.sortable = true;

		o = s.option(form.Flag, 'enable', _('Enable'));
		o.default = '0';
		o.editable = true;

		o = s.option(form.ListValue, 'modem_cfg', _('Modem Config'));
		o.rmempty = false;
		modems.forEach(function(modem) {
			var label = modem.displayName || modem.name || modem.id;
			if (!modem.enabled)
				label += ' (' + _('Disabled') + ')';
			o.value(modem.id, label);
		});

		o = s.option(form.Value, 'poll_interval', _('Poll Interval (seconds)'));
		o.datatype = 'range(5,600)';
		o.default = '30';
		o.placeholder = '30';

		o = s.option(form.ListValue, 'api_type', _('API Type'));
		o.value('tgbot', _('Telegram Bot'));
		o.value('webhook', _('Webhook'));
		o.value('serverchan', _('ServerChan'));
		o.value('pushdeer', _('PushDeer'));
		o.value('feishu', _('Feishu Bot'));
		o.value('sip', _('SIP Message'));
		o.value('custom', _('Custom Script'));
		o.default = 'webhook';

		o = s.option(form.Button, '_configure', _('Configure'));
		o.inputtitle = _('Configure API');
		o.inputstyle = 'apply';
		o.editable = true;
		o.modalonly = false;
		o.write = function() {};
		o.remove = function() {};
		o.onclick = L.bind(function(ev, section_id) {
			if (this.map && this.map.readonly)
				return;
			this.showConfigModal(section_id);
		}, this);

		return m.render().then(function(rendered) {
			if (rendered && rendered.classList)
				rendered.classList.add('qmodem-view');
			return rendered;
		});
	},

	showConfigModal: function(section_id) {
		var self = this;
		var api_type = uci.get('sms_forwarder', section_id, 'api_type') || 'webhook';
		var api_config_str = uci.get('sms_forwarder', section_id, 'api_config') || '{}';
		var api_config = {};

		try {
			api_config = JSON.parse(api_config_str) || {};
		} catch (e) {
			api_config = {};
		}

		var modalBody = [];
		var inputs = {};
		var modalAlert = E('div', {});

		function buildSecretField(value, placeholder) {
			var input = E('input', {
				'type': 'password',
				'autocomplete': 'off',
				'class': 'cbi-input-text',
				'value': value || '',
				'placeholder': placeholder || ''
			});
			var toggleBtn = E('button', {
				'type': 'button',
				'class': 'btn cbi-button cbi-button-neutral',
				'click': function(ev) {
					ev.preventDefault();
					var showing = input.type === 'text';
					input.type = showing ? 'password' : 'text';
					toggleBtn.textContent = showing ? _('Show') : _('Hide');
				}
			}, [ _('Show') ]);
			return {
				input: input,
				node: E('div', { 'class': 'qmodem-actions-inline', 'style': 'flex-wrap:nowrap;' }, [ input, toggleBtn ])
			};
		}

		function showModalError(msg) {
			modalAlert.replaceChildren(E('div', { 'class': 'qmodem-notice qmodem-notice--error' }, [ msg ]));
		}

		modalBody.push(modalAlert);
		modalBody.push(E('div', { 'class': 'qmodem-notice qmodem-notice--info' }, [
			E('p', {}, [ _('Configure the API settings for %s').format(apiTypeLabel(api_type)) ])
		]));

		if (api_type === 'tgbot') {
			var tgSecret = buildSecretField(api_config.bot_token, '123456:ABC-DEF1234ghIkl');
			inputs.bot_token = tgSecret.input;
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Bot Token')),
				E('div', { 'class': 'cbi-value-field' }, [ tgSecret.node ])
			]));
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Chat ID')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.chat_id = E('input', {
						'type': 'text',
						'class': 'cbi-input-text',
						'value': api_config.chat_id || '',
						'placeholder': '123456789'
					})
				])
			]));
		} else if (api_type === 'webhook') {
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Webhook URL')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.webhook_url = E('input', {
						'type': 'text',
						'class': 'cbi-input-text',
						'value': api_config.webhook_url || '',
						'placeholder': 'https://example.com/webhook'
					}),
					E('div', { 'class': 'cbi-value-description' },
						_('Supports placeholders: {SENDER}, {CONTENT}, {TIME}'))
				])
			]));
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Request Method')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.request_method = E('select', { 'class': 'cbi-input-select' }, [
						E('option', { 'value': 'GET', 'selected': (api_config.request_method === 'GET' || !api_config.request_method) ? 'selected' : null }, 'GET'),
						E('option', { 'value': 'POST', 'selected': (api_config.request_method === 'POST') ? 'selected' : null }, 'POST')
					])
				])
			]));
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Message Format (optional)')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.format = E('input', {
						'type': 'text',
						'class': 'cbi-input-text',
						'value': api_config.format || '',
						'placeholder': '{"sender":"{SENDER}","time":"{TIME}","content":"{CONTENT}"}'
					}),
					E('div', { 'class': 'cbi-value-description' },
						_('Custom format using placeholders: {SENDER}, {CONTENT}, {TIME}'))
				])
			]));
			inputs.headers = E('textarea', {
				'class': 'cbi-input-textarea',
				'rows': '3',
				'placeholder': 'Authorization: Bearer token'
			});
			inputs.headers.value = api_config.headers || '';
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Headers (optional)')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.headers,
					E('div', { 'class': 'cbi-value-description' },
						_('HTTP headers, one per line'))
				])
			]));
		} else if (api_type === 'serverchan') {
			var scSecret = buildSecretField(api_config.token, 'SCT123456TCxyz... / sctp123t... / scx-123-...');
			inputs.token = scSecret.input;
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Token')),
				E('div', { 'class': 'cbi-value-field' }, [
					scSecret.node,
					E('div', { 'class': 'cbi-value-description' },
						_('ServerChan SendKey (Turbo SCT..., SC3 sctp..., or Max scx-...)'))
				])
			]));
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Channel (optional)')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.channel = E('input', {
						'type': 'text',
						'class': 'cbi-input-text',
						'value': api_config.channel || '',
						'placeholder': '9|66'
					}),
					E('div', { 'class': 'cbi-value-description' },
						_('Message channel, use | to separate multiple channels'))
				])
			]));
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Hide IP')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.noip = E('input', {
						'type': 'checkbox',
						'checked': (api_config.noip === '1' || api_config.noip === true) ? 'checked' : null
					})
				])
			]));
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('OpenID (optional)')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.openid = E('input', {
						'type': 'text',
						'class': 'cbi-input-text',
						'value': api_config.openid || '',
						'placeholder': 'openid1,openid2'
					}),
					E('div', { 'class': 'cbi-value-description' },
						_('OpenID for message forwarding, use comma to separate multiple IDs'))
				])
			]));
		} else if (api_type === 'pushdeer') {
			var pdSecret = buildSecretField(api_config.pushkey || api_config.push_key || '', 'PDU123456T...');
			inputs.pushkey = pdSecret.input;
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Push Key')),
				E('div', { 'class': 'cbi-value-field' }, [
					pdSecret.node,
					E('div', { 'class': 'cbi-value-description' },
						_('PushDeer Push Key from http://pushdeer.com'))
				])
			]));
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Server (optional)')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.server = E('input', {
						'type': 'text',
						'class': 'cbi-input-text',
						'value': api_config.server || api_config.endpoint || '',
						'placeholder': 'https://api2.pushdeer.com'
					}),
					E('div', { 'class': 'cbi-value-description' },
						_('Custom PushDeer API endpoint, leave empty to use default'))
				])
			]));
		} else if (api_type === 'feishu') {
			var fsSecret = buildSecretField(api_config.webhook_url || api_config.webhook_key || '', 'https://open.feishu.cn/open-apis/bot/v2/hook/xxxxx');
			inputs.webhook_url = fsSecret.input;
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Webhook URL')),
				E('div', { 'class': 'cbi-value-field' }, [
					fsSecret.node,
					E('div', { 'class': 'cbi-value-description' },
						_('Feishu webhook URL from your bot configuration'))
				])
			]));
		} else if (api_type === 'sip') {
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('SIP Direction')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.direction = E('select', { 'class': 'cbi-input-select' }, [
						E('option', { 'value': 'outbound', 'selected': (api_config.direction !== 'inbound') ? 'selected' : null }, _('Outbound')),
						E('option', { 'value': 'inbound', 'selected': (api_config.direction === 'inbound') ? 'selected' : null }, _('Inbound'))
					])
				])
			]));
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Recipient URI')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.recipient_uri = E('input', {
						'type': 'text',
						'class': 'cbi-input-text',
						'value': api_config.recipient_uri || '',
						'placeholder': 'sip:sms@example.invalid'
					}),
					E('div', { 'class': 'cbi-value-description' },
						_('Target SIP URI for forwarded SMS MESSAGE requests.'))
				])
			]));
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('SIP Group (optional)')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.group = E('input', {
						'type': 'text',
						'class': 'cbi-input-text',
						'value': api_config.group || '',
						'placeholder': ''
					})
				])
			]));
		} else if (api_type === 'custom') {
			modalBody.push(E('div', { 'class': 'cbi-value' }, [
				E('label', { 'class': 'cbi-value-title' }, _('Script Path')),
				E('div', { 'class': 'cbi-value-field' }, [
					inputs.script_path = E('input', {
						'type': 'text',
						'class': 'cbi-input-text',
						'value': api_config.script_path || '',
						'placeholder': '/usr/share/sms_forwarder/sms_forward_custom.sh'
					}),
					E('div', { 'class': 'cbi-value-description' },
						_('Allowed directories: %s. Script receives SMS_SENDER, SMS_TIME, SMS_CONTENT environment variables.').format(ALLOWED_CUSTOM_PREFIXES.join(', ')))
				])
			]));
		}

		ui.showModal(_('Configure API Settings'), [
			E('div', { 'class': 'cbi-section' }, modalBody),
			E('div', { 'class': 'right qmodem-btn-group' }, [
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-neutral',
					'click': ui.hideModal
				}, _('Cancel')),
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-positive',
					'click': function() {
						self.saveApiConfig(section_id, api_type, inputs, api_config, showModalError);
					}
				}, _('Save'))
			])
		]);
	},

	saveApiConfig: function(section_id, api_type, inputs, existingConfig, showModalError) {
		var config = {};
		var reportErr = showModalError || function(msg) {
			ui.addNotification(null, E('p', {}, [ msg ]), 'warning');
		};

		if (api_type === 'tgbot') {
			config.bot_token = inputs.bot_token.value.trim();
			config.chat_id = inputs.chat_id.value.trim();
		} else if (api_type === 'webhook') {
			config.webhook_url = inputs.webhook_url.value.trim();
			config.request_method = inputs.request_method.value;
			if (inputs.format.value.trim())
				config.format = inputs.format.value.trim();
			if (inputs.headers.value.trim())
				config.headers = inputs.headers.value.trim();
		} else if (api_type === 'serverchan') {
			config.token = inputs.token.value.trim();
			if (inputs.channel.value.trim())
				config.channel = inputs.channel.value.trim();
			config.noip = inputs.noip.checked ? '1' : '0';
			if (inputs.openid.value.trim())
				config.openid = inputs.openid.value.trim();
		} else if (api_type === 'pushdeer') {
			config.pushkey = inputs.pushkey.value.trim();
			if (inputs.server.value.trim())
				config.server = inputs.server.value.trim();
		} else if (api_type === 'feishu') {
			config.webhook_url = inputs.webhook_url.value.trim();
		} else if (api_type === 'sip') {
			config = Object.assign({}, existingConfig || {});
			config.direction = inputs.direction.value === 'inbound' ? 'inbound' : 'outbound';
			config.recipient_uri = inputs.recipient_uri.value.trim();
			if (!config.recipient_uri) {
				reportErr(_('Recipient URI is required for SIP forwarding.'));
				return;
			}
			var grp = inputs.group.value.trim();
			if (grp)
				config.group = grp;
			else
				delete config.group;
		} else if (api_type === 'custom') {
			var scriptPath = inputs.script_path.value.trim();
			var allowed = ALLOWED_CUSTOM_PREFIXES.some(function(prefix) {
				return scriptPath.indexOf(prefix) === 0;
			}) && scriptPath.indexOf('..') === -1;
			if (!allowed) {
				reportErr(_('Custom script path must reside under: %s').format(ALLOWED_CUSTOM_PREFIXES.join(', ')));
				return;
			}
			config.script_path = scriptPath;
		} else {
			config = Object.assign({}, existingConfig || {});
		}

		var config_str = JSON.stringify(config);
		if (!this.map) {
			uci.set('sms_forwarder', section_id, 'api_config', config_str);
			ui.hideModal();
			return;
		}

		// Save via form.Map so modal stays open on failure and UI changes track cleanly
		this.map.save(function() {
			uci.set('sms_forwarder', section_id, 'api_config', config_str);
		}, true).then(function() {
			ui.hideModal();
			ui.addNotification(null, E('p', {}, [ _('API configuration saved. Remember to save & apply changes.') ]), 'info');
		}).catch(function(err) {
			reportErr(_('Failed to save API configuration: %s').format(err.message || err));
		});
	}
});
