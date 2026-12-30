'use strict';
'require view';
'require form';
'require rpc';
'require uci';
'require poll';
'require dom';

function translateReason(reason) {
	if (!reason)
		return '';
	switch (String(reason)) {
	case 'apply_failed': return _('Failed to apply policy');
	case 'disabled': return _('Disabled');
	case 'duplicate_device': return _('Duplicate network device');
	case 'enslaved_device': return _('Device is enslaved to a bridge or bond');
	case 'firewall_or_mwan_conflict': return _('Firewall or mwan3 conflict');
	case 'interface_owner_mismatch': return _('Interface owner mismatch');
	case 'invalid_config': return _('Invalid configuration');
	case 'invalid_gateway': return _('Invalid gateway');
	case 'modem_offline': return _('Modem offline');
	case 'no_device': return _('Network device not found');
	case 'no_ipv4': return _('No IPv4 address');
	case 'not_routed_uplink': return _('Not a routed uplink');
	case 'not_running': return _('Service not running');
	case 'passthrough': return _('Bridge passthrough mode');
	case 'probe_route_error': return _('Probe route error');
	case 'probe_succeeded': return _('Probe succeeded');
	case 'routing_namespace_conflict': return _('Routing namespace conflict');
	case 'stale_session': return _('Stale modem session');
	case 'stale_status': return _('Stale status');
	case 'stopped': return _('Stopped');
	case 'targets_unreachable': return _('Probe targets unreachable');
	case 'unavailable': return _('Unavailable');
	case 'unsupported_protocol': return _('Unsupported protocol');
	default: return String(reason);
	}
}

const callStatus = rpc.declare({ object: 'qmodem.uplink', method: 'status', expect: {} });

function ensureBadgeStyles() {
	if (typeof document === 'undefined' || !document.head || document.querySelector('style[data-qm-pill="1"],link[data-qmodem-css="1"]'))
		return;
	var st = document.createElement('style');
	st.setAttribute('data-qm-pill', '1');
	st.textContent = '.qmodem-badge{display:inline-flex;align-items:center;gap:.3rem;padding:.28rem .72rem;border-radius:999px;font-family:inherit;font-size:.84rem;font-weight:500;line-height:1.35;vertical-align:middle;white-space:nowrap;border:1px solid var(--border-color,var(--border-color-medium,var(--borderColor,rgba(127,127,127,.25))));background:var(--surface-muted,var(--background-color-medium,var(--inputbgColor,rgba(127,127,127,.08))));color:var(--text-strong,var(--text-color-high,var(--textColor,inherit)))}.qmodem-badge--success{background:#2e7d32;border-color:#2e7d32;color:#fff}.qmodem-badge--warning{background:#d97706;border-color:#d97706;color:#fff}.qmodem-badge--info{background:#1565c0;border-color:#1565c0;color:#fff}.qmodem-badge--neutral{background:var(--surface-muted,var(--background-color-medium,var(--inputbgColor,rgba(127,127,127,.08))));border-color:var(--border-color,var(--border-color-medium,var(--borderColor,rgba(127,127,127,.25))));color:var(--muted-text,var(--text-color-medium,var(--textColor,inherit)))}';
	document.head.appendChild(st);
}

function renderStatusContent(statusSection, s) {
	ensureBadgeStyles();
	var stateText;
	var badgeClass = 'qmodem-badge qmodem-badge--neutral';
	if (!s || typeof s !== 'object') {
		s = {};
		stateText = _('Unavailable');
		badgeClass = 'qmodem-badge qmodem-badge--warning';
	} else if (!s.enabled) {
		stateText = _('Disabled');
	} else if (s.reason) {
		stateText = _('Not applied') + ': ' + translateReason(s.reason);
		badgeClass = 'qmodem-badge qmodem-badge--warning';
	} else if (s.config_generation !== s.applied_generation) {
		stateText = _('Policy pending');
		badgeClass = 'qmodem-badge qmodem-badge--info';
	} else if (s.active) {
		stateText = _('Policy applied');
		badgeClass = 'qmodem-badge qmodem-badge--success';
	} else {
		stateText = _('Waiting');
		badgeClass = 'qmodem-badge qmodem-badge--warning';
	}

	var modeText = s.mode === 'failover' ? _('Failover') : (s.mode === 'balance' ? _('Load balancing') : (s.mode || '—'));
	var activeMembers = Array.isArray(s.active_members) && s.active_members.length > 0
		? s.active_members.join(', ') : '—';

	var summary = E('div', { 'style': 'display:flex;gap:.75rem;flex-wrap:wrap;align-items:center;margin-bottom:.75rem;' }, [
		E('span', { 'class': badgeClass }, [ stateText ]),
		E('span', {}, [ _('Mode') + ': ' + modeText ]),
		E('span', {}, [ _('Active members') + ': ' + activeMembers ])
	]);

	var members = Array.isArray(s.members) ? s.members : [];
	var rows = members.length ? members.map(function(row) {
		var healthy = Boolean(row.health && row.health.healthy);
		var reasonStr = translateReason(row.reason);
		var healthLabel = healthy ? _('Healthy') : _('Unavailable');
		if (reasonStr)
			healthLabel += ' (' + reasonStr + ')';
		return E('tr', { 'class': 'tr cbi-section-table-row' }, [
			E('td', { 'class': 'td', 'data-title': _('Member') }, [ row.id || (row.kind && row.target ? (row.kind + ':' + row.target) : '—') ]),
			E('td', { 'class': 'td', 'data-title': _('Interface') }, [ row.interface || row.target || '—' ]),
			E('td', { 'class': 'td', 'data-title': _('Gateway') }, [ row.gateway || '—' ]),
			E('td', { 'class': 'td', 'data-title': _('Health') }, [
				E('span', { 'class': 'qmodem-badge ' + (healthy ? 'qmodem-badge--success' : 'qmodem-badge--warning') }, [ healthLabel ])
			]),
			E('td', { 'class': 'td', 'data-title': _('State') }, [ row.selected ? _('Participating') : _('Standby') ]),
			E('td', { 'class': 'td', 'data-title': _('Effective weight') }, [ String(row.selected ? (row.effective_weight || 0) : 0) ])
		]);
	}) : [
		E('tr', { 'class': 'tr placeholder' }, [
			E('td', { 'class': 'td', 'colspan': '6' }, _('No uplink members reported yet.'))
		])
	];

	var table = E('table', { 'class': 'table cbi-section-table' }, [
		E('thead', {}, [
			E('tr', { 'class': 'tr cbi-section-table-titles' }, [
				E('th', { 'class': 'th' }, _('Member')),
				E('th', { 'class': 'th' }, _('Interface')),
				E('th', { 'class': 'th' }, _('Gateway')),
				E('th', { 'class': 'th' }, _('Health')),
				E('th', { 'class': 'th' }, _('State')),
				E('th', { 'class': 'th' }, _('Effective weight'))
			])
		]),
		E('tbody', {}, rows)
	]);

	dom.content(statusSection, [
		E('h3', {}, _('Runtime Status')),
		E('div', { 'class': 'cbi-section-node', 'style': 'padding:0 var(--section-inset,.75rem) .75rem;' }, [
			summary,
			E('div', { 'class': 'qmodem-table-wrap', 'style': 'overflow-x:auto;-webkit-overflow-scrolling:touch;' }, [ table ])
		])
	]);
}

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('qmodem_uplink'),
			uci.load('network'),
			uci.load('qmodem'),
			L.resolveDefault(callStatus(), null)
		]);
	},

	render: function(data) {
		var statusSection = E('div', { 'class': 'cbi-section' });
		renderStatusContent(statusSection, data[3]);
		var lastPollAt = Date.now();
		poll.add(function() {
			if (Date.now() - lastPollAt < 1500)
				return Promise.resolve();
			lastPollAt = Date.now();
			return L.resolveDefault(callStatus(), null).then(function(res) {
				renderStatusContent(statusSection, res);
			});
		}, 5);

		var m = new form.Map('qmodem_uplink', _('Uplink Balancing'),
			_('Distribute new IPv4 connections across WAN and cellular uplinks. Each connection keeps its exit. Software forwarding is used while enabled. Disable mwan3 before enabling this manager.'));
		var s = m.section(form.NamedSection, 'main', 'manager', _('General Settings'));
		s.option(form.Flag, 'enabled', _('Enable manager')).rmempty = false;

		var o = s.option(form.ListValue, 'mode', _('Mode'));
		o.value('balance', _('Load balancing'));
		o.value('failover', _('Failover'));
		o.default = 'balance';

		o = s.option(form.Value, 'interval', _('Probe interval (s)'));
		o.default = '10'; o.datatype = 'range(1,300)'; o.rmempty = false;

		o = s.option(form.Value, 'timeout', _('Probe timeout (s)'));
		o.default = '2'; o.datatype = 'range(1,10)'; o.rmempty = false;

		o = s.option(form.Value, 'fail_threshold', _('Failures before removal'));
		o.default = '3'; o.datatype = 'range(1,30)'; o.rmempty = false;

		o = s.option(form.Value, 'recover_threshold', _('Successes before recovery'));
		o.default = '3'; o.datatype = 'range(1,30)'; o.rmempty = false;

		o = s.option(form.Value, 'stable_seconds', _('Recovery stability (s)'));
		o.default = '60'; o.datatype = 'range(0,3600)'; o.rmempty = false;

		o = s.option(form.DynamicList, 'targets', _('Probe targets'));
		o.datatype = 'ip4addr';
		o.rmempty = false;

		var wiredIfaces = uci.sections('network', 'interface').filter(function(n) {
			return ['lan', 'loopback'].indexOf(n['.name']) === -1 && !n.modem_config && n.proto !== 'none';
		});
		var modems = uci.sections('qmodem', 'modem-device');
		var targetLabels = {};
		wiredIfaces.forEach(function(n) {
			targetLabels['wired:' + n['.name']] = _('WAN') + ': ' + n['.name'];
		});
		modems.forEach(function(n) {
			var label = n.alias ? (n.alias + ' (' + (n.name || n['.name']) + ')') : (n.name || n['.name']);
			targetLabels['modem:' + n['.name']] = _('Cellular') + ': ' + label;
		});

		s = m.section(form.GridSection, 'member', _('Uplinks'),
			_('Lower priority values win; healthy members at the same priority share new connections by weight. Keep offline members to preserve their configuration.'));
		s.addremove = true;
		s.anonymous = true;

		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o.default = '1';
		o.rmempty = false;
		o.editable = true;

		o = s.option(form.ListValue, 'kind', _('Type'));
		o.value('wired', _('WAN'));
		o.value('modem', _('Cellular'));

		o = s.option(form.Value, 'target', _('Interface or modem instance'));
		wiredIfaces.forEach(function(n) { o.value(n['.name'], _('WAN') + ': ' + n['.name']); });
		modems.forEach(function(n) {
			var label = n.alias ? (n.alias + ' (' + (n.name || n['.name']) + ')') : (n.name || n['.name']);
			o.value(n['.name'], _('Cellular') + ': ' + label);
		});
		o.rmempty = false;
		o.datatype = 'uciname';

		o = s.option(form.Value, 'priority', _('Priority'));
		o.default = '10';
		o.datatype = 'range(1,65535)';
		o.rmempty = false;

		o = s.option(form.Value, 'weight', _('Weight'));
		o.default = '1';
		o.datatype = 'range(1,255)';
		o.rmempty = false;

		// Rule targets come from configured member IDs (preserving any existing value).
		var ruleTargets = [];
		var seenTarget = {};
		uci.sections('qmodem_uplink', 'member').forEach(function(mem) {
			if (!mem.kind || !mem.target)
				return;
			var key = mem.kind + ':' + mem.target;
			if (!seenTarget[key]) {
				seenTarget[key] = true;
				ruleTargets.push({ value: key, label: targetLabels[key] || key });
			}
		});
		uci.sections('qmodem_uplink', 'rule').forEach(function(rule) {
			if (rule.target && !seenTarget[rule.target]) {
				seenTarget[rule.target] = true;
				ruleTargets.push({ value: rule.target, label: targetLabels[rule.target] || rule.target });
			}
		});

		s = m.section(form.GridSection, 'rule', _('Fixed exit rules'),
			_('First matching rule wins. An unavailable fixed exit blocks matching connections. Rules affect new connections.'));
		s.addremove = true;
		s.anonymous = true;
		s.sortable = true;

		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o.default = '1';
		o.rmempty = false;
		o.editable = true;

		o = s.option(form.Value, 'src', _('Source IPv4/CIDR'));
		o.datatype = 'or(ip4addr,cidr4)';

		o = s.option(form.Value, 'dest', _('Destination IPv4/CIDR'));
		o.datatype = 'or(ip4addr,cidr4)';

		o = s.option(form.ListValue, 'proto', _('Protocol'));
		o.value('all', _('All'));
		o.value('tcp', 'TCP');
		o.value('udp', 'UDP');
		o.value('icmp', 'ICMP');
		o.default = 'all';

		o = s.option(form.Value, 'src_port', _('Source port'));
		o.datatype = 'range(1,65535)';
		o.depends('proto', 'tcp');
		o.depends('proto', 'udp');
		o.modalonly = true;

		o = s.option(form.Value, 'dest_port', _('Destination port'));
		o.datatype = 'range(1,65535)';
		o.depends('proto', 'tcp');
		o.depends('proto', 'udp');
		o.modalonly = true;

		o = s.option(form.ListValue, 'target', _('Fixed exit'));
		ruleTargets.forEach(function(t) { o.value(t.value, t.label); });
		var origRenderWidget = form.ListValue.prototype.renderWidget;
		o.renderWidget = function(section_id, option_index, cfgvalue) {
			var liveList = [];
			var liveSeen = {};
			this.keylist = [];
			this.vallist = [];
			uci.sections('qmodem_uplink', 'member').forEach(function(mem) {
				if (!mem.kind || !mem.target)
					return;
				var key = mem.kind + ':' + mem.target;
				if (!liveSeen[key]) {
					liveSeen[key] = true;
					liveList.push({ value: key, label: targetLabels[key] || key });
				}
			});
			uci.sections('qmodem_uplink', 'rule').forEach(function(rule) {
				if (rule.target && !liveSeen[rule.target]) {
					liveSeen[rule.target] = true;
					liveList.push({ value: rule.target, label: targetLabels[rule.target] || rule.target });
				}
			});
			if (cfgvalue && !liveSeen[cfgvalue])
				liveList.push({ value: cfgvalue, label: targetLabels[cfgvalue] || cfgvalue });
			var selfOpt = this;
			liveList.forEach(function(t) { selfOpt.value(t.value, t.label); });
			return origRenderWidget.call(this, section_id, option_index, cfgvalue);
		};
		o.optional = true;
		o.validate = function(section_id, value) {
			return value ? true : _('Add an uplink member first.');
		};

		return m.render().then(function(mapNode) {
			if (typeof document !== 'undefined' && document.head && !document.querySelector('link[data-qmodem-css="1"]')) {
				var link = document.createElement('link');
				link.rel = 'stylesheet';
				link.href = L.resource('qmodem/qmodem-next.css');
				link.setAttribute('data-qmodem-css', '1');
				document.head.appendChild(link);
			}
			mapNode.classList.add('qmodem-view');
			var descr = mapNode.querySelector('.cbi-map-descr');
			if (descr && descr.parentNode)
				descr.parentNode.insertBefore(statusSection, descr.nextSibling);
			else
				mapNode.insertBefore(statusSection, mapNode.firstChild);
			return mapNode;
		});
	}
});
