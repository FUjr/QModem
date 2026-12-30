'use strict';
'require view';
'require poll';
'require ui';
'require dom';
'require qmodem.qmodem as qmodem';
'require qmodem.sms as smsService';
'require qmodem.sms-address as smsAddress';

function readStoragePref(key, fallback) {
	try {
		var val = window.localStorage.getItem(key);
		if (val === 'true') return true;
		if (val === 'false') return false;
	} catch (e) {}
	return fallback;
}

function writeStoragePref(key, val) {
	try {
		window.localStorage.setItem(key, val ? 'true' : 'false');
	} catch (e) {}
}

function formatOffsetLabel() {
	var mins = -new Date().getTimezoneOffset();
	var sign = mins >= 0 ? '+' : '-';
	var abs = Math.abs(mins);
	var h = Math.floor(abs / 60);
	var m = abs % 60;
	return 'UTC' + sign + h + (m ? ':' + String(m).padStart(2, '0') : '');
}

function safeDecode(raw) {
	if (!raw)
		return null;
	try {
		return decodeURIComponent(raw);
	} catch (e) {
		return raw;
	}
}

function getQueryModem() {
	try {
		var params = new URLSearchParams(window.location.search || '');
		return params.get('modem') || '';
	} catch (e) {
		var m = String(window.location.search || '').match(/[?&]modem=([^&#]+)/);
		return m ? safeDecode(m[1]) : '';
	}
}

return view.extend({
	getUtcOffsetSetting: function(type) {
		return readStoragePref('qmodem_sms_utc_offset_' + type, type === 'received');
	},

	setUtcOffsetSetting: function(type, enabled) {
		writeStoragePref('qmodem_sms_utc_offset_' + type, enabled);
	},

	adjustTimestampForUtcOffset: function(timestamp, type) {
		if (this.getUtcOffsetSetting(type)) {
			return timestamp + (new Date().getTimezoneOffset() * 60);
		}
		return timestamp;
	},

	load: function() {
		qmodem.ensureStylesheet();
		var pathStr = window.location.pathname || '';
		var hashStr = window.location.hash || '';
		var match = pathStr.match(/\/conversation\/([^\/\?#]+)/) || hashStr.match(/\/conversation\/([^\/\?#]+)/);
		var contact = match ? safeDecode(match[1]) : null;
		var requestedModem = getQueryModem();

		return Promise.all([
			L.resolveDefault(smsService.getModems(), []),
			L.resolveDefault(qmodem.getModemSections(), []),
			Promise.resolve(contact),
			Promise.resolve(requestedModem)
		]);
	},

	render: function(loadResult) {
		qmodem.ensureStylesheet();
		var self = this;
		var smsModems = loadResult[0] || [];
		var sectionMap = {};
		(loadResult[1] || []).forEach(function(m) {
			sectionMap[m.id] = m;
		});
		var contact = loadResult[2];
		var requestedModem = loadResult[3];

		if (!contact) {
			return E('div', { 'class': 'cbi-map qmodem-view' }, [
				E('h2', { 'name': 'content' }, _('SMS Conversation')),
				E('div', { 'class': 'qmodem-notice qmodem-notice--error' }, _('Invalid contact')),
				E('div', { 'class': 'qmodem-btn-group' }, [
					E('a', {
						'class': 'btn cbi-button cbi-button-neutral',
						'href': L.url('admin/modem/qmodem/sms')
					}, '← ' + _('Back to Conversations'))
				])
			]);
		}

		var modems = smsModems.filter(function(m) { return m.enabled; }).map(function(m) {
			var sec = sectionMap[m.id];
			return Object.assign({}, m, {
				displayName: (sec && sec.displayName) || m.name || m.id
			});
		});

		if (modems.length === 0) {
			return E('div', { 'class': 'cbi-map qmodem-view' }, [
				E('h2', { 'name': 'content' }, _('SMS Conversation')),
				E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
					_('No modems configured or all modems are disabled.'))
			]);
		}

		this.reqSeq = 0;
		this.lastSig = '';
		this.hasLoaded = false;
		this.lastFetchAt = 0;

		var initialModem = modems.some(function(m) { return m.id === requestedModem; })
			? requestedModem : modems[0].id;
		var tzLabel = formatOffsetLabel();

		var container = E('div', { 'class': 'cbi-map qmodem-view' });
		container.appendChild(E('h2', { 'name': 'content' },
			[ _('Conversation with %s').format(smsService.formatPhoneNumber(contact)) ]));

		var backBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-neutral',
			'click': function(ev) {
				ev.preventDefault();
				window.location.href = L.url('admin/modem/qmodem/sms') +
					'?modem=' + encodeURIComponent(topbar.select.value);
			}
		}, '← ' + _('Back'));

		var topbar = qmodem.createModemTopbar(modems, {
			selectId: 'sms_modem_selector',
			selectedId: initialModem,
			rightChildren: [ backBtn ]
		});
		container.appendChild(topbar.bar);

		var messagesArea = E('div', {
			'id': 'sms-messages-area',
			'class': 'sms-messages-area'
		}, [ E('div', { 'class': 'spinning' }, _('Loading messages...')) ]);
		container.appendChild(E('div', { 'class': 'cbi-section' }, [
			E('div', { 'class': 'cbi-section-node qmodem-sms-thread-body' }, [ messagesArea ])
		]));

		var selectedModem = topbar.select.value;
		this.replyModem = selectedModem;
		this.replyRecipient = contact;

		var replyForm = this.createReplyForm(contact, selectedModem, messagesArea, topbar.select);
		container.appendChild(replyForm);

		var timezoneReceivedCheckbox = E('input', {
			'type': 'checkbox',
			'id': 'sms_utc_offset_received_checkbox',
			'checked': self.getUtcOffsetSetting('received') ? 'checked' : null
		});
		var timezoneSentCheckbox = E('input', {
			'type': 'checkbox',
			'id': 'sms_utc_offset_sent_checkbox',
			'checked': self.getUtcOffsetSetting('sent') ? 'checked' : null
		});
		container.appendChild(E('details', { 'class': 'cbi-section qmodem-collapsible' }, [
			E('summary', {}, _('Timestamp Display Settings')),
			E('div', { 'class': 'qmodem-collapsible-body' }, [
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title', 'for': 'sms_utc_offset_received_checkbox' }, _('Received SMS Time Correction')),
					E('div', { 'class': 'cbi-value-field' }, [
						E('label', { 'for': 'sms_utc_offset_received_checkbox', 'class': 'qmodem-option-row' }, [
							timezoneReceivedCheckbox,
							E('span', {}, _('Correct received SMS timestamps using local timezone (%s, default on)').format(tzLabel))
						]),
						E('div', { 'class': 'cbi-value-description' },
							_('Some modems report SMSC local wall-clock time without timezone; keep enabled if received SMS appear ahead by your timezone offset (e.g. +8h in UTC+8).'))
					])
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title', 'for': 'sms_utc_offset_sent_checkbox' }, _('Sent SMS Time Correction')),
					E('div', { 'class': 'cbi-value-field' }, [
						E('label', { 'for': 'sms_utc_offset_sent_checkbox', 'class': 'qmodem-option-row' }, [
							timezoneSentCheckbox,
							E('span', {}, _('Apply local timezone offset to sent SMS (%s, default off)').format(tzLabel))
						]),
						E('div', { 'class': 'cbi-value-description' },
							_('Sent SMS normally use the router UTC clock; only enable if sent timestamps appear shifted by one timezone offset.'))
					])
				])
			])
		]));

		topbar.select.addEventListener('change', function() {
			self.replyModem = topbar.select.value;
			self.replyRecipient = contact;
			self.lastSig = '';
			self.hasLoaded = false;
			self.replyAddress.load();
			dom.content(messagesArea, E('div', { 'class': 'spinning' }, [ _('Loading...') ]));
			self.loadConversation(messagesArea, topbar.select.value, contact, ++self.reqSeq, false);
		});

		timezoneReceivedCheckbox.addEventListener('change', function() {
			self.setUtcOffsetSetting('received', timezoneReceivedCheckbox.checked);
			self.lastSig = '';
			self.loadConversation(messagesArea, topbar.select.value, contact, ++self.reqSeq, false);
		});

		timezoneSentCheckbox.addEventListener('change', function() {
			self.setUtcOffsetSetting('sent', timezoneSentCheckbox.checked);
			self.lastSig = '';
			self.loadConversation(messagesArea, topbar.select.value, contact, ++self.reqSeq, false);
		});

		// Explicit initial load surfaces errors immediately; persistent 5s poll skips tick-0 duplicate.
		this.loadConversation(messagesArea, selectedModem, contact, ++this.reqSeq, false);
		poll.add(function() {
			if (Date.now() - self.lastFetchAt < 1500)
				return Promise.resolve();
			return self.loadConversation(messagesArea, topbar.select.value, contact, self.reqSeq, true);
		}, 5);

		return container;
	},

	createReplyForm: function(contact, configSection, messagesArea, select) {
		var self = this;
		var sectionNode = E('div', { 'class': 'cbi-section-node' });
		this.replyAddress = smsAddress.create(
			function() { return self.replyRecipient || contact; },
			function() { return select ? select.value : configSection; }
		);
		sectionNode.appendChild(this.replyAddress.node);

		var textarea = E('textarea', {
			'id': 'sms-reply-text',
			'class': 'cbi-input-textarea',
			'rows': '3',
			'placeholder': _('Enter your message here...')
		});
		var counter = E('span', { 'id': 'sms-char-counter', 'class': 'qmodem-muted' }, '0 / 70 (UCS-2)');

		var sendBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-save',
			'click': function(ev) {
				ev.preventDefault();
				var currentModem = select ? select.value : configSection;
				self.sendMessage(textarea, contact, currentModem, messagesArea, sendBtn, select);
			}
		}, _('Send'));

		var clearBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-reset',
			'click': function(ev) {
				ev.preventDefault();
				textarea.value = '';
				textarea.dispatchEvent(new Event('input'));
			}
		}, _('Clear'));

		textarea.addEventListener('input', function() {
			var stats = smsService.countUcs2Parts(textarea.value);
			var text = stats.units + ' / ' + stats.limit;
			if (stats.parts > 1)
				text += ' ' + _('(%d parts)').format(stats.parts);
			counter.textContent = text + ' (UCS-2)';
			if (stats.tooLong) {
				counter.className = 'sms-counter--error';
				sendBtn.disabled = true;
			} else if (stats.parts > 1) {
				counter.className = 'sms-counter--warn';
				sendBtn.disabled = false;
			} else {
				counter.className = 'qmodem-muted';
				sendBtn.disabled = false;
			}
		});

		sectionNode.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title', 'for': 'sms-reply-text' }, _('Message')),
			E('div', { 'class': 'cbi-value-field' }, [ textarea ])
		]));
		sectionNode.appendChild(E('div', { 'class': 'cbi-value' }, [
			E('label', { 'class': 'cbi-value-title' }, _('Length')),
			E('div', { 'class': 'cbi-value-field' }, [ counter ])
		]));
		sectionNode.appendChild(E('div', { 'class': 'qmodem-card-actions' }, [
			sendBtn, clearBtn
		]));
		return E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Send Message')),
			sectionNode
		]);
	},

	sendMessage: function(textarea, contact, configSection, messagesArea, sendBtn, select) {
		var self = this;
		var message = textarea.value.trim();
		var recipient;
		try {
			recipient = this.replyAddress.recipient();
		} catch (err) {
			ui.addNotification(null, E('p', _(err.message)), 'error');
			return;
		}
		if (!message) {
			ui.addNotification(null, E('p', _('Please enter a message')), 'error');
			return;
		}
		var stats = smsService.countUcs2Parts(textarea.value);
		if (stats.tooLong) {
			ui.addNotification(null, E('p', _('Message exceeds maximum length of %d UCS-2 units (%d parts).').format(stats.maxUnits, stats.maxParts)), 'error');
			return;
		}

		sendBtn.disabled = true;
		sendBtn.textContent = _('Sending...');

		smsService.sendSms(configSection, recipient, message, '16bit', self.replyRecipient || contact).then(function(result) {
			sendBtn.disabled = false;
			sendBtn.textContent = _('Send');
			if (result && result.success) {
				if (self.replyModem !== configSection)
					return;
				self.replyRecipient = result.recipient || recipient;
				ui.addNotification(null, E('p', {}, [ _('Message sent successfully') ]), 'info');
				textarea.value = '';
				textarea.dispatchEvent(new Event('input'));
				self.lastSig = '';
				self.loadConversation(messagesArea, select ? select.value : configSection, contact, self.reqSeq, false);
			} else {
				var errDetail = (result && (result.error || result.modem_response)) || _('Failed to send SMS');
				ui.addNotification(null, E('p', {}, [ _('Failed to send SMS:') + ' ' + errDetail ]), 'error');
			}
		}).catch(function(err) {
			sendBtn.disabled = false;
			sendBtn.textContent = _('Send');
			ui.addNotification(null, E('p', {}, [ _('Failed to send SMS:') + ' ' + (err.message || err) ]), 'error');
		});
	},

	loadConversation: function(messagesArea, configSection, contact, seq, isPoll) {
		var self = this;
		this.lastFetchAt = Date.now();
		return smsService.getConversation(configSection, contact, { sync: false }).then(function(result) {
			if (seq !== self.reqSeq || self.replyModem !== configSection || messagesArea.isConnected === false)
				return;
			if (result.error) {
				if (!isPoll || !self.hasLoaded) {
					dom.content(messagesArea, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
						[ _('Error loading messages:') + ' ' + result.error ]));
				}
				return;
			}
			self.hasLoaded = true;
			self.replyRecipient = result.contact || self.replyRecipient || contact;
			self.replyAddress.update();

			var rawMessages = result.messages || [];
			var unreadIds = [];
			rawMessages.forEach(function(msg) {
				if (msg.type === 'received' && msg.is_read === false) {
					if (msg.part_ids && msg.part_ids.length > 0)
						unreadIds = unreadIds.concat(msg.part_ids.filter(function(id) { return id != null; }));
					else if (msg.id != null)
						unreadIds.push(msg.id);
				}
			});
			if (unreadIds.length > 0) {
				smsService.markRead(configSection, unreadIds).catch(function() {});
			}

			var messages = rawMessages.map(function(msg) {
				var copy = Object.assign({}, msg);
				if (copy.timestamp && copy.type)
					copy.timestamp = self.adjustTimestampForUtcOffset(copy.timestamp, copy.type);
				return copy;
			});
			messages.sort(function(a, b) { return (a.timestamp || 0) - (b.timestamp || 0); });

			var sig = configSection + '|' + messages.map(function(m) {
				return [m.id != null ? m.id : m.index, m.type, m.timestamp, m.is_success, m.incomplete, (m.content || '').length].join(':');
			}).join(',');
			if (isPoll && sig === self.lastSig)
				return;

			var nearBottom = (messagesArea.scrollHeight - messagesArea.scrollTop - messagesArea.clientHeight) < 80;
			var wasEmpty = self.lastSig === '';
			self.lastSig = sig;
			self.renderMessages(messagesArea, messages, configSection, contact, wasEmpty || nearBottom);
		}).catch(function(err) {
			if (seq !== self.reqSeq || messagesArea.isConnected === false)
				return;
			if (!isPoll || !self.hasLoaded) {
				dom.content(messagesArea, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
					[ _('Failed to load messages:') + ' ' + (err.message || err) ]));
			}
		});
	},

	renderMessages: function(messagesArea, messages, configSection, contact, shouldScroll) {
		var self = this;
		if (!messages || messages.length === 0) {
			dom.content(messagesArea, E('div', { 'class': 'qmodem-notice qmodem-notice--info' },
				[ _('No messages in this conversation') ]));
			return;
		}

		var messagesDiv = E('div', { 'class': 'sms-messages-list' });
		messages.forEach(function(msg) {
			var isReceived = msg.type === 'received';
			var isSent = msg.type === 'sent';
			var bubble = E('div', {
				'class': 'sms-message-bubble ' + (isReceived ? 'sms-message-received' : 'sms-message-sent')
			});
			bubble.appendChild(E('div', { 'class': 'sms-message-content' }, [ msg.content || '' ]));

			var metaDiv = E('div', { 'class': 'sms-message-meta' }, [
				E('span', { 'class': 'sms-message-time' }, [ self.formatFullTimestamp(msg.timestamp) ])
			]);

			if (msg.multipart) {
				metaDiv.appendChild(E('span', { 'class': 'sms-message-info' }, [ _('Multi-part') ]));
			}
			if (msg.incomplete) {
				metaDiv.appendChild(E('span', { 'class': 'sms-status--warn' },
					[ _('Incomplete (part %s/%s)').format(msg.part, msg.total) ]));
			}
			if (isSent && msg.is_success === false) {
				metaDiv.appendChild(E('span', {
					'class': 'sms-status--error',
					'title': _('Failed to send')
				}, [ '✗ ' + _('Failed') ]));
			}

			var resetTimer = null;
			var clearResetTimer = function() {
				if (resetTimer !== null) {
					window.clearTimeout(resetTimer);
					resetTimer = null;
				}
			};
			var actionHost = E('span', { 'class': 'qmodem-inline-confirm' });
			var showIdleDelete = function() {
				clearResetTimer();
				var delBtn = E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-remove',
					'click': function(ev) {
						ev.preventDefault();
						showConfirmDelete();
					}
				}, [ _('Delete') ]);
				dom.content(actionHost, [ delBtn ]);
			};
			var showConfirmDelete = function() {
				clearResetTimer();
				var confirmBtn = E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-negative qmodem-inline-confirm-btn qmodem-inline-confirm-btn--danger',
					'click': function(ev) {
						ev.preventDefault();
						clearResetTimer();
						confirmBtn.disabled = true;
						cancelBtn.disabled = true;
						confirmBtn.textContent = _('Deleting...');
						self.deleteMessage(configSection, msg, contact, messagesArea, function() {
							if (actionHost.isConnected !== false)
								showIdleDelete();
						});
					}
				}, [ _('Confirm Delete') ]);
				var cancelBtn = E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-neutral qmodem-inline-confirm-btn',
					'click': function(ev) {
						ev.preventDefault();
						showIdleDelete();
					}
				}, [ _('Cancel') ]);
				dom.content(actionHost, [ confirmBtn, cancelBtn ]);
				resetTimer = window.setTimeout(function() {
					resetTimer = null;
					if (actionHost.isConnected !== false)
						showIdleDelete();
				}, 5000);
			};
			showIdleDelete();
			metaDiv.appendChild(actionHost);

			bubble.appendChild(metaDiv);
			messagesDiv.appendChild(E('div', {
				'class': 'sms-message-wrapper ' + (isReceived ? 'sms-message-wrapper-left' : 'sms-message-wrapper-right')
			}, bubble));
		});

		dom.content(messagesArea, messagesDiv);
		if (shouldScroll) {
			window.setTimeout(function() {
				if (messagesArea.isConnected !== false)
					messagesArea.scrollTop = messagesArea.scrollHeight;
			}, 50);
		}
	},

	deleteMessage: function(configSection, message, contact, messagesArea, onError) {
		var self = this;
		var idsToDelete = (message.part_ids && message.part_ids.length > 0)
			? message.part_ids
			: (message.id != null ? [ message.id ] : (message.index != null ? [ message.index ] : []));

		smsService.deleteSms(configSection, message.type, idsToDelete).then(function(result) {
			if (!result || result.error || !result.success) {
				var errMsg = (result && result.error) || _('Failed to delete SMS');
				ui.addNotification(null, E('p', {}, [ _('Failed to delete SMS:') + ' ' + errMsg ]), 'error');
				if (typeof onError === 'function')
					onError();
				return;
			}
			ui.addNotification(null, E('p', {}, [ _('Message deleted') ]), 'info');
			self.lastSig = '';
			self.loadConversation(messagesArea, configSection, contact, self.reqSeq, false);
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, [ _('Failed to delete SMS:') + ' ' + (err.message || err) ]), 'error');
			if (typeof onError === 'function')
				onError();
		});
	},

	formatFullTimestamp: function(timestamp) {
		var date = new Date(timestamp * 1000);
		return String(date.getFullYear()) + '-' +
			String(date.getMonth() + 1).padStart(2, '0') + '-' +
			String(date.getDate()).padStart(2, '0') + ' ' +
			String(date.getHours()).padStart(2, '0') + ':' +
			String(date.getMinutes()).padStart(2, '0') + ':' +
			String(date.getSeconds()).padStart(2, '0');
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
