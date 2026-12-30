'use strict';
'require view';
'require form';
'require uci';
'require rpc';
'require ui';
'require qmodem.qmodem as qmodem';
'require qmodem.modem_cfg as modemCfg';

var callScanPcie = rpc.declare({
	object: 'qmodem',
	method: 'scan_pcie'
});

var callScanUsb = rpc.declare({
	object: 'qmodem',
	method: 'scan_usb'
});

var callScanAll = rpc.declare({
	object: 'qmodem',
	method: 'scan_all'
});

var callGetPcieDevices = rpc.declare({
	object: 'qmodem',
	method: 'get_pcie_devices'
});

var callGetUsbDevices = rpc.declare({
	object: 'qmodem',
	method: 'get_usb_devices'
});

var callGetLeds = rpc.declare({
	object: 'qmodem',
	method: 'get_leds'
});

var callGetNetworkInterfaces = rpc.declare({
	object: 'qmodem',
	method: 'get_network_interfaces'
});

var callGetTtyPorts = rpc.declare({
	object: 'qmodem',
	method: 'get_tty_ports'
});

var callGetAvailableDevices = rpc.declare({
	object: 'qmodem',
	method: 'get_available_devices'
});

var callRemoveModem = rpc.declare({
	object: 'qmodem',
	method: 'remove_modem',
	params: ['config_section'],
	expect: { }
});

var callUciGetSection = rpc.declare({
	object: 'uci',
	method: 'get',
	params: ['config', 'section']
});

return view.extend({
	load: function() {
		qmodem.ensureStylesheet();
		return Promise.all([
			uci.load('qmodem'),
			L.resolveDefault(callGetPcieDevices(), { devices: [] }),
			L.resolveDefault(callGetUsbDevices(), { devices: [] }),
			L.resolveDefault(callGetLeds(), { leds: [] }),
			L.resolveDefault(callGetNetworkInterfaces(), { interfaces: [] }),
			L.resolveDefault(callGetTtyPorts(), { ports: [] }),
			L.resolveDefault(callGetAvailableDevices(), { devices: {} })
		]).then(L.bind(function(results) {
			this.pcieDevices = results[1] && Array.isArray(results[1].devices) ? results[1].devices : [];
			this.usbDevices = results[2] && Array.isArray(results[2].devices) ? results[2].devices : [];
			this.leds = results[3] && Array.isArray(results[3].leds) ? results[3].leds : [];
			this.networkInterfaces = results[4] && Array.isArray(results[4].interfaces) ? results[4].interfaces : [];
			this.ttyPorts = results[5] && Array.isArray(results[5].ports) ? results[5].ports : [];
			this.availableDevices = results[6] && results[6].devices ? results[6].devices : {};
			return results;
		}, this));
	},

	runManualScan: function(scanFn, waitMsg, okMsg, failMsg, errPrefix) {
		ui.showModal(_('Scanning'), [
			E('p', { 'class': 'spinning' }, waitMsg)
		]);
		return scanFn().then(function(res) {
			ui.hideModal();
			if (res && res.code === 0) {
				ui.addNotification(null, E('p', (res.message || okMsg) + ' ' + _('Refresh the page after the scan finishes to see updated devices.')), 'info');
			} else {
				var msg = (res && res.message) || failMsg;
				if (res && res.output)
					msg += ' - ' + res.output;
				ui.addNotification(null, E('p', msg), 'warning');
			}
		}).catch(function(err) {
			ui.hideModal();
			ui.addNotification(null, E('p', [ errPrefix + ' ' + (err.message || err) ]), 'error');
		});
	},

	pollModemRemoval: function(section_id, triesLeft) {
		var self = this;
		if (triesLeft <= 0) {
			ui.addNotification(null, E('p', [ _('Modem removal is still running in the background. Please refresh later.') ]), 'warning');
			return;
		}
		window.setTimeout(function() {
			callUciGetSection('qmodem', section_id).then(function(res) {
				var deleted = (res === 4) || (res && typeof res === 'object' && !res.values);
				if (deleted) {
					var row = document.querySelector('tr[data-sid="' + section_id + '"]');
					if (row && row.parentNode)
						row.parentNode.removeChild(row);
					if (uci.state && uci.state.values && uci.state.values.qmodem)
						delete uci.state.values.qmodem[section_id];
					if (uci.state && uci.state.changes && uci.state.changes.qmodem)
						delete uci.state.changes.qmodem[section_id];
					ui.addNotification(null, E('p', [ _('Modem device removed successfully') ]), 'info');
				} else {
					self.pollModemRemoval(section_id, triesLeft - 1);
				}
			}).catch(function() {
				self.pollModemRemoval(section_id, triesLeft - 1);
			});
		}, 1000);
	},

	render: function() {
		qmodem.ensureStylesheet();
		var self = this;
		var m, s, o;

		m = new form.Map('qmodem', _('QModem Settings'));

		// ===========================================
		// Modem Probe Settings (Tabbed)
		// ===========================================
		s = m.section(form.NamedSection, 'main', 'main', _('Modem Probe Settings'));
		s.tab('general', _('General Settings'));
		s.tab('scan', _('Scan Timing'));
		s.tab('manual', _('Manual Scan'));

		o = s.taboption('general', form.Flag, 'at_tool', _('Alternative AT Tools'));
		o.description = _('If enabled, using alternative AT Tools');
		o.default = '0';

		o = s.taboption('general', form.Value, 'start_delay', _('Delay Start'));
		o.description = _('Units: seconds');
		o.datatype = 'and(uinteger,min(0),max(99))';
		o.default = '0';
		o.placeholder = '0';

		o = s.taboption('general', form.Flag, 'block_auto_probe', _('Block Auto Probe/Remove'));
		o.description = _('If enabled, the modem auto scan will be blocked.');
		o.default = '0';

		o = s.taboption('general', form.Flag, 'enable_pcie_scan', _('Enable PCIe Scan'));
		o.description = _('Once enabled, the PCIe ports will be scanned on every boot.');
		o.default = '0';

		o = s.taboption('general', form.Flag, 'enable_usb_scan', _('Enable USB Scan'));
		o.description = _('Once enabled, the USB ports will be scanned on every boot.');
		o.default = '1';
		o.rmempty = false;

		o = s.taboption('general', form.Flag, 'try_preset_usb', _('Try Preset USB Port'));
		o.description = _('Attempt to use pre-configured USB settings from the CPE vendor.');
		o.default = '0';

		o = s.taboption('general', form.Flag, 'try_preset_pcie', _('Try Preset PCIe Port'));
		o.description = _('Attempt to use pre-configured PCIe settings from the CPE vendor.');
		o.default = '0';

		o = s.taboption('scan', form.Value, 'scan_delay', _('Boot Scan Delay'));
		o.description = _('Delay automatic USB and PCIe scans after the scanner is ready, in seconds.');
		o.datatype = 'and(uinteger,min(0),max(300))';
		o.default = '0';
		o.placeholder = '0';

		o = s.taboption('scan', form.ListValue, 'scan_log_level', _('Scan Log Level'));
		o.value('debug', _('Debug'));
		o.value('info', _('Info'));
		o.value('notice', _('Notice'));
		o.value('warn', _('Warning'));
		o.value('err', _('Error'));
		o.default = 'info';

		o = s.taboption('scan', form.Value, 'scan_workers', _('Scan Workers'));
		o.datatype = 'and(uinteger,min(1),max(16))';
		o.default = '4';

		o = s.taboption('scan', form.Value, 'at_probe_workers', _('AT Probe Workers'));
		o.datatype = 'and(uinteger,min(1),max(16))';
		o.default = '4';

		o = s.taboption('scan', form.Value, 'at_timeout_fast', _('Fast AT Timeout'));
		o.description = _('Units: seconds');
		o.datatype = 'and(uinteger,min(1),max(30))';
		o.default = '2';

		o = s.taboption('scan', form.Value, 'at_timeout_model', _('Model AT Timeout'));
		o.description = _('Units: seconds');
		o.datatype = 'and(uinteger,min(1),max(60))';
		o.default = '8';

		o = s.taboption('scan', form.Value, 'hotplug_add_delay', _('Hotplug Add Delay'));
		o.description = _('Units: seconds');
		o.datatype = 'and(uinteger,min(0),max(60))';
		o.default = '8';

		o = s.taboption('scan', form.Value, 'add_retry_delay', _('Add Retry Delay'));
		o.description = _('Units: seconds');
		o.datatype = 'and(uinteger,min(0),max(60))';
		o.default = '8';

		o = s.taboption('scan', form.Value, 'add_retry_max', _('Add Retry Max'));
		o.datatype = 'and(uinteger,min(0),max(20))';
		o.default = '5';

		o = s.taboption('manual', form.Button, '_scan_pcie', _('Scan PCIe Manually'));
		o.inputstyle = 'apply';
		o.onclick = function() {
			return self.runManualScan(
				callScanPcie,
				_('Scanning PCIe ports, please wait...'),
				_('PCIe scan queued successfully.'),
				_('PCIe scan failed'),
				_('PCIe scan error:')
			);
		};

		o = s.taboption('manual', form.Button, '_scan_usb', _('Scan USB Manually'));
		o.inputstyle = 'apply';
		o.onclick = function() {
			return self.runManualScan(
				callScanUsb,
				_('Scanning USB ports, please wait...'),
				_('USB scan queued successfully.'),
				_('USB scan failed'),
				_('USB scan error:')
			);
		};

		o = s.taboption('manual', form.Button, '_scan_all', _('Scan ALL Manually'));
		o.inputstyle = 'apply';
		o.onclick = function() {
			return self.runManualScan(
				callScanAll,
				_('Scanning all ports, please wait...'),
				_('Full scan queued successfully.'),
				_('Full scan failed'),
				_('Full scan error:')
			);
		};

		// ===========================================
		// Modem Devices GridSection
		// ===========================================
		s = m.section(form.GridSection, 'modem-device', _('Modem Devices'));
		s.anonymous = true;
		s.sortable = true;
		s.modaltitle = L.bind(function(section_id) {
			var name = uci.get('qmodem', section_id, 'name');
			return _('Modem Device') + ': ' + (name || section_id);
		}, this);

		var availableDevices = this.availableDevices || {};

		s.addremove = true;
		s.handleAdd = function() {
			var deviceKeys = Object.keys(availableDevices);
			if (deviceKeys.length === 0) {
				ui.addNotification(null, E('p', _('No devices available. Please scan for devices first.')), 'warning');
				return;
			}

			var selectList = deviceKeys.map(function(key) {
				return E('option', { 'value': key }, availableDevices[key].label || key);
			});
			var deviceSelect = E('select', { 'id': 'device-select', 'class': 'cbi-input-select' }, selectList);

			ui.showModal(_('Add Modem Device'), [
				E('p', {}, _('Select a device to configure:')),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title', 'for': 'device-select' }, _('Available Devices')),
					E('div', { 'class': 'cbi-value-field' }, [ deviceSelect ])
				]),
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
							var selectedKey = deviceSelect.value;
							if (!selectedKey || uci.get('qmodem', selectedKey) != null) {
								ui.addNotification(null, E('p', _('Selected modem device already exists.')), 'warning');
								return;
							}
							var deviceInfo = availableDevices[selectedKey] || {};
							var sid = uci.add('qmodem', 'modem-device', selectedKey);
							uci.set('qmodem', sid, 'data_interface', deviceInfo.type || '');
							uci.set('qmodem', sid, 'path', deviceInfo.path || '');
							uci.set('qmodem', sid, 'use_ubus', '1');
							ui.hideModal();
							m.save(null, true).then(function() {
								ui.addNotification(null, E('p', [ _('Modem device added. Edit the new row to configure ports, then click Save & Apply.') ]), 'info');
							}).catch(function(err) {
								uci.remove('qmodem', sid);
								ui.addNotification(null, E('p', [ _('Failed to add modem device:') + ' ' + (err.message || err) ]), 'error');
							});
						}
					}, _('Add'))
				])
			]);
		};

		s.handleRemove = function(section_id) {
			return qmodem.confirmModal(
				_('Remove Modem Device'),
				_('Are you sure you want to remove this modem device? This cannot be rolled back with UCI.'),
				_('Remove'),
				'cbi-button-negative'
			).then(function(confirmed) {
				if (!confirmed)
					return;
				return callRemoveModem(section_id).then(function(res) {
					if (res && String(res.status) === '0' && !res.error) {
						var row = document.querySelector('tr[data-sid="' + section_id + '"]');
						if (row) {
							row.style.opacity = '0.5';
							row.querySelectorAll('button, input, select').forEach(function(el) {
								el.disabled = true;
							});
						}
						ui.addNotification(null, E('p', _('Modem removal queued. Waiting for backend cleanup...')), 'info');
						self.pollModemRemoval(section_id, 20);
					} else {
						var detail = (res && res.error) ? (': ' + res.error) : '';
						ui.addNotification(null, E('p', [ _('Modem device removal failed') + detail ]), 'error');
					}
				}).catch(function(err) {
					ui.addNotification(null, E('p', [ _('Modem device removal failed:') + ' ' + (err.message || err) ]), 'error');
				});
			});
		};

		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o.default = '1';
		o.modalonly = true;

		o = s.option(form.DummyValue, 'data_interface', _('Type'));
		o.modalonly = false;
		o.cfgvalue = function(section_id) {
			var type = uci.get('qmodem', section_id, 'data_interface') || '-';
			return type.toUpperCase();
		};

		o = s.option(form.Value, 'name', _('Model Name'));
		o.placeholder = _('e.g.') + ' RG500Q';
		o.rmempty = false;

		o = s.option(form.Value, 'alias', _('Alias'));
		o.placeholder = _('e.g.') + ' Modem1';
		o.editable = true;

		o = s.option(form.Value, 'at_port', _('AT Port'));
		o.placeholder = _('e.g.') + ' /dev/ttyUSB2';
		o.rmempty = false;
		if (this.ttyPorts && this.ttyPorts.length > 0) {
			this.ttyPorts.forEach(function(port) {
				o.value(port.id, port.label);
			});
		}

		o = s.option(form.Flag, 'soft_reboot', _('Soft Reboot'));
		o.description = _('Enable modem soft reboot');
		o.default = '0';
		o.rmempty = false;
		o.modalonly = true;

		o = s.option(form.Value, 'path', _('Device Path'));
		o.placeholder = _('e.g.') + ' /sys/bus/usb/devices/1-1';
		o.rmempty = false;
		o.readonly = true;
		o.modalonly = true;

		o = s.option(form.Value, 'sms_at_port', _('SMS AT Port'));
		o.placeholder = _('e.g.') + ' /dev/ttyUSB2';
		o.modalonly = true;
		if (this.ttyPorts && this.ttyPorts.length > 0) {
			this.ttyPorts.forEach(function(port) {
				o.value(port.id, port.label);
			});
		}

		o = s.option(form.Value, 'override_at_port', _('Override AT Port'));
		o.placeholder = _('e.g.') + ' /dev/ttyUSB3';
		o.modalonly = true;
		if (this.ttyPorts && this.ttyPorts.length > 0) {
			this.ttyPorts.forEach(function(port) {
				o.value(port.id, port.label);
			});
		}

		o = s.option(form.Flag, 'use_ubus', _('Use Ubus AT Daemon'));
		o.default = '1';
		o.rmempty = false;
		o.modalonly = true;

		o = s.option(form.ListValue, 'manufacturer', _('Manufacturer'));
		o.modalonly = true;
		o.optional = true;
		for (var mKey in modemCfg.manufacturers) {
			o.value(mKey, modemCfg.manufacturers[mKey]);
		}

		o = s.option(form.ListValue, 'platform', _('Platform'));
		o.modalonly = true;
		o.optional = true;
		for (var pKey in modemCfg.platforms) {
			o.value(pKey, modemCfg.platforms[pKey]);
		}

		o = s.option(form.DynamicList, 'modes', _('Supported Modes'));
		o.description = _('Supported driver modes (e.g., RNDIS/NCM/QMI/MBIM/ETH/PPP)');
		o.modalonly = true;
		o.optional = true;
		for (var modeKey in modemCfg.modes) {
			o.value(modeKey, modemCfg.modes[modeKey]);
		}

		o = s.option(form.DynamicList, 'disabled_features', _('Disabled Features'));
		o.description = _('Select features to disable for this modem.');
		o.modalonly = true;
		o.optional = true;
		for (var dfKey in modemCfg.disabled_features) {
			var dfVal = modemCfg.disabled_features[dfKey];
			o.value(dfKey, typeof dfVal === 'function' ? dfVal() : dfVal);
		}

		o = s.option(form.Value, 'wcdma_band', _('WCDMA Band'));
		o.placeholder = _('e.g.') + ' 1/2/5/8';
		o.modalonly = true;
		o.optional = true;

		o = s.option(form.Value, 'lte_band', _('LTE Band'));
		o.placeholder = _('e.g.') + ' 1/3/5/7/8/20';
		o.modalonly = true;
		o.optional = true;

		o = s.option(form.Value, 'nsa_band', _('NSA Band'));
		o.placeholder = _('e.g.') + ' 41/78';
		o.modalonly = true;
		o.optional = true;

		o = s.option(form.Value, 'sa_band', _('SA Band'));
		o.placeholder = _('e.g.') + ' 78/79';
		o.modalonly = true;
		o.optional = true;

		// ===========================================
		// Modem Slot Configuration
		// ===========================================
		s = m.section(form.GridSection, 'modem-slot', _('Modem Slot Configuration'));
		s.description = _('Configure physical slots for modem installation');
		s.anonymous = false;
		s.addremove = true;
		s.sortable = true;
		s.modaltitle = L.bind(function(section_id) {
			var slotId = uci.get('qmodem', section_id, 'slot');
			var alias = uci.get('qmodem', section_id, 'alias');
			return _('Modem Slot') + ': ' + (alias || slotId || section_id);
		}, this);

		o = s.option(form.ListValue, 'type', _('Slot Type'));
		o.value('usb', _('USB'));
		o.value('pcie', _('PCIe'));
		o.default = 'usb';
		o.editable = true;

		o = s.option(form.Value, 'slot', _('Slot ID'));
		o.description = _('Physical slot identifier (e.g., 1-1.4 for USB, 0000:01:00.0 for PCIe)');
		o.rmempty = false;
		o.editable = true;
		if (this.pcieDevices && this.pcieDevices.length > 0) {
			this.pcieDevices.forEach(function(device) {
				o.value(device.id, device.label);
			});
		}
		if (this.usbDevices && this.usbDevices.length > 0) {
			this.usbDevices.forEach(function(device) {
				o.value(device.id, device.label);
			});
		}

		o = s.option(form.Value, 'alias', _('Default Alias'));
		o.description = _('After setting this option, the first module loaded into this slot will automatically be assigned this default alias.');
		o.placeholder = _('e.g.') + ' Modem';
		o.editable = true;

		o = s.option(form.Value, 'default_metric', _('Default Metric'));
		o.description = _('The first module loaded into this slot will automatically be assigned this default metric.');
		o.datatype = 'range(1,255)';
		o.placeholder = _('e.g.') + ' 10';
		o.editable = true;

		o = s.option(form.Value, 'sim_led', _('SIM LED'));
		o.description = _('LED indicator for SIM card status');
		o.optional = true;
		o.modalonly = true;
		if (this.leds && this.leds.length > 0) {
			this.leds.forEach(function(led) {
				o.value(led.id, led.label);
			});
		}

		o = s.option(form.Value, 'net_led', _('Network LED'));
		o.description = _('LED indicator for network connection status');
		o.optional = true;
		o.modalonly = true;
		if (this.leds && this.leds.length > 0) {
			this.leds.forEach(function(led) {
				o.value(led.id, led.label);
			});
		}

		o = s.option(form.Value, 'ethernet_5g', _('5G Ethernet Interface'));
		o.description = _('For 5G modules using the Ethernet PHY connection, please specify the network interface name (e.g., eth0, eth1)');
		o.optional = true;
		o.modalonly = true;
		if (this.networkInterfaces && this.networkInterfaces.length > 0) {
			this.networkInterfaces.forEach(function(iface) {
				o.value(iface.id, iface.label);
			});
		}

		o = s.option(form.Value, 'bridge_port', _('Bridge Port'));
		o.description = _('Default bridge port for passthrough. Device-level bridge_port overrides this slot default.');
		o.optional = true;
		o.modalonly = true;
		if (this.networkInterfaces && this.networkInterfaces.length > 0) {
			this.networkInterfaces.forEach(function(iface) {
				o.value(iface.id, iface.label);
			});
		}

		o = s.option(form.Value, 'associated_usb', _('Associated USB'));
		o.description = _('For M.2 slots with both PCIe and USB support, specify the associated USB port (for ttyUSB access)');
		o.depends('type', 'pcie');
		o.optional = true;
		o.modalonly = true;
		if (this.usbDevices && this.usbDevices.length > 0) {
			this.usbDevices.forEach(function(device) {
				o.value(device.id, device.id);
			});
		}

		o = s.option(form.Value, 'gpio', _('Power GPIO'));
		o.description = _('GPIO pin for power control');
		o.optional = true;
		o.modalonly = true;

		o = s.option(form.Value, 'gpio_down', _('GPIO Value(Modem Power Down)'));
		o.depends({ gpio: /./ });
		o.placeholder = _('e.g.') + ' 0';
		o.modalonly = true;

		o = s.option(form.Value, 'gpio_up', _('GPIO Value(Modem Power Up)'));
		o.depends({ gpio: /./ });
		o.placeholder = _('e.g.') + ' 1';
		o.modalonly = true;

		// SIM Card Numbers Section (optional fallback bound by ICCID)
		s = m.section(form.TableSection, 'sim-card', _('SIM Card Numbers'),
			_('Optional fallback phone numbers bound by ICCID. Used when the SIM card does not store its own number (AT+CNUM empty). Hardware SIM number always takes priority.'));
		s.anonymous = true;
		s.addremove = true;

		o = s.option(form.Value, 'iccid', _('ICCID'));
		o.placeholder = _('e.g.') + ' 898603...';
		o.rmempty = false;
		o.validate = function(section_id, value) {
			var clean = String(value || '').replace(/[\s-]/g, '');
			return /^[A-Za-z0-9]{10,24}$/.test(clean)
				? true
				: _('Invalid ICCID (expected 10-24 alphanumeric characters)');
		};

		o = s.option(form.Value, 'sim_number', _('SIM Number'));
		o.placeholder = _('e.g.') + ' +8613800138000';
		o.rmempty = false;

		return m.render().then(function(rendered) {
			if (rendered && rendered.classList)
				rendered.classList.add('qmodem-view');
			return rendered;
		});
	}
});
