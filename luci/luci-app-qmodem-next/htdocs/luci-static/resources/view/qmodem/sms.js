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

function getQueryParam(name) {
	try {
		var params = new URLSearchParams(window.location.search || '');
		return params.get(name) || '';
	} catch (e) {
		var re = new RegExp('[?&]' + name + '=([^&#]+)');
		var m = String(window.location.search || '').match(re);
		if (!m) return '';
		try { return decodeURIComponent(m[1]); } catch (err) { return m[1]; }
	}
}

return view.extend({
	// Received SMS timestamps from SMSC are local-as-UTC (default shift ON); sent SMS are true UTC (default OFF).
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

	adjustAndSortConversations: function(conversations) {
		var self = this;
		var list = (conversations || []).map(function(conv) {
			var msgs = (conv.messages || []).map(function(msg) {
				var copy = Object.assign({}, msg);
				if (copy.timestamp && copy.type)
					copy.timestamp = self.adjustTimestampForUtcOffset(copy.timestamp, copy.type);
				return copy;
			});
			msgs.sort(function(a, b) { return (a.timestamp || 0) - (b.timestamp || 0); });
			var lastTs = msgs.length > 0 ? (msgs[msgs.length - 1].timestamp || 0) : 0;
			return Object.assign({}, conv, { messages: msgs, last_timestamp: lastTs });
		});
		list.sort(function(a, b) { return b.last_timestamp - a.last_timestamp; });
		return list;
	},

	load: function() {
		qmodem.ensureStylesheet();
		return Promise.all([
			L.resolveDefault(smsService.getModems(), []),
			L.resolveDefault(qmodem.getModemSections(), [])
		]);
	},

	render: function(loadData) {
		qmodem.ensureStylesheet();
		var self = this;
		var smsModems = Array.isArray(loadData && loadData[0]) ? loadData[0] : [];
		var sections = Array.isArray(loadData && loadData[1]) ? loadData[1] : [];
		var sectionMap = {};
		sections.forEach(function(m) {
			if (m && m.id)
				sectionMap[m.id] = m;
		});

		// Merge SMS modems with enabled qmodem sections as fallback (respecting explicit enabled:false from smsModems).
		var seenIds = {};
		var modems = [];
		smsModems.forEach(function(m) {
			if (!m || !m.id)
				return;
			seenIds[m.id] = true;
			if (!m.enabled)
				return;
			var sec = sectionMap[m.id];
			modems.push(Object.assign({}, m, {
				displayName: (sec && sec.displayName) || m.name || m.id
			}));
		});
		sections.forEach(function(sec) {
			if (!sec || !sec.id || seenIds[sec.id] || !sec.enabled)
				return;
			modems.push(Object.assign({}, sec, {
				displayName: sec.displayName || sec.name || sec.id
			}));
		});

		var container = E('div', { 'class': 'cbi-map qmodem-view' });
		container.appendChild(E('h2', { 'name': 'content' }, _('SMS Messages')));
		container.appendChild(E('div', { 'class': 'cbi-map-descr' },
			_('View and manage SMS conversations, raw SIM card messages, and backend storage settings.')));

		if (modems.length === 0) {
			container.appendChild(E('div', { 'class': 'qmodem-notice qmodem-notice--warning' },
				_('No modems configured or all modems are disabled.')));
			return container;
		}

		this.reqSeq = 0;
		this._simSeq = 0;
		this._cfgSeq = 0;
		this._storageSeq = 0;
		this.hasLoaded = false;
		this.syncing = false;
		this.lastFetchAt = 0;
		this.simLoadedModem = '';
		this.settingsLoadedModem = '';

		var requestedModem = getQueryParam('modem');
		var initialModem = modems.some(function(m) { return m.id === requestedModem; })
			? requestedModem : modems[0].id;
		var requestedTab = getQueryParam('tab');
		var initialTab = (requestedTab === 'sim' || requestedTab === 'settings') ? requestedTab : 'conversations';
		this.activeTab = initialTab;
		var tzLabel = formatOffsetLabel();

		var topbar = qmodem.createModemTopbar(modems, {
			selectId: 'sms_modem_selector',
			selectedId: initialModem
		});
		container.appendChild(topbar.bar);

		// Tab 1: Conversations
		var syncBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'click': function(ev) {
				ev.preventDefault();
				self.runManualSync(contentArea, topbar.select.value, syncBtn);
			}
		}, _('Sync Now'));

		var newConvBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-add',
			'click': function(ev) {
				ev.preventDefault();
				self.showNewConversationDialog(topbar.select.value);
			}
		}, _('New Conversation'));

		var contentArea = E('div', { 'id': 'sms-list-content' }, [
			E('div', { 'class': 'spinning' }, _('Loading...'))
		]);

		var convPane = E('div', {
			'class': 'cbi-tabcontainer qmodem-tab-pane',
			'data-tab': 'conversations',
			'data-tab-title': _('SMS Conversations'),
			'data-tab-active': initialTab === 'conversations' ? 'true' : null
		}, [
			E('div', { 'class': 'qmodem-tab-toolbar' }, [ syncBtn, newConvBtn ]),
			contentArea
		]);

		// Tab 2: SIM Card SMS (lazy-loaded, manual refresh only to avoid AT+CMGS contention / auto_delete TOCTOU)
		var simRefreshBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-action',
			'click': function(ev) {
				ev.preventDefault();
				self.loadSimSmsList(simContentArea, simAutoDeleteBanner, topbar.select.value, simRefreshBtn);
			}
		}, _('Refresh SIM SMS'));

		var simAutoDeleteBanner = E('div', {});
		var simContentArea = E('div', { 'id': 'sms-sim-content' }, [
			E('div', { 'class': 'qmodem-notice qmodem-notice--info' },
				_('Open this tab or click Refresh SIM SMS to read raw messages stored on the SIM card.'))
		]);

		var simPane = E('div', {
			'class': 'cbi-tabcontainer qmodem-tab-pane',
			'data-tab': 'sim',
			'data-tab-title': _('SIM Card SMS'),
			'data-tab-active': initialTab === 'sim' ? 'true' : null
		}, [
			E('div', { 'class': 'cbi-map-descr' },
				_('Raw SMS stored on the SIM card before processing into conversations. Auto-refresh is disabled to avoid AT port contention.')),
			E('div', { 'class': 'qmodem-tab-toolbar' }, [ simRefreshBtn ]),
			simAutoDeleteBanner,
			simContentArea
		]);

		// Tab 3: Backend & Storage Settings (lazy-loaded, preserving M4 labels & _cfgSeq/_storageSeq guards)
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
		var smsModeSelect = E('select', { 'class': 'cbi-input-select', 'id': 'sms_mode_select' }, [
			E('option', { 'value': 'direct' }, _('Direct modem access')),
			E('option', { 'value': 'database_poll' }, _('Database with polling')),
			E('option', { 'value': 'database_urc' }, _('Database with URC'))
		]);
		var pollIntervalInput = E('input', {
			'type': 'number', 'class': 'cbi-input-text', 'min': '60', 'max': '3600',
			'id': 'sms_poll_interval_input'
		});
		var smsAutoDeleteCheckbox = E('input', {
			'type': 'checkbox',
			'id': 'sms_auto_delete_checkbox'
		});
		var readingSelect = E('select', { 'class': 'cbi-input-select', 'id': 'sms_reading_storage' }, [
			E('option', { 'value': 'ME' }, _('Mobile Equipment (ME)')),
			E('option', { 'value': 'SM' }, _('SIM Card (SM)')),
			E('option', { 'value': 'Loading', 'selected': 'selected' }, _('Loading...'))
		]);
		var writingSelect = E('select', { 'class': 'cbi-input-select', 'id': 'sms_writing_storage' }, [
			E('option', { 'value': 'ME' }, _('Mobile Equipment (ME)')),
			E('option', { 'value': 'SM' }, _('SIM Card (SM)')),
			E('option', { 'value': 'Loading', 'selected': 'selected' }, _('Loading...'))
		]);
		var etcSelect = E('select', { 'class': 'cbi-input-select', 'id': 'sms_etc_storage' }, [
			E('option', { 'value': 'ME' }, _('Mobile Equipment (ME)')),
			E('option', { 'value': 'SM' }, _('SIM Card (SM)')),
			E('option', { 'value': 'Loading', 'selected': 'selected' }, _('Loading...'))
		]);
		var setStorageBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-apply',
			'id': 'sms_set_storage_btn',
			'click': function(ev) {
				ev.preventDefault();
				self.setSmsStorage(topbar.select.value, readingSelect, writingSelect, etcSelect);
			}
		}, _('Apply Storage Settings'));

		var settingsPane = E('div', {
			'class': 'cbi-tabcontainer qmodem-tab-pane',
			'data-tab': 'settings',
			'data-tab-title': _('Backend & Storage'),
			'data-tab-active': initialTab === 'settings' ? 'true' : null
		}, [
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Timestamp Display Settings')),
				E('div', { 'class': 'cbi-section-node' }, [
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
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('SMS Backend & Storage Settings')),
				E('div', { 'class': 'cbi-section-node' }, [
					E('div', { 'class': 'cbi-value' }, [
						E('label', { 'class': 'cbi-value-title', 'for': 'sms_mode_select' }, _('SMS Mode')),
						E('div', { 'class': 'cbi-value-field' }, [ smsModeSelect ])
					]),
					E('div', { 'class': 'cbi-value' }, [
						E('label', { 'class': 'cbi-value-title', 'for': 'sms_poll_interval_input' }, _('Poll Interval (seconds)')),
						E('div', { 'class': 'cbi-value-field' }, [ pollIntervalInput ])
					]),
					E('div', { 'class': 'cbi-value' }, [
						E('label', { 'class': 'cbi-value-title', 'for': 'sms_auto_delete_checkbox' }, _('Auto Delete from SIM')),
						E('div', { 'class': 'cbi-value-field' }, [
							E('label', { 'for': 'sms_auto_delete_checkbox', 'class': 'qmodem-option-row' }, [
								smsAutoDeleteCheckbox,
								E('span', {}, _('Automatically delete SMS from SIM card after reading'))
							])
						])
					]),
					E('div', { 'class': 'cbi-value' }, [
						E('label', { 'class': 'cbi-value-title', 'for': 'sms_reading_storage' }, _('Reading Storage')),
						E('div', { 'class': 'cbi-value-field' }, [ readingSelect ])
					]),
					E('div', { 'class': 'cbi-value' }, [
						E('label', { 'class': 'cbi-value-title', 'for': 'sms_writing_storage' }, _('Writing Storage')),
						E('div', { 'class': 'cbi-value-field' }, [ writingSelect ])
					]),
					E('div', { 'class': 'cbi-value' }, [
						E('label', { 'class': 'cbi-value-title', 'for': 'sms_etc_storage' }, _('Other Storage')),
						E('div', { 'class': 'cbi-value-field' }, [ etcSelect ])
					])
				]),
				E('div', { 'class': 'qmodem-card-actions' }, [ setStorageBtn ])
			])
		]);

		function activateTab(tabName) {
			self.activeTab = tabName;
			var currentModem = topbar.select.value;
			if (tabName === 'conversations') {
				if (!self.hasLoaded) {
					dom.content(contentArea, E('div', { 'class': 'spinning' }, [ _('Loading...') ]));
					self.loadSmsList(contentArea, currentModem, ++self.reqSeq, false, false);
				}
			} else if (tabName === 'sim') {
				if (self.simLoadedModem !== currentModem) {
					self.simLoadedModem = currentModem;
					self.loadSimSmsList(simContentArea, simAutoDeleteBanner, currentModem, simRefreshBtn);
				}
			} else if (tabName === 'settings') {
				if (self.settingsLoadedModem !== currentModem) {
					self.settingsLoadedModem = currentModem;
					self.loadBackendConfig(currentModem, smsModeSelect, pollIntervalInput, smsAutoDeleteCheckbox);
					self.loadSmsStorage(currentModem, readingSelect, writingSelect, etcSelect);
				}
			}
		}

		convPane.addEventListener('cbi-tab-active', function() { activateTab('conversations'); });
		simPane.addEventListener('cbi-tab-active', function() { activateTab('sim'); });
		settingsPane.addEventListener('cbi-tab-active', function() { activateTab('settings'); });

		var tabGroup = E('div', { 'data-section-id': 'qmodem_sms_tabs' }, [
			convPane,
			simPane,
			settingsPane
		]);
		container.appendChild(tabGroup);
		ui.tabs.initTabGroup(tabGroup.childNodes);

		topbar.select.addEventListener('change', function() {
			var currentModem = topbar.select.value;
			self.hasLoaded = false;
			self.simLoadedModem = '';
			self.settingsLoadedModem = '';
			if (self.activeTab === 'conversations') {
				dom.content(contentArea, E('div', { 'class': 'spinning' }, [ _('Loading...') ]));
				self.loadSmsList(contentArea, currentModem, ++self.reqSeq, false, false);
			} else if (self.activeTab === 'sim') {
				self.simLoadedModem = currentModem;
				self.loadSimSmsList(simContentArea, simAutoDeleteBanner, currentModem, simRefreshBtn);
			} else if (self.activeTab === 'settings') {
				self.settingsLoadedModem = currentModem;
				self.loadBackendConfig(currentModem, smsModeSelect, pollIntervalInput, smsAutoDeleteCheckbox);
				self.loadSmsStorage(currentModem, readingSelect, writingSelect, etcSelect);
			}
		});

		timezoneReceivedCheckbox.addEventListener('change', function() {
			self.setUtcOffsetSetting('received', timezoneReceivedCheckbox.checked);
			self.hasLoaded = false;
			self.loadSmsList(contentArea, topbar.select.value, ++self.reqSeq, false, false);
		});

		timezoneSentCheckbox.addEventListener('change', function() {
			self.setUtcOffsetSetting('sent', timezoneSentCheckbox.checked);
			self.hasLoaded = false;
			self.loadSmsList(contentArea, topbar.select.value, ++self.reqSeq, false, false);
		});

		function saveBackendConfig() {
			var rawInterval = String(pollIntervalInput.value || '').trim();
			var interval = parseInt(rawInterval, 10);
			if (isNaN(interval) || interval < 60 || interval > 3600) {
				ui.addNotification(null, E('p', {}, [ _('Poll interval must be between 60 and 3600 seconds.') ]), 'warning');
				return Promise.resolve();
			}
			return smsService.configure(topbar.select.value, smsModeSelect.value, interval, null,
				smsAutoDeleteCheckbox.checked).then(function() {
				self.simLoadedModem = '';
				ui.addNotification(null, E('p', {}, [ _('Configuration saved') ]), 'info');
			}).catch(function(err) {
				ui.addNotification(null, E('p', {}, [ _('Failed to save configuration:') + ' ' + (err.message || err) ]), 'error');
			});
		}
		smsModeSelect.addEventListener('change', saveBackendConfig);
		pollIntervalInput.addEventListener('change', saveBackendConfig);
		smsAutoDeleteCheckbox.addEventListener('change', saveBackendConfig);

		// Ensure the initial active tab always loads even if initTabGroup didn't fire cbi-tab-active on mount.
		activateTab(initialTab);

		// Background 10s poll runs ONLY while viewing Conversations tab.
		poll.add(function() {
			if (self.activeTab !== 'conversations' || self.syncing || Date.now() - self.lastFetchAt < 2000)
				return Promise.resolve();
			return self.loadSmsList(contentArea, topbar.select.value, self.reqSeq, false, true);
		}, 10);

		return container;
	},

	runManualSync: function(contentArea, configSection, syncBtn) {
		var self = this;
		var seq = ++this.reqSeq;
		this.syncing = true;
		syncBtn.disabled = true;
		syncBtn.classList.add('spinning');
		return this.loadSmsList(contentArea, configSection, seq, true, false).finally(function() {
			self.syncing = false;
			if (syncBtn.isConnected !== false) {
				syncBtn.disabled = false;
				syncBtn.classList.remove('spinning');
			}
		});
	},

	loadSmsList: function(contentArea, configSection, seq, doSync, isPoll) {
		var self = this;
		this.lastFetchAt = Date.now();
		return smsService.listSms(configSection, { sync: !!doSync }).then(function(result) {
			if (seq !== self.reqSeq || contentArea.isConnected === false)
				return;
			if (result.error) {
				if (!isPoll || !self.hasLoaded) {
					dom.content(contentArea, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
						[ _('Error loading SMS:') + ' ' + result.error ]));
				}
				return;
			}
			self.hasLoaded = true;
			var adjusted = self.adjustAndSortConversations(result.conversations || []);
			self.renderConversationsList(contentArea, adjusted, configSection);
		}).catch(function(err) {
			if (seq !== self.reqSeq || contentArea.isConnected === false)
				return;
			if (!isPoll || !self.hasLoaded) {
				dom.content(contentArea, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
					[ _('Failed to load SMS:') + ' ' + (err.message || err) ]));
			}
		});
	},

	conversationUrl: function(contact, configSection) {
		return L.url('admin/modem/qmodem/sms/conversation', smsService.encodeUrlSegment(contact)) +
			'?modem=' + encodeURIComponent(configSection);
	},

	renderConversationsList: function(contentArea, conversations, configSection) {
		var self = this;
		var conversationsDiv = E('div', { 'class': 'sms-conversations' });

		if (!conversations || conversations.length === 0) {
			conversationsDiv.appendChild(E('div', { 'class': 'qmodem-notice qmodem-notice--info' },
				_('No messages found')));
		} else {
			var listSection = E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('Conversations'))
			]);
			var table = E('table', { 'class': 'table cbi-section-table' });
			table.appendChild(E('thead', {}, [
				E('tr', { 'class': 'tr cbi-section-table-titles' }, [
					E('th', { 'class': 'th', 'style': 'width: 28%' }, _('Contact')),
					E('th', { 'class': 'th', 'style': 'width: 48%' }, _('Last Message')),
					E('th', { 'class': 'th', 'style': 'width: 16%' }, _('Time')),
					E('th', { 'class': 'th', 'style': 'width: 8%; text-align: center' }, _('Count'))
				])
			]));

			var tbody = E('tbody', {});
			conversations.forEach(function(conv) {
				var lastMsg = conv.messages && conv.messages.length > 0
					? conv.messages[conv.messages.length - 1] : null;
				var contact = smsService.formatPhoneNumber(conv.contact);
				var preview = lastMsg ? smsService.truncateMessage(lastMsg.content, 40) : '';
				var time = lastMsg ? smsService.formatTimestamp(lastMsg.timestamp) : '';
				var count = conv.messages ? conv.messages.length : 0;
				var unreadCount = conv.unread_count || 0;

				var openConv = function() {
					window.location.href = self.conversationUrl(conv.contact, configSection);
				};

				var row = E('tr', {
					'class': 'tr cbi-section-table-row sms-conversation-row' + (unreadCount > 0 ? ' sms-unread-conversation' : ''),
					'tabindex': '0',
					'role': 'link',
					'data-contact': conv.contact
				}, [
					E('td', { 'class': 'td', 'data-title': _('Contact') }, [
						contact,
						unreadCount > 0 ? E('span', { 'class': 'sms-unread-badge' }, [ String(unreadCount) ]) : ''
					]),
					E('td', { 'class': 'td', 'data-title': _('Last Message') }, [ preview ]),
					E('td', { 'class': 'td', 'data-title': _('Time') }, [ time ]),
					E('td', { 'class': 'td', 'data-title': _('Count'), 'style': 'text-align: center' }, [ String(count) ])
				]);

				row.addEventListener('click', openConv);
				row.addEventListener('keydown', function(ev) {
					if (ev.key === 'Enter' || ev.key === ' ') {
						ev.preventDefault();
						openConv();
					}
				});

				tbody.appendChild(row);
			});

			table.appendChild(tbody);
			listSection.appendChild(E('div', { 'class': 'qmodem-table-wrap' }, [ table ]));
			conversationsDiv.appendChild(listSection);
		}

		dom.content(contentArea, conversationsDiv);
	},

	loadSimSmsList: function(contentArea, autoDeleteBanner, configSection, refreshBtn) {
		var self = this;
		var seq = (this._simSeq = (this._simSeq || 0) + 1);
		if (refreshBtn) {
			refreshBtn.disabled = true;
			refreshBtn.classList.add('spinning');
		}
		dom.content(contentArea, E('div', { 'class': 'spinning' }, _('Loading...')));

		return Promise.all([
			L.resolveDefault(smsService.getConfig(configSection), null),
			smsService.getSimSms(configSection)
		]).then(function(results) {
			if (seq !== self._simSeq || contentArea.isConnected === false)
				return;
			var cfg = results[0];
			var result = results[1];

			if (cfg && cfg.auto_delete) {
				dom.content(autoDeleteBanner, E('div', { 'class': 'qmodem-notice qmodem-notice--warning' }, [
					E('p', {}, _('Auto-delete from SIM is enabled for this modem. Raw messages may be removed automatically after reading.'))
				]));
			} else {
				dom.content(autoDeleteBanner, []);
			}

			if (result.error) {
				dom.content(contentArea, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
					[ _('Error loading SIM SMS:') + ' ' + result.error ]));
				return;
			}
			self.renderSimSmsList(contentArea, autoDeleteBanner, result.messages || [], configSection, refreshBtn);
		}).catch(function(err) {
			if (seq !== self._simSeq || contentArea.isConnected === false)
				return;
			dom.content(contentArea, E('div', { 'class': 'qmodem-notice qmodem-notice--error' },
				[ _('Failed to load SIM SMS:') + ' ' + (err.message || err) ]));
		}).finally(function() {
			if (refreshBtn && refreshBtn.isConnected !== false) {
				refreshBtn.disabled = false;
				refreshBtn.classList.remove('spinning');
			}
		});
	},

	renderSimSmsList: function(contentArea, autoDeleteBanner, messages, configSection, refreshBtn) {
		var self = this;
		var messagesDiv = E('div', { 'class': 'sms-sim-messages' });

		if (!messages || messages.length === 0) {
			messagesDiv.appendChild(E('div', { 'class': 'qmodem-notice qmodem-notice--info' },
				_('No messages found on SIM card')));
		} else {
			var listSection = E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('SMS Messages on SIM Card'))
			]);
			var table = E('table', { 'class': 'table cbi-section-table' });
			table.appendChild(E('thead', {}, [
				E('tr', { 'class': 'tr cbi-section-table-titles' }, [
					E('th', { 'class': 'th', 'style': 'width: 7%' }, _('Index')),
					E('th', { 'class': 'th', 'style': 'width: 16%' }, _('Sender')),
					E('th', { 'class': 'th', 'style': 'width: 15%' }, _('Time')),
					E('th', { 'class': 'th', 'style': 'width: 44%' }, _('Content')),
					E('th', { 'class': 'th', 'style': 'width: 10%' }, _('Type')),
					E('th', { 'class': 'th', 'style': 'width: 8%' }, _('Actions'))
				])
			]));

			var tbody = E('tbody', {});
			messages.forEach(function(msg) {
				var index = msg.index != null ? String(msg.index) : '-';
				var sender = smsService.formatPhoneNumber(msg.sender || '-');
				var time = msg.timestamp ? smsService.formatTimestamp(msg.timestamp) : '-';
				var content = smsService.truncateMessage(msg.content || msg.sms_text || '', 80);
				var type = (msg.reference && msg.total > 1)
					? (_('Part') + ' ' + (msg.part || '?') + '/' + (msg.total || '?'))
					: _('Single');

				var actionHost = E('span', { 'class': 'qmodem-inline-confirm' });
				var resetTimer = null;
				var clearResetTimer = function() {
					if (resetTimer !== null) {
						window.clearTimeout(resetTimer);
						resetTimer = null;
					}
				};
				var showIdleDelete = function() {
					clearResetTimer();
					var deleteBtn = E('button', {
						'type': 'button',
						'class': 'btn cbi-button cbi-button-remove',
						'click': function(ev) {
							ev.preventDefault();
							if (msg.index == null) {
								ui.addNotification(null, E('p', _('Invalid message index')), 'error');
								return;
							}
							showConfirmDelete();
						}
					}, _('Delete'));
					dom.content(actionHost, [ deleteBtn ]);
				};
				var showConfirmDelete = function() {
					clearResetTimer();
					var confirmBtn = E('button', {
						'type': 'button',
						'class': 'btn cbi-button cbi-button-negative',
						'click': function(ev) {
							ev.preventDefault();
							clearResetTimer();
							confirmBtn.disabled = true;
							cancelBtn.disabled = true;
							confirmBtn.textContent = _('Deleting...');
							self.handleDeleteSimSms(configSection, msg.index, contentArea, autoDeleteBanner, refreshBtn, function() {
								if (actionHost.isConnected !== false)
									showIdleDelete();
							});
						}
					}, _('Confirm Delete'));
					var cancelBtn = E('button', {
						'type': 'button',
						'class': 'btn cbi-button cbi-button-neutral',
						'click': function(ev) {
							ev.preventDefault();
							showIdleDelete();
						}
					}, _('Cancel'));
					dom.content(actionHost, [ confirmBtn, cancelBtn ]);
					resetTimer = window.setTimeout(function() {
						resetTimer = null;
						if (actionHost.isConnected !== false)
							showIdleDelete();
					}, 5000);
				};
				showIdleDelete();

				tbody.appendChild(E('tr', { 'class': 'tr cbi-section-table-row' }, [
					E('td', { 'class': 'td', 'data-title': _('Index') }, [ index ]),
					E('td', { 'class': 'td', 'data-title': _('Sender') }, [ sender ]),
					E('td', { 'class': 'td', 'data-title': _('Time') }, [ time ]),
					E('td', { 'class': 'td', 'data-title': _('Content'), 'style': 'word-break: break-word;' }, [ content ]),
					E('td', { 'class': 'td', 'data-title': _('Type') }, [ type ]),
					E('td', { 'class': 'td', 'data-title': _('Actions') }, [ actionHost ])
				]));
			});

			table.appendChild(tbody);
			listSection.appendChild(E('div', { 'class': 'qmodem-table-wrap' }, [ table ]));
			messagesDiv.appendChild(listSection);
		}

		var summarySection = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Summary')),
			E('div', { 'class': 'cbi-section-node qmodem-sms-summary' }, [
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Total Messages')),
					E('div', { 'class': 'cbi-value-field' }, [ E('strong', { 'class': 'qmodem-mono' }, String(messages.length)) ])
				])
			])
		]);
		if (messages.length > 0) {
			summarySection.appendChild(E('div', { 'class': 'qmodem-card-actions' }, [
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-remove',
					'click': function(ev) {
						ev.preventDefault();
						self.handleDeleteAllSimSms(configSection, messages, contentArea, autoDeleteBanner, refreshBtn);
					}
				}, _('Delete All'))
			]));
		}
		messagesDiv.appendChild(summarySection);

		dom.content(contentArea, messagesDiv);
	},

	handleDeleteSimSms: function(configSection, index, contentArea, autoDeleteBanner, refreshBtn, onError) {
		var self = this;
		if (index == null) {
			ui.addNotification(null, E('p', _('Invalid message index')), 'error');
			if (typeof onError === 'function')
				onError();
			return;
		}
		smsService.deleteSimSms(configSection, index).then(function(result) {
			if (result.error) {
				ui.addNotification(null, E('p', {}, [ _('Failed to delete SMS:') + ' ' + result.error ]), 'error');
				if (typeof onError === 'function')
					onError();
				return;
			}
			if (result.success) {
				ui.addNotification(null, E('p', {}, [ _('Message deleted successfully') ]), 'info');
				self.loadSimSmsList(contentArea, autoDeleteBanner, configSection, refreshBtn);
			} else {
				ui.addNotification(null, E('p', {}, [ _('Failed to delete message') ]), 'error');
				if (typeof onError === 'function')
					onError();
			}
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, [ _('Error deleting SMS:') + ' ' + (err.message || err) ]), 'error');
			if (typeof onError === 'function')
				onError();
		});
	},

	handleDeleteAllSimSms: function(configSection, messages, contentArea, autoDeleteBanner, refreshBtn) {
		var self = this;
		var indices = (messages || []).filter(function(m) { return m.index != null; }).map(function(m) { return m.index; });
		if (indices.length === 0) {
			ui.addNotification(null, E('p', _('No messages to delete')), 'info');
			return;
		}
		qmodem.confirmModal(
			_('Confirm Delete All'),
			_('Are you sure you want to delete ALL %d messages from SIM card? This action cannot be undone.').format(indices.length),
			_('Delete All'),
			'cbi-button-negative'
		).then(function(confirmed) {
			if (!confirmed)
				return;
			ui.showModal(_('Deleting...'), E('div', { 'class': 'spinning' },
				_('Deleting all messages... This may take a while.')));
			// Single batch RPC avoids AT lock contention across multiple delete_sms calls.
			smsService.deleteSimSms(configSection, indices).then(function(result) {
				ui.hideModal();
				if (result.success) {
					ui.addNotification(null, E('p', {}, [ _('All %d messages deleted successfully').format(indices.length) ]), 'info');
				} else {
					ui.addNotification(null, E('p', {}, [ _('Failed to delete message') + (result.error ? ': ' + result.error : '') ]), 'warning');
				}
				self.loadSimSmsList(contentArea, autoDeleteBanner, configSection, refreshBtn);
			}).catch(function(err) {
				ui.hideModal();
				ui.addNotification(null, E('p', {}, [ _('Error deleting messages:') + ' ' + (err.message || err) ]), 'error');
			});
		});
	},

	showNewConversationDialog: function(configSection) {
		var self = this;
		var phoneField = E('input', {
			'type': 'text',
			'id': 'new-conversation-phone',
			'class': 'cbi-input-text',
			'placeholder': _('Enter phone number')
		});
		var address = smsAddress.create(function() { return phoneField.value; }, function() { return configSection; });
		phoneField.addEventListener('input', address.update);

		var textarea = E('textarea', {
			'id': 'new-conversation-message',
			'class': 'cbi-input-textarea',
			'rows': '4',
			'placeholder': _('Enter your message here...')
		});
		var counter = E('span', { 'id': 'new-conversation-counter', 'class': 'qmodem-muted' }, '0 / 70 (UCS-2)');

		var sendBtn = E('button', {
			'type': 'button',
			'class': 'btn cbi-button cbi-button-save',
			'id': 'new-conversation-send-btn',
			'click': function() {
				var phone = phoneField.value.trim();
				var message = textarea.value.trim();
				if (!phone) {
					ui.addNotification(null, E('p', _('Please enter a phone number')), 'error');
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
				try {
					phone = address.recipient();
				} catch (err) {
					ui.addNotification(null, E('p', _(err.message)), 'error');
					return;
				}

				ui.hideModal();
				ui.showModal(_('Sending...'), E('div', { 'class': 'spinning' }, _('Sending message...')));

				smsService.sendSms(configSection, phone, message, '16bit').then(function(result) {
					ui.hideModal();
					if (result && result.success) {
						ui.addNotification(null, E('p', {}, [ _('Message sent successfully') ]), 'info');
						setTimeout(function() {
							window.location.href = self.conversationUrl(phone, configSection);
						}, 400);
					} else {
						var errDetail = (result && (result.error || result.modem_response)) || _('Failed to send SMS');
						ui.addNotification(null, E('p', {}, [ _('Failed to send SMS:') + ' ' + errDetail ]), 'error');
					}
				}).catch(function(err) {
					ui.hideModal();
					ui.addNotification(null, E('p', {}, [ _('Failed to send SMS:') + ' ' + (err.message || err) ]), 'error');
				});
			}
		}, _('Send'));

		var updateCounter = function() {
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
		};
		textarea.addEventListener('input', updateCounter);

		var modalContent = E('div', { 'class': 'cbi-section' }, [
			E('div', { 'class': 'cbi-section-node' }, [
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title', 'for': 'new-conversation-phone' }, _('Phone Number')),
					E('div', { 'class': 'cbi-value-field' }, [ phoneField ])
				]),
				address.node,
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title', 'for': 'new-conversation-message' }, _('Message')),
					E('div', { 'class': 'cbi-value-field' }, [ textarea ])
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Length')),
					E('div', { 'class': 'cbi-value-field' }, [ counter ])
				])
			])
		]);

		ui.showModal(_('New Conversation'), [
			modalContent,
			E('div', { 'class': 'right qmodem-btn-group' }, [
				E('button', {
					'type': 'button',
					'class': 'btn cbi-button cbi-button-neutral',
					'click': ui.hideModal
				}, _('Cancel')),
				sendBtn
			])
		]);
	},

	loadBackendConfig: function(configSection, smsModeSelect, pollIntervalInput, smsAutoDeleteCheckbox) {
		var self = this;
		var reqSeq = (this._cfgSeq = (this._cfgSeq || 0) + 1);
		return smsService.getConfig(configSection).then(function(config) {
			if (reqSeq !== self._cfgSeq) return;
			smsModeSelect.value = (config && config.mode) || 'database_poll';
			pollIntervalInput.value = (config && config.poll_interval) || 300;
			smsAutoDeleteCheckbox.checked = Boolean(config && config.auto_delete);
		}).catch(function(err) {
			if (reqSeq !== self._cfgSeq) return;
			ui.addNotification(null, E('p', {}, [ _('Failed to load SMS configuration:') + ' ' + (err.message || err) ]), 'warning');
		});
	},

	loadSmsStorage: function(configSection, readingSelect, writingSelect, etcSelect) {
		var self = this;
		var reqSeq = (this._storageSeq = (this._storageSeq || 0) + 1);
		readingSelect.value = 'Loading';
		writingSelect.value = 'Loading';
		etcSelect.value = 'Loading';

		return smsService.getSmsStorage(configSection).then(function(result) {
			if (reqSeq !== self._storageSeq) return;
			if (result.error) {
				ui.addNotification(null, E('p', {}, [ _('Failed to get SMS storage:') + ' ' + result.error ]), 'warning');
				return;
			}
			if (!result.storage)
				return;
			var storage = result.storage;
			if (storage.mem1) readingSelect.value = storage.mem1;
			if (storage.mem2) writingSelect.value = storage.mem2;
			if (storage.mem3) etcSelect.value = storage.mem3;

			var meText = _('Mobile Equipment (ME)');
			var smText = _('SIM Card (SM)');
			if (storage.ME && storage.ME.total > 0)
				meText += ' (' + storage.ME.used + '/' + storage.ME.total + ')';
			if (storage.SM && storage.SM.total > 0)
				smText += ' (' + storage.SM.used + '/' + storage.SM.total + ')';

			[ readingSelect, writingSelect, etcSelect ].forEach(function(select) {
				var meOption = select.querySelector('option[value="ME"]');
				var smOption = select.querySelector('option[value="SM"]');
				if (meOption) meOption.textContent = meText;
				if (smOption) smOption.textContent = smText;
			});
		}).catch(function(err) {
			ui.addNotification(null, E('p', {}, [ _('Error loading SMS storage:') + ' ' + (err.message || err) ]), 'warning');
		});
	},

	setSmsStorage: function(configSection, readingSelect, writingSelect, etcSelect) {
		var self = this;
		var mem1 = readingSelect.value;
		var mem2 = writingSelect.value;
		var mem3 = etcSelect.value;

		if (mem1 === 'Loading' || mem2 === 'Loading' || mem3 === 'Loading') {
			ui.addNotification(null, E('p', {}, [ _('Please wait for storage info to load') ]), 'warning');
			return;
		}

		ui.showModal(_('Setting SMS Storage'), E('div', { 'class': 'spinning' }, [ _('Applying settings...') ]));

		return smsService.setSmsStorage(configSection, mem1, mem2, mem3).then(function(result) {
			ui.hideModal();
			if (result.error) {
				ui.addNotification(null, E('p', {}, [ _('Failed to set SMS storage:') + ' ' + result.error ]), 'error');
				return;
			}
			if (result.success) {
				ui.addNotification(null, E('p', {}, [ _('SMS storage settings applied successfully') ]), 'info');
				self.loadSmsStorage(configSection, readingSelect, writingSelect, etcSelect);
			} else {
				ui.addNotification(null, E('p', {}, [ _('Failed to set SMS storage') ]), 'error');
			}
		}).catch(function(err) {
			ui.hideModal();
			ui.addNotification(null, E('p', {}, [ _('Error setting SMS storage:') + ' ' + (err.message || err) ]), 'error');
		});
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
