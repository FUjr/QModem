'use strict';
'require view';
'require form';
'require uci';

return view.extend({
	load: function() {
		return Promise.all([
			uci.load('qmodem_ttl'),
			L.resolveDefault(uci.load('firewall'), null)
		]);
	},

	render: function() {
		var swOffload = uci.get_first('firewall', 'defaults', 'flow_offloading');
		var hwOffload = uci.get_first('firewall', 'defaults', 'flow_offloading_hw');
		var swOn = (swOffload === '1' || swOffload === 1);
		var hwOn = swOn && (hwOffload === '1' || hwOffload === 1);

		var offloadNotice = null;
		if (swOn || hwOn) {
			var modeText = (swOn && hwOn)
				? _('software and hardware flow offloading')
				: (hwOn ? _('hardware flow offloading') : _('software flow offloading'));
			offloadNotice = E('div', {
				'class': 'qmodem-notice qmodem-notice--warning',
				'style': 'position:static;left:auto;transform:none;display:block;width:auto;max-width:100%;box-sizing:border-box;padding:.6rem .85rem;margin:.5rem 0 .75rem 0;border-radius:6px;border:1px solid rgba(237,108,2,.42);background:rgba(237,108,2,.12);line-height:1.45;'
			}, [
				E('p', { 'style': 'margin:0;' }, [
					E('strong', {}, _('Warning:') + ' '),
					_('Detected %s enabled in firewall defaults. While TTL modification is active, connections through br-lan are excluded from fw4 flow offloading; other acceleration modules may still bypass TTL modification.').format(modeText)
				])
			]);
		}

		var notesSection = E('div', { 'class': 'cbi-section' }, [
			E('h3', {}, _('Important Notes')),
			E('div', { 'class': 'cbi-section-node', 'style': 'padding:0 var(--section-inset,.75rem) .75rem;' }, [
				E('ul', { 'style': 'list-style:disc outside;padding-left:1.5rem;margin:.5rem 0;' }, [
					E('li', { 'style': 'list-style:disc outside;margin:.3rem 0;line-height:1.45;' }, _('TTL modification applies to traffic from br-lan while QModem is dialing or connected.')),
					E('li', { 'style': 'list-style:disc outside;margin:.3rem 0;line-height:1.45;' }, _('While active, TTL modification excludes connections through br-lan from fw4 flow offloading.')),
					E('li', { 'style': 'list-style:disc outside;margin:.3rem 0;line-height:1.45;' }, _('This may affect network performance on some devices.')),
					E('li', { 'style': 'list-style:disc outside;margin:.3rem 0;line-height:1.45;' }, _('Other acceleration modules such as NSS ECM and SFE may bypass TTL modification.')),
					E('li', { 'style': 'list-style:disc outside;margin:.3rem 0;line-height:1.45;' }, _('Settings will take effect after saving and applying changes.'))
				])
			])
		]);

		var m = new form.Map('qmodem_ttl', _('TTL Configuration'),
			_('Configure TTL/Hop Limit settings to modify outgoing packet TTL values. This can help bypass carrier restrictions on tethering.'));
		var s = m.section(form.NamedSection, 'main', 'main', _('Global TTL Settings'));

		var o = s.option(form.Flag, 'enable', _('Enable TTL Modification'));
		o.default = '0';
		o.rmempty = false;
		o.description = _('Enable or disable TTL/Hop Limit modification for outgoing packets.');

		o = s.option(form.Value, 'ttl', _('TTL Value'));
		o.datatype = 'range(1,255)';
		o.default = '64';
		o.placeholder = '64';
		o.rmempty = false;
		o.description = _('Set the TTL (Time To Live) value for IPv4 packets and Hop Limit for IPv6 packets. Common values: 64 (Linux default), 128 (Windows default).');

		return m.render().then(function(mapNode) {
			if (typeof document !== 'undefined' && document.head && !document.querySelector('link[data-qmodem-css="1"]')) {
				var link = document.createElement('link');
				link.rel = 'stylesheet';
				link.href = L.resource('qmodem/qmodem-next.css');
				link.setAttribute('data-qmodem-css', '1');
				document.head.appendChild(link);
			}
			mapNode.classList.add('qmodem-view');
			if (offloadNotice) {
				var descr = mapNode.querySelector('.cbi-map-descr');
				if (descr && descr.parentNode)
					descr.parentNode.insertBefore(offloadNotice, descr.nextSibling);
				else
					mapNode.insertBefore(offloadNotice, mapNode.firstChild);
			}
			mapNode.appendChild(notesSection);
			return mapNode;
		});
	}
});
