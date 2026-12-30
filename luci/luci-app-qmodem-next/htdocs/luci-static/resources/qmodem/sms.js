'use strict';
'require rpc';
'require qmodem.sms-number as smsNumber';

var callList = rpc.declare({ object: 'qmodem.sms', method: 'list', params: [ 'modem_id', 'limit', 'offset' ], expect: { } });
var callSync = rpc.declare({ object: 'qmodem.sms', method: 'sync', params: [ 'modem_id' ], expect: { } });
var callSend = rpc.declare({ object: 'qmodem.sms', method: 'send', params: [ 'modem_id', 'recipient', 'content', 'conversation_contact', 'country_code' ], expect: { } });
var callSetCountryCode = rpc.declare({ object: 'qmodem.sms', method: 'configure', params: [ 'modem_id', 'country_code' ], expect: { } });
var callDelete = rpc.declare({ object: 'qmodem.sms', method: 'delete', params: [ 'modem_id', 'id', 'index' ], expect: { } });
var callMarkRead = rpc.declare({ object: 'qmodem.sms', method: 'mark_read', params: [ 'modem_id', 'id' ], expect: { } });
var callStorageGet = rpc.declare({ object: 'qmodem.sms', method: 'storage_get', params: [ 'modem_id' ], expect: { } });
var callStorageSet = rpc.declare({ object: 'qmodem.sms', method: 'storage_set', params: [ 'modem_id', 'mem1', 'mem2', 'mem3' ], expect: { } });
var callConfigure = rpc.declare({ object: 'qmodem.sms', method: 'configure', params: [ 'modem_id', 'mode', 'poll_interval', 'forwarding', 'auto_delete' ], expect: { } });
var callModemList = rpc.declare({ object: 'qmodem.sms', method: 'modem_list', expect: { } });
var callConfigGet = rpc.declare({ object: 'qmodem.sms', method: 'config_get', params: [ 'modem_id' ], expect: { } });
var callGetSimSms = rpc.declare({ object: 'qmodem', method: 'get_sms', params: [ 'config_section' ], expect: { } });
var callDeleteSimSms = rpc.declare({ object: 'qmodem', method: 'delete_sms', params: [ 'config_section', 'index' ], expect: { } });

function assertRpcObject(result, fallbackMsg) {
	if (!result || typeof result !== 'object')
		return Promise.reject(new Error(fallbackMsg || 'SMS backend unavailable'));
	return result;
}

function messagesFrom(result) {
	return (result.messages || result.msg || result.received || []).map(function(message) {
		if (!message.type) message.type = 'received';
		if (message.is_read == null) message.is_read = false;
		if (message.success != null && message.is_success == null) message.is_success = message.success;
		return message;
	});
}

function listRaw(modem) {
	return callList(modem, 500, 0).then(function(result) {
		if (!result || typeof result !== 'object') return Promise.reject(new Error('SMS backend unavailable'));
		if (result.status === 'error') return Promise.reject(new Error(result.error || 'SMS backend error'));
		return result;
	});
}

function syncRaw(modem) {
	return callSync(modem).then(function(result) {
		if (!result || typeof result !== 'object') return Promise.reject(new Error('SMS synchronization failed'));
		if (result.status === 'error') return Promise.reject(new Error(result.error || 'SMS synchronization failed'));
		return result;
	});
}

function deleteMany(modem, ids) {
	ids = (Array.isArray(ids) ? ids : [ ids ]).filter(function(id) { return id !== null && id !== undefined && id !== ''; });
	if (!ids.length)
		return Promise.resolve({ success: false, deleted: 0, error: 'Invalid message ID' });
	return Promise.all(ids.map(function(id) { return callDelete(modem, id, id); })).then(function(results) {
		var ok = results.every(function(result) { return result && typeof result === 'object' && result.status === 'success'; });
		var firstErr;
		if (!ok) {
			for (var i = 0; i < results.length; i++) {
				var r = results[i];
				if (!r || typeof r !== 'object' || r.status !== 'success') {
					firstErr = (r && (r.error || r.modem_response)) || 'Failed to delete SMS';
					break;
				}
			}
		}
		return { success: ok, deleted: results.length, error: firstErr };
	});
}

function parseStorage(result) {
	var storage = { mem1: result.configured || 'SM', mem2: 'SM', mem3: 'SM', ME: { used: 0, total: 0 }, SM: { used: 0, total: 0 } };
	var match = (result.response || '').match(/\+CPMS:\s*"?([^",]+)"?,(\d+),(\d+),"?([^",]+)"?,(\d+),(\d+)(?:,"?([^",]+)"?,(\d+),(\d+))?/);
	if (!match) return storage;
	var normMem = function(m) { return m === 'MT' ? 'ME' : m; };
	storage.mem1 = normMem(match[1]); storage.mem2 = normMem(match[4]); storage.mem3 = normMem(match[7] || match[4]);
	[ [ match[1], match[2], match[3] ], [ match[4], match[5], match[6] ], [ match[7], match[8], match[9] ] ].forEach(function(values) {
		var key = normMem(values[0]);
		if (key === 'SM' || key === 'ME') storage[key] = { used: +values[1] || 0, total: +values[2] || 0 };
	});
	return storage;
}

// Mirror libqmodem-sms/src/pdu.c:516-538 (UCS-2 only, 70 single / 67 multi, surrogate-safe, max 16 parts)
function countUcs2Parts(text) {
	var s = String(text || '');
	var unitCount = s.length;
	if (unitCount === 0) {
		return { units: 0, parts: 0, limit: 70, maxParts: 16, maxUnits: 1072, tooLong: false };
	}
	if (unitCount <= 70) {
		return { units: unitCount, parts: 1, limit: 70, maxParts: 16, maxUnits: 1072, tooLong: false };
	}
	var pos = 0;
	var parts = 0;
	while (pos < unitCount) {
		var take = (unitCount - pos) < 67 ? (unitCount - pos) : 67;
		if (pos + take < unitCount) {
			var code = s.charCodeAt(pos + take - 1);
			if (code >= 0xD800 && code <= 0xDBFF)
				take--;
		}
		if (take <= 0)
			take = 1;
		pos += take;
		parts++;
	}
	return {
		units: unitCount,
		parts: parts,
		limit: 67,
		maxParts: 16,
		maxUnits: 1072,
		tooLong: parts > 16 || unitCount > 1072
	};
}

function encodeUrlSegment(segment) {
	return encodeURIComponent(String(segment || '')).replace(/[!'()*~]/g, function(ch) {
		return '%' + ch.charCodeAt(0).toString(16).toUpperCase();
	});
}

return L.Class.extend({
	countUcs2Parts: countUcs2Parts,
	encodeUrlSegment: encodeUrlSegment,

	getModems: function() {
		return callModemList().then(function(result) {
			if (!result || typeof result !== 'object') return Promise.reject(new Error('SMS backend unavailable'));
			return (result.modems || []).map(function(modem) {
				return { id: modem.modem_id, name: modem.name || modem.modem_id, enabled: !!modem.enabled };
			});
		});
	},
	getConfig: function(configSection) { return callConfigGet(configSection || 'modem_1'); },
	getCountryCode: function(configSection) {
		return callConfigGet(configSection || 'modem_1').then(function(result) {
			if (!result || typeof result !== 'object')
				return Promise.reject(new Error('Failed to load country calling code'));
			if (result.status === 'error') throw new Error(result.error || 'Failed to load country calling code');
			return result.country_code || '';
		});
	},
	setCountryCode: function(configSection, code) {
		return callSetCountryCode(configSection || 'modem_1', smsNumber.normalizeCode(code)).then(function(result) {
			if (!result || typeof result !== 'object')
				return Promise.reject(new Error('Failed to save country calling code'));
			if (result.status === 'error') throw new Error(result.error || 'Failed to save country calling code');
			return result;
		});
	},
	configure: function(configSection, mode, pollInterval, forwarding, autoDelete) {
		var modem = configSection || 'modem_1';
		return callConfigGet(modem).then(function(current) {
			return assertRpcObject(current, 'SMS configuration failed');
		}).then(function(current) {
			return callConfigure(modem, mode, pollInterval,
				forwarding == null ? !!current.forwarding : forwarding, autoDelete);
		}).then(function(result) {
			return assertRpcObject(result, 'SMS configuration failed');
		}).then(function(result) {
			if (result.status === 'error') return Promise.reject(new Error(result.error || 'SMS configuration failed'));
			return result;
		});
	},
	// Default sync:true preserves tests/test_sms_service.js; pass { sync: false } for background polling.
	listSms: function(configSection, opts) {
		var modem = configSection || 'modem_1';
		var shouldSync = !(opts && opts.sync === false);
		return listRaw(modem).then(function(first) {
			var doSync = shouldSync && first.mode === 'database_poll';
			var refresh = doSync ? syncRaw(modem) : Promise.resolve();
			return refresh.then(function() { return doSync ? listRaw(modem) : first; });
		}).then(function(result) {
			var messages = messagesFrom(result);
			return { conversations: smsNumber.conversations(messages), total: messages.length, mode: result.mode };
		});
	},
	getConversation: function(configSection, contact, opts) {
		return this.listSms(configSection, opts).then(function(result) {
			var found = result.conversations.filter(function(item) {
				return item.contacts.some(function(address) { return smsNumber.key(address) === smsNumber.key(contact); });
			})[0];
			return { contact: found ? found.contact : contact, messages: found ? found.messages : [] };
		});
	},

	sync: function(configSection) { return syncRaw(configSection || 'modem_1'); },
	sendSms: function(configSection, recipient, message, encoding, conversationContact) {
		try { recipient = smsNumber.normalize(recipient); }
		catch (e) { return Promise.reject(e); }
		return callSend(configSection || 'modem_1', recipient, message, conversationContact, '').then(function(result) {
			if (!result || typeof result !== 'object') return { success: false, status: 'error', error: 'SMS backend unavailable' };
			result.success = result.status === 'success';
			return result;
		});
	},
	deleteSms: function(configSection, type, ids) { return deleteMany(configSection || 'modem_1', ids); },
	markRead: function(configSection, ids) {
		var modem = configSection || 'modem_1'; ids = Array.isArray(ids) ? ids : [ ids ];
		return Promise.all(ids.map(function(id) { return callMarkRead(modem, id); })).then(function() {
			return { success: true, marked: ids.length };
		});
	},
	getSentHistory: function(configSection) {
		return listRaw(configSection || 'modem_1').then(function(result) {
			return { messages: messagesFrom(result).filter(function(message) { return message.type === 'sent'; }) };
		});
	},
	getReceivedHistory: function(configSection) {
		return listRaw(configSection || 'modem_1').then(function(result) {
			return { messages: messagesFrom(result).filter(function(message) { return message.type === 'received'; }) };
		});
	},
	clearSentHistory: function(configSection) {
		var modem = configSection || 'modem_1';
		return this.getSentHistory(modem).then(function(result) {
			return deleteMany(modem, result.messages.map(function(message) { return message.id; }));
		});
	},
	clearReceivedHistory: function(configSection) {
		var modem = configSection || 'modem_1';
		return this.getReceivedHistory(modem).then(function(result) {
			return deleteMany(modem, result.messages.map(function(message) { return message.id; }));
		});
	},
	formatTimestamp: function(timestamp) {
		var date = new Date(timestamp * 1000), now = new Date(), days = Math.floor((now - date) / 86400000);
		if (days === 0) return String(date.getHours()).padStart(2, '0') + ':' + String(date.getMinutes()).padStart(2, '0');
		if (days === 1) return _('Yesterday');
		if (days > 1 && days < 7) return [ _('Sunday'), _('Monday'), _('Tuesday'), _('Wednesday'), _('Thursday'), _('Friday'), _('Saturday') ][date.getDay()];
		return date.getFullYear() + '-' + String(date.getMonth() + 1).padStart(2, '0') + '-' + String(date.getDate()).padStart(2, '0');
	},
	formatPhoneNumber: function(number) {
		if (!number) return '';
		var digits = number.replace(/\D/g, '');
		return digits.length === 11 && digits.startsWith('1') ? digits.substring(0, 3) + ' ' + digits.substring(3, 7) + ' ' + digits.substring(7) : number;
	},
	truncateMessage: function(content, maximum) {
		maximum = maximum || 50; return !content || content.length <= maximum ? (content || '') : content.substring(0, maximum) + '...';
	},
	getSmsStorage: function(configSection) {
		return callStorageGet(configSection || 'modem_1').then(function(result) {
			if (!result || typeof result !== 'object') return { error: 'SMS backend unavailable' };
			return result.status === 'error' ? { error: result.error } : { storage: parseStorage(result) };
		});
	},
	setSmsStorage: function(configSection, mem1, mem2, mem3) {
		return callStorageSet(configSection || 'modem_1', mem1, mem2, mem3 || mem2).then(function(result) {
			if (!result || typeof result !== 'object') return { success: false, status: 'error', error: 'SMS backend unavailable' };
			result.success = result.status !== 'error';
			return result;
		});
	},
	getSimSms: function(configSection) {
		return callGetSimSms(configSection || 'modem_1').then(function(result) {
			if (!result || typeof result !== 'object')
				return { messages: [], error: 'SMS backend unavailable' };
			return {
				messages: Array.isArray(result.msg) ? result.msg : [],
				error: result.error ? result.error : undefined
			};
		});
	},
	deleteSimSms: function(configSection, indexOrIndices) {
		var indexStr = Array.isArray(indexOrIndices)
			? indexOrIndices.map(String).join(' ')
			: String(indexOrIndices);
		return callDeleteSimSms(configSection || 'modem_1', indexStr).then(function(result) {
			return {
				success: Boolean(result && result.result && String(result.result.status) === '1'),
				error: result && result.error ? result.error : undefined
			};
		});
	}
});
