'use strict';
'require form';
'require network';
'require uci';

return network.registerProtocol('qmodem_runtime', {
	getI18n: function() {
		return _('QModem Managed Dial (IPv4/IPv6)');
	},

	getPackageName: function() {
		return 'qmodem';
	},

	isFloating: function() {
		return false;
	},

	isVirtual: function() {
		return false;
	},

	renderFormOptions: function(s) {
		var o;

		o = s.taboption('general', form.Value, 'modem_config',
			_('Modem Configuration'),
			_('QModem device section bound to this interface (IPv4/IPv6 addresses and routes are synced automatically by QModem).'));
		o.datatype = 'uciname';
		o.optional = false;
		o.rmempty = false;
		o.load = function(section_id) {
			var self = this;
			return L.resolveDefault(uci.load('qmodem'), null).then(function() {
				var sections = uci.sections('qmodem', 'modem-device') || [];
				self.keylist = [];
				self.vallist = [];
				sections.forEach(function(m) {
					var id = m['.name'];
					if (!id)
						return;
					var label = m.alias ? (m.alias + ' (' + (m.name || id) + ')') : (m.name || id);
					self.value(id, label + ' [' + id + ']');
				});
				return form.Value.prototype.load.call(self, section_id);
			});
		};

		o = s.taboption('general', form.ListValue, 'family',
			_('Address Family'),
			_('Select whether QModem manages the IPv4 or IPv6 stack on this interface.'));
		o.value('ipv4', 'IPv4');
		o.value('ipv6', 'IPv6');
		o.default = 'ipv4';
		o.rmempty = false;

		o = s.taboption('general', form.Flag, 'extendprefix',
			_('Extend prefix'),
			_('Extend 3GPP WAN interface /64 prefix via PD to LAN (RFC 7278).'));
		o.depends('family', 'ipv6');
		o.default = o.disabled;

		o = s.taboption('advanced', form.Flag, 'peerdns',
			_('Use DNS servers advertised by peer'),
			_('If unchecked, the advertised DNS server addresses are ignored'));
		o.default = o.enabled;

		o = s.taboption('advanced', form.Flag, 'sourcefilter',
			_('IPv6 source routing'),
			_('Automatically handle multiple uplink interfaces using source-based policy routing.'));
		o.depends('family', 'ipv6');
		o.default = o.enabled;
	}
});
