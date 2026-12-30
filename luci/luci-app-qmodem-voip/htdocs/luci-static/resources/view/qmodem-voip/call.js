'use strict';
'require view';
'require poll';
'require dom';
'require ui';
'require form';
'require rpc as luciRpc';
'require qmodem-voip.rpc as rpc';
'require qmodem-voip.reducer as reducer';
'require qmodem-voip.media as media';
'require qmodem-voip.surface as surface';

const POLL_SECONDS = 1, WORKLET_URL = L.resource('qmodem-voip/audio-worklet.js');
const STATE_LABELS = {
	disabled: _('Disabled'), idle: _('Ready'), outgoing_setup: _('Outgoing'), incoming_ringing: _('Incoming call'), early_media: _('Early media'), active: _('Active'), terminating: _('Ending call'), recovering: _('Recovering'), fault: _('Fault')
};
const STATE_STYLES = {
	outgoing_setup: 'warning', incoming_ringing: 'warning', early_media: 'warning', active: 'success', terminating: 'warning', recovering: 'warning', fault: 'error'
};

document.head.appendChild(E('link', { rel: 'stylesheet', type: 'text/css', href: L.resource('qmodem-voip/qmodem-voip.css') }));

function formatUrlHost(host) {
	return host && host.includes(':') && !host.startsWith('[') ? `[${host}]` : host;
}

function translateDiagnostic(msg) {
	if (!msg)
		return '';
	const raw = String(msg).trim();
	const prefixMatch = raw.match(/^(FAULT|WARNING):\s*(.*)$/);
	if (prefixMatch) {
		const prefix = prefixMatch[1] === 'FAULT' ? _('Fault') : _('Warning');
		const rest = prefixMatch[2];
		return `${prefix}: ${translateDiagnostic(rest)}`;
	}
	switch (raw) {
	case 'probe_timeout':
		return _('Hardware probe timed out.');
	case 'probe_in_progress':
		return _('Hardware probe is already in progress.');
	case 'probe_pipe_failed':
		return _('Failed to open hardware probe pipe.');
	case 'probe_fork_failed':
		return _('Failed to start hardware probe process.');
	case 'probe_loop_failed':
		return _('Hardware probe loop failed.');
	case 'no USB audio / voice profile available for this modem':
		return _('No USB audio or voice profile is available for this modem.');
	case 'no matching modem voice profile':
		return _('No matching modem voice profile.');
	case 'unsupported experimental modem prerequisites':
		return _('Unsupported experimental modem prerequisites.');
	default:
		return raw;
	}
}

return view.extend({
	async load() {
		this.state = reducer.initialState();
		this.rpc = rpc;
		this.media = media.createMediaClient({
			issueToken: rpc.issueMediaToken,
			onDisconnect: () => {
				this.mediaAttached = false;
				this.mediaRetryAt = Date.now() + 1500;
				if (this.root)
					this.updateView();
			}
		});
		const firstStatus = await L.resolveDefault(rpc.status(), {});
		this.modems = firstStatus.modems || [];
		this.selectedModem = this.modems[0]?.modem_id || null;
		if (this.selectedModem)
			rpc.selectModem(this.selectedModem);
		const results = await Promise.all([
			L.resolveDefault(rpc.capabilities(), {}),
			(this.selectedModem && firstStatus.modem_id !== this.selectedModem)
				? L.resolveDefault(rpc.status(), firstStatus)
				: Promise.resolve(firstStatus),
			L.resolveDefault(rpc.callHistory(), { calls: [] })
		]);
		this.refreshSeq = 0;
		this.refreshInFlight = false;
		this.pollTicks = 0;
		this.isReadonly = typeof L.hasViewPermission === 'function' ? !L.hasViewPermission() : false;
		this.history = Array.isArray(results[2]?.calls) ? results[2].calls : [];
		this.historyFilter = 'all';
		this.historySeq = 0;
		this.historyClearing = false;
		this.deletingKeys = new Set();
		this.capabilityPending = !results[0] || Object.keys(results[0]).length === 0;
		this.capabilityRetryAt = 0;
		this.dispatch({ type: 'CAPABILITIES', value: results[0] });
		this.dispatch({ type: 'SNAPSHOT', value: results[1] });
		return results;
	},

	createServiceMap() {
		const voiceMap = new form.Map('qmodem_voip');
		const groupName = this.state.snapshot?.group || '';
		const sectionId = groupName || 'main';
		const sectionType = groupName ? 'modem' : 'main';
		const section = voiceMap.section(form.NamedSection, sectionId, sectionType,
			_('Call service'),
			_('Changes are stored in UCI and take effect after Save & Apply.'));
		section.anonymous = true;
		section.addremove = false;
		const enabled = section.option(form.Flag, 'enabled',
			_('Enable experimental call service'));
		enabled.default = '0';
		enabled.rmempty = false;
		enabled.description = _('Starts modem voice preparation and browser media support.');
		const webSection = (sectionId === 'main')
			? section
			: voiceMap.section(form.NamedSection, 'main', 'main', _('Global web access'));
		if (webSection !== section) {
			webSection.anonymous = true;
			webSection.addremove = false;
		}
		const webEnabled = webSection.option(form.Flag, 'web_enabled',
			_('Enable HTTPS and WebSocket media access'));
		webEnabled.default = '0';
		webEnabled.rmempty = false;
		webEnabled.description = _('Enables the uhttpd HTTPS listener used by browser WSS media.');
		const allowExp = section.option(form.Flag, 'allow_experimental',
			_('Allow experimental audio profiles'));
		allowExp.default = '0';
		allowExp.rmempty = false;
		allowExp.description = _('Permit zero-NV Track A generic audio profiles (UAC, ALSA card, or external PCM) when no verified profile matches.');
		const modemIdOpt = section.option(form.Value, 'modem_id', _('Local modem ID'));
		modemIdOpt.optional = true;
		modemIdOpt.placeholder = '1_1';
		modemIdOpt.datatype = 'uciname';
		modemIdOpt.description = _('Optional UCI qmodem section name to bind this voice service.');
		const ifaceOpt = section.option(form.Value, 'interface', _('Listening interface'));
		ifaceOpt.default = 'lan';
		ifaceOpt.rmempty = false;
		ifaceOpt.description = _('OpenWrt network interface providing the WSS media listener address.');
		const alsaOpt = section.option(form.Value, 'alsa_device', _('ALSA device (optional)'));
		alsaOpt.optional = true;
		alsaOpt.placeholder = 'hw:0,0';
		alsaOpt.description = _('Explicit ALSA device for onboard codec or I2S audio paths.');
		const groupIdx = Math.max(0, (this.modems || []).findIndex((m) => m.modem_id === this.selectedModem));
		const defaultMediaPort = String(9443 + groupIdx);
		const mediaPortOpt = section.option(form.Value, 'media_port', _('WSS media port'));
		mediaPortOpt.datatype = 'range(1024,65535)';
		mediaPortOpt.default = defaultMediaPort;
		mediaPortOpt.placeholder = defaultMediaPort;
		mediaPortOpt.description = _('Direct TLS WebSocket port served by voipd for browser audio.');
		if (this.state.capabilities) {
			const backends = Array.isArray(this.state.capabilities.available_backends)
				? this.state.capabilities.available_backends : [];
			const canReprobe = Boolean(this.state.capabilities.can_reprobe);
			const backendLabels = {
				uac: _('Native UAC only'),
				serial_pcm: _('Native PCM only'),
				pcm_socket: _('External PCM socket only'),
				alsa_card: _('ALSA audio card only')
			};
			if (backends.length > 1 || Boolean(this.state.snapshot?.audio_policy)) {
				const policy = section.option(form.ListValue, 'audio_policy', _('Audio backend policy'));
				if (backends.length > 1)
					policy.value('auto', _('Automatic (preferred backend)'));
				(backends.length > 0 ? backends : [ 'uac', 'serial_pcm' ]).forEach((item) => {
					if (backendLabels[item])
						policy.value(item, backendLabels[item]);
				});
				policy.default = backends[0] || 'uac';
				policy.rmempty = false;
				policy.description = _('Selects the modem audio backend. Changes wait until the call ends.');
			}
			if (canReprobe) {
				const probe = section.option(form.Button, '_audio_probe', _('Recheck native audio'));
				probe.inputtitle = _('Probe while idle');
				probe.onclick = async () => {
					try {
						const response = await this.rpc.reprobeAudio();
						if (typeof response === 'number' && response !== 0)
							this.showError({ error: 'unsupported', message: `ubus status ${response}` });
						else if (response?.status === 'error')
							this.showError(response);
						this.capabilityPending = true;
						this.capabilityRetryAt = 0;
						await this.refresh({ force: true });
					}
					catch (error) {
						this.showError({ error: error.code || 'unknown', message: error.message });
					}
				};
			}
		}
		this.serviceMap = voiceMap;
		this.serviceOption = enabled;
		return voiceMap;
	},

	dispatch(action) {
		this.state = reducer.reduce(this.state, action);
		if (this.root)
			this.updateView();
	},

	async refresh(opts) {
		const force = Boolean(opts && opts.force);
		if (this.mediaConnecting || (this.refreshInFlight && !force))
			return null;
		const seq = force ? ++this.refreshSeq : this.refreshSeq;
		const modemId = this.selectedModem;
		this.refreshInFlight = true;
		try {
			if (this.capabilityPending && Date.now() >= this.capabilityRetryAt) {
				this.capabilityRetryAt = Date.now() + 2000;
				const capabilities = await L.resolveDefault(rpc.capabilities(), null);
				if (seq !== this.refreshSeq || modemId !== this.selectedModem)
					return null;
				if (capabilities && Object.keys(capabilities).length !== 0) {
					this.capabilityPending = false;
					this.dispatch({ type: 'CAPABILITIES', value: capabilities });
					if (this.serviceMapNode) {
						this.serviceMapNode.replaceChildren(await this.createServiceMap().render());
						if (this.refs)
							this.refs.serviceSwitch = this.serviceMapNode.querySelector('input[type="checkbox"]') || null;
						this.updateView();
					}
				}
			}
			const request = L.resolveDefault(rpc.status(), null);
			this.statusRequest = request;
			const prevState = this.state.snapshot?.state;
			const snapshot = await request;
			if (this.statusRequest === request)
				this.statusRequest = null;
			if (seq !== this.refreshSeq || modemId !== this.selectedModem)
				return null;
			if (snapshot) {
				this.dispatch({ type: 'SNAPSHOT', value: snapshot });
				if (prevState && prevState !== 'idle' && prevState !== 'disabled' &&
					(snapshot.state === 'idle' || snapshot.state === 'disabled'))
					void this.refreshHistory();
				await this.syncMedia();
			}
			return this.state.snapshot;
		}
		finally {
			if (seq === this.refreshSeq)
				this.refreshInFlight = false;
		}
	},

	pollCadenceTicks() {
		if (typeof document !== 'undefined' && document.hidden)
			return 5;
		const st = this.state.snapshot?.state || 'disabled';
		if (st === 'disabled' || st === 'fault')
			return 5;
		if (st === 'idle')
			return 2;
		return 1;
	},

	historyEntryKey(call) {
		if (call && call.id)
			return `id:${call.id}`;
		return `legacy:${call?.started_at}:${call?.ended_at}:${call?.direction}:${call?.remote_number || ''}:${call?.duration_seconds || 0}:${call?.result || ''}`;
	},

	syncHistoryControls() {
		if (!this.refs)
			return;
		const readonly = Boolean(this.isReadonly);
		if (this.refs.historyActionsHeader)
			this.refs.historyActionsHeader.hidden = readonly;
		if (this.refs.historyClear) {
			const hasRows = (this.history || []).length > 0;
			const busy = Boolean(this.historyClearing) || (this.deletingKeys && this.deletingKeys.size > 0);
			this.refs.historyClear.hidden = readonly;
			this.refs.historyClear.disabled = readonly || busy || !hasRows || Boolean(this.incomingModalOpen);
			this.refs.historyClear.classList.toggle('spinning', Boolean(this.historyClearing));
		}
		if (this.refs.historyBody) {
			this.refs.historyBody.querySelectorAll('button[data-history-key]').forEach((btn) => {
				const key = btn.dataset.historyKey;
				const deleting = Boolean(this.deletingKeys && this.deletingKeys.has(key));
				btn.disabled = Boolean(readonly || this.historyClearing || this.incomingModalOpen || deleting);
			});
		}
	},

	async refreshHistory() {
		const modemId = this.selectedModem;
		const seq = ++this.historySeq;
		const response = await L.resolveDefault(rpc.callHistory(), null);
		if (modemId !== this.selectedModem || seq !== this.historySeq)
			return;
		if (!response || typeof response !== 'object') {
			this.showError({ error: 'history_unavailable' });
			return;
		}
		this.history = Array.isArray(response.calls) ? response.calls : [];
		this.updateHistory();
	},

	async deleteHistoryEntry(call) {
		if (!call || this.isReadonly || this.historyClearing || this.incomingModalOpen)
			return;
		const key = this.historyEntryKey(call);
		if (this.deletingKeys.has(key))
			return;
		const modemId = this.selectedModem;
		this.historySeq++;
		this.deletingKeys.add(key);
		this.updateHistory();
		try {
			const args = call.id
				? [ call.id ]
				: [ undefined, call.started_at, call.ended_at, call.direction, call.remote_number || '', call.duration_seconds, call.result, Boolean(call.caller_id_withheld) ];
			const response = await rpc.deleteCallHistory(...args);
			if (modemId !== this.selectedModem)
				return;
			if (typeof response === 'number' && response !== 0) {
				this.showError({ status: 'error', error: response === 4 ? 'not_found' : 'history_unavailable', message: `ubus status ${response}` });
				if (response === 4)
					await this.refreshHistory();
				return;
			}
			if (response?.status === 'error') {
				this.showError(response);
				if (response.error === 'not_found')
					await this.refreshHistory();
				return;
			}
			await this.refreshHistory();
		}
		catch (error) {
			if (modemId === this.selectedModem)
				this.showError({ error: error?.code || 'history_unavailable', message: error?.message });
		}
		finally {
			if (modemId === this.selectedModem) {
				this.deletingKeys.delete(key);
				this.updateHistory();
			}
		}
	},

	async confirmClearHistory() {
		if (this.isReadonly || this.historyClearing || this.deletingKeys.size > 0 ||
			(this.history || []).length === 0 || this.incomingModalOpen)
			return;
		const modemId = this.selectedModem;
		const confirmed = await surface.showClearHistoryModal(this, (this.history || []).length);
		if (!confirmed || this.isReadonly || this.historyClearing ||
			this.deletingKeys.size > 0 || this.selectedModem !== modemId || this.incomingModalOpen)
			return;
		this.historySeq++;
		this.historyClearing = true;
		this.updateHistory();
		try {
			const response = await rpc.clearCallHistory();
			if (modemId !== this.selectedModem)
				return;
			if (typeof response === 'number' && response !== 0) {
				this.showError({ status: 'error', error: 'history_unavailable', message: `ubus status ${response}` });
				return;
			}
			if (response?.status === 'error') {
				this.showError(response);
				return;
			}
			this.history = [];
			await this.refreshHistory();
		}
		catch (error) {
			if (modemId === this.selectedModem)
				this.showError({ error: error?.code || 'history_unavailable', message: error?.message });
		}
		finally {
			if (modemId === this.selectedModem) {
				this.historyClearing = false;
				this.updateHistory();
			}
		}
	},

	setHistoryFilter(filter) {
		this.historyFilter = filter === 'missed' ? 'missed' : 'all';
		this.updateHistory();
	},

	updateHistory() {
		if (!this.refs?.historyBody)
			return;
		const readonly = Boolean(this.isReadonly);
		const calls = (this.history || []).filter((call) => this.historyFilter !== 'missed' || call.missed);
		this.refs.historyBody.replaceChildren(...calls.map((call) => {
			const ts = Number(call.started_at);
			const timeText = Number.isFinite(ts) && ts > 0 ? new Date(ts * 1000).toLocaleString() : '—';
			const cells = [
				E('td', { class: 'td', 'data-title': _('Time') }, [ timeText ]),
				E('td', { class: 'td', 'data-title': _('Direction') }, [ call.direction === 'incoming' ? _('Incoming') : _('Outgoing') ]),
				E('td', { class: 'td', 'data-title': _('Remote party') }, [ call.caller_id_withheld ? _('Withheld number') : (call.remote_number || _('Number unavailable')) ]),
				E('td', { class: 'td', 'data-title': _('Result') }, [ call.result === 'missed' ? _('Missed') : (call.result === 'failed' ? _('Failed') : _('Completed')) ]),
				E('td', { class: 'td', 'data-title': _('Duration') }, [ `${Math.max(0, Number(call.duration_seconds) || 0)} s` ])
			];
			if (!readonly) {
				const key = this.historyEntryKey(call);
				const deleting = this.deletingKeys && this.deletingKeys.has(key);
				const deleteButton = E('button', {
					type: 'button',
					class: deleting ? 'cbi-button cbi-button-remove spinning' : 'cbi-button cbi-button-remove',
					'data-history-key': key,
					disabled: (this.historyClearing || deleting || this.incomingModalOpen) ? '' : null,
					click: () => this.deleteHistoryEntry(call)
				}, [ _('Delete') ]);
				cells.push(E('td', { class: 'td cbi-section-actions qvoip-history-actions-cell', 'data-title': _('Actions') }, [
					E('div', { class: 'qvoip-row-actions' }, [ deleteButton ])
				]));
			}
			return E('tr', { class: 'tr cbi-section-table-row' }, cells);
		}));
		this.refs.historyEmpty.hidden = calls.length !== 0;
		this.refs.historyAll.setAttribute('aria-pressed', this.historyFilter === 'all' ? 'true' : 'false');
		this.refs.historyMissed.setAttribute('aria-pressed', this.historyFilter === 'missed' ? 'true' : 'false');
		this.syncHistoryControls();
	},

	showError(error) {
		this.dispatch({ type: 'ERROR', value: error });
		if (error)
			ui.addNotification(_('Call operation failed'), E('p', {}, [ reducer.errorMessage(error) ]), 'error');
	},

	async run(action, payload, after) {
		this.dispatch({ type: 'CLEAR_ERROR' });
		try {
			const response = await rpc[action](...(Array.isArray(payload) ? payload : []));
			if (typeof response === 'number' && response !== 0) {
				const err = { status: 'error', error: 'unknown', message: `ubus status ${response}` };
				if (action === 'issueMediaToken')
					this.dispatch({ type: 'MEDIA_RESULT', value: err });
				this.showError(err);
				return null;
			}
			if (response?.status === 'error') {
				if (action === 'issueMediaToken')
					this.dispatch({ type: 'MEDIA_RESULT', value: response });
				this.showError(response);
				return null;
			}
			if (response && action === 'issueMediaToken')
				this.dispatch({ type: 'MEDIA_RESULT', value: response });
			else if (response)
				this.dispatch({ type: 'SNAPSHOT', value: response });
			if (after)
				after(response);
			return response;
		}
		catch (error) {
			this.showError({ error: error.code || 'unknown', message: error.message });
			return null;
		}
	},

	async originate(event) {
		event.preventDefault();
		const number = this.refs.dial.value.trim();
		if (!number)
			return;
		try {
			/* The audio action and form submit are separate DOM events.  A user can
			 * submit while getUserMedia() is still resolving; serialize them so the
			 * idle refresh in startMedia() cannot release the call's stream. */
			if (this.mediaStartRequest)
				await this.mediaStartRequest;
			await this.prepareBrowserAudio();
		}
		catch (error) {
			this.handleMediaError(error);
			return;
		}
		const response = await this.run('originate', [ 'browser', number ]);
		if (!response) {
			this.releasePendingMedia();
			return;
		}
		this.refs.dial.value = '';
		await this.syncMedia();
	},

	async answer() {
		try {
			await this.prepareBrowserAudio();
		}
		catch (error) {
			this.handleMediaError(error);
			return null;
		}
		const response = await this.run('answer', [ 'browser' ]);
		if (!response)
			this.releasePendingMedia();
		else
			await this.syncMedia();
		return response;
	},

	terminate(action) {
		this.disconnectMedia();
		return this.run(action, [ 'browser' ]);
	},

	async sendDtmf(digit) {
		if (this.dtmfPending)
			return null;
		this.dtmfPending = true;
		this.updateView();
		try {
			return await this.run('sendDtmf', [ 'browser', digit ]);
		}
		finally {
			this.dtmfPending = false;
			this.updateView();
		}
	},

	toggleMute() {
		this.muted = !this.muted;
		this.media.setMuted(this.muted);
		this.refs.mute.setAttribute('aria-pressed', this.muted ? 'true' : 'false');
		this.refs.mute.textContent = this.muted ? _('Unmute') : _('Mute');
	},

	async requestMediaStream() {
		if (this.media.hasAudio())
			return null;
		if (this.pendingMediaStream)
			return this.pendingMediaStream;
		if (this.mediaStreamRequest)
			return this.mediaStreamRequest;
		if (this.state.mediaStatus !== 'ready' || !this.state.mediaUrl || !navigator.mediaDevices?.getUserMedia)
			throw Object.assign(new Error('browser audio is unavailable'), { code: 'unsupported' });
		const isConstraintError = (err) => Boolean(err && (
			err.name === 'OverconstrainedError' ||
			err.name === 'ConstraintNotSatisfiedError' ||
			err.name === 'TypeError'
		));
		this.mediaStreamRequest = navigator.mediaDevices.getUserMedia({
			audio: {
				channelCount: { ideal: 1 },
				sampleRate: { ideal: 48000 },
				echoCancellation: true,
				noiseSuppression: true,
				autoGainControl: true
			}
		}).catch((err) => {
			if (!isConstraintError(err))
				throw err;
			return navigator.mediaDevices.getUserMedia({
				audio: {
					echoCancellation: true,
					noiseSuppression: true,
					autoGainControl: true
				}
			});
		}).catch((err) => {
			if (!isConstraintError(err))
				throw err;
			return navigator.mediaDevices.getUserMedia({ audio: true });
		});
		try {
			this.pendingMediaStream = await this.mediaStreamRequest;
			this.dispatch({ type: 'MEDIA_PERMISSION', value: 'granted' });
			return this.pendingMediaStream;
		}
		finally {
			this.mediaStreamRequest = null;
		}
	},

	async prepareBrowserAudio() {
		if (this.media.hasAudio()) {
			await this.media.resume();
			this.dispatch({ type: 'MEDIA_PERMISSION', value: 'granted' });
			return;
		}
		const stream = await this.requestMediaStream();
		await this.media.attachAudio(stream || this.pendingMediaStream, WORKLET_URL);
		this.pendingMediaStream = null;
		await this.media.resume();
		this.dispatch({ type: 'MEDIA_PERMISSION', value: 'granted' });
	},

	releasePendingMedia() {
		if (this.pendingMediaStream)
			this.pendingMediaStream.getTracks().forEach((track) => track.stop());
		this.pendingMediaStream = null;
	},

	closeMedia() {
		this.releasePendingMedia();
		this.media.close();
		this.mediaAttached = false;
	},

	disconnectMedia() {
		this.media.disconnect();
		this.mediaAttached = false;
	},

	handleMediaError(error, notify) {
		this.releasePendingMedia();
		this.media.close();
		this.mediaAttached = false;
		this.dispatch({ type: 'MEDIA_PERMISSION', value: error.name === 'NotAllowedError' ? 'denied' : 'error' });
		if (notify !== false)
			this.showError({ error: error.code || 'unsupported', message: error.message });
		else
			this.updateView();
	},

	async syncMedia() {
		/* Only reducer-accepted state may own media. A delayed poll can return
		 * an old idle snapshot after originate; acting on that raw response
		 * would cancel the new WebSocket while it is still CONNECTING. */
		let snapshot = this.state.snapshot;
		if (snapshot?.state === 'idle') {
			this.disconnectMedia();
			this.mediaRetryAt = 0;
			return;
		}
		if ([ 'disabled', 'fault' ].indexOf(snapshot?.state) !== -1) {
			this.closeMedia();
			return;
		}
		if ([ 'outgoing_setup', 'early_media', 'active' ].indexOf(snapshot?.state) === -1 ||
			(!this.pendingMediaStream && !this.media.hasAudio()) || this.media.isConnected() ||
			this.mediaConnecting || !this.state.mediaUrl || Date.now() < (this.mediaRetryAt || 0))
			return;
		this.mediaConnecting = true;
		try {
			/* Drain the one older request already in flight. Its response is reduced
			 * before use and therefore cannot supersede this call generation. */
			if (this.statusRequest)
				await this.statusRequest;
			snapshot = this.state.snapshot;
			if ([ 'outgoing_setup', 'early_media', 'active' ].indexOf(snapshot?.state) === -1)
				return;
			if (!this.media.hasAudio())
				await this.media.attachAudio(this.pendingMediaStream, WORKLET_URL);
			await this.media.resume();
			/* Build the playback node before opening the socket.  The modem can
			 * produce PCM immediately after the WebSocket upgrade; attaching first
			 * prevents those initial frames from being dropped before onmessage is
			 * installed. */
			await this.media.connect({ media: 'ready', url: this.state.mediaUrl, sessionId: luciRpc.getSessionID(), callRevision: snapshot.revision, httpsOrigin: location.origin });
			this.pendingMediaStream = null;
			this.mediaAttached = true;
			this.dispatch({ type: 'MEDIA_PERMISSION', value: 'granted' });
		}
		catch (error) {
			this.mediaAttached = false;
			this.mediaError = true;
			this.media.disconnect();
			this.mediaRetryAt = Date.now() + 1500;
			if (!this.media.hasAudio())
				this.handleMediaError(error, false);
			else if (this.root)
				this.updateView();
		}
		finally {
			this.mediaConnecting = false;
		}
	},

	startMedia() {
		if (this.state.mediaStatus !== 'ready')
			return;
		if (this.mediaStartRequest)
			return this.mediaStartRequest;
		this.mediaStartRequest = (async () => {
			try {
				await this.prepareBrowserAudio();
				/* Permission prompts can outlast a call-state transition.  Refresh
				 * before minting the token so the WebSocket is opened against the
				 * current call revision as soon as audio permission is granted. */
				await this.refresh();
			}
			catch (error) {
				this.handleMediaError(error);
			}
			finally {
				this.mediaStartRequest = null;
			}
		})();
		return this.mediaStartRequest;
	},

	maybePrepareMedia(model) {
		if (!window.isSecureContext)
			return;
		if (this.autoMediaAttempted || this.mediaStartRequest || this.media.hasAudio() ||
			!model.supported || !model.enabled || !model.stable ||
			this.state.mediaStatus !== 'ready' || !this.state.mediaUrl || this.state.mediaPermission === 'denied')
			return;
		this.autoMediaAttempted = true;
		this.mediaStartRequest = this.prepareBrowserAudio()
			.then(() => this.refresh())
			.catch((error) => this.handleMediaError(error, false))
			.finally(() => {
				this.mediaStartRequest = null;
				if (this.root)
					this.updateView();
			});
	},

	handleEvent(event) {
		if (this.selectedModem && event?.modem_id !== this.selectedModem)
			return;
		if (event?.event) {
			this.dispatch({ type: 'EVENT', value: event });
			void this.syncMedia();
			if (event.state === 'idle' || event.state === 'disabled')
				void this.refreshHistory();
		}
	},

	updateTimer(seconds) {
		if (!this.refs.timer)
			return;
		seconds = Math.max(0, Math.floor(Number(seconds) || 0));
		this.refs.timer.textContent = `${String(Math.floor(seconds / 60)).padStart(2, '0')}:${String(seconds % 60).padStart(2, '0')}`;
	},

	callDetail(model, snapshot) {
		if (model.disabledReason)
			return model.disabledReason;
		if (snapshot.caller_id_withheld)
			return _('Caller ID withheld.');
		if (!snapshot.number_present)
			return model.callTimerVisible || model.canAnswer ? _('Number unavailable.') : _('No active call.');
		if (model.state === 'incoming_ringing')
			return _('Incoming call from %s.').format(model.remoteNumber);
		if (model.state === 'outgoing_setup' || model.state === 'early_media')
			return _('Calling %s.').format(model.remoteNumber);
		return _('Connected with %s.').format(model.remoteNumber);
	},

	updateView() {
		const model = reducer.viewModel(this.state);
		const snapshot = this.state.snapshot || { state: 'disabled', enabled: false };
		const statusText = STATE_LABELS[model.state] || _('Unknown state');
		this.refs.support.textContent = model.capabilityPending ? _('Waiting') : (model.supported ? _('Supported') : _('Unsupported'));
		this.refs.support.className = `qvoip-badge ${model.capabilityPending ? 'qvoip-badge--neutral' : (model.supported ? 'qvoip-badge--success' : 'qvoip-badge--warning')}`;
		const diagText = translateDiagnostic(model.diagnostic);
		const unsupportedMsg = model.reason === 'no_usb_audio_profile'
			? _('This modem has no USB audio or supported voice profile. %s').format(diagText || _('Use a verified voice modem or explicit ALSA/PCM device.'))
			: (diagText
				? _('The read-only hardware probe did not pass: %s').format(diagText)
				: _('The read-only hardware probe did not pass. Call controls stay unavailable.'));
		this.refs.capability.textContent = model.capabilityPending ? _('Waiting for modem discovery and the read-only safety probe.') : (model.supported ? (model.hardware ? _('%s passed the safety probe.').format(model.hardware) : _('The modem passed the safety probe.')) : unsupportedMsg);
		this.refs.serviceStatus.textContent = model.enabled ? _('Running') : _('Stopped');
		this.refs.serviceStatus.className = `qvoip-badge ${model.enabled ? 'qvoip-badge--success' : 'qvoip-badge--neutral'}`;
		this.refs.serviceDetail.textContent = model.enabled ? _('The runtime is ready for calls.') : _('Use the UCI switch below, then Save & Apply.');
		if (this.refs.serviceSwitch)
			this.refs.serviceSwitch.disabled = model.capabilityPending || (!model.supported && !this.refs.serviceSwitch.checked);
		this.refs.callStatus.textContent = statusText;
		const qvoipStyleMap = { success: 'qvoip-badge--success', warning: 'qvoip-badge--warning', error: 'qvoip-badge--danger', notice: 'qvoip-badge--info', info: 'qvoip-badge--info' };
		this.refs.callStatus.className = `qvoip-badge ${qvoipStyleMap[STATE_STYLES[model.state]] || 'qvoip-badge--neutral'}`;
		const callVisible = model.callTimerVisible || model.canAnswer;
		this.refs.remoteParty.textContent = !callVisible ? _('No active call') :
			(snapshot.caller_id_withheld ? _('Withheld number') : (model.remoteNumber || _('Number unavailable')));
		this.refs.callDetail.textContent = this.callDetail(model, snapshot);
		if (this.refs.incomingParty)
			this.refs.incomingParty.textContent = this.refs.remoteParty.textContent;
		this.refs.dial.disabled = !model.canOriginate;
		this.refs.dialButton.disabled = !model.canOriginate;
		this.refs.hangup.disabled = !model.canHangup;
		this.refs.mute.disabled = !model.canMute;
		this.refs.keypad.forEach((key) => { key.disabled = !model.canKeypad || this.dtmfPending; });
		this.refs.mediaStatus.textContent = this.mediaAttached ? _('Browser audio is connected.') : (this.state.mediaStatus === 'ready' ? (this.state.mediaUrl ? _('Browser audio connects while the call is being established.') : _('Modem media engine is ready for SIP; browser WSS is disabled.')) : _('Media backend is not ready. Browser audio remains inactive.'));
		const backendNameMap = {
			uac: _('Native UAC'),
			serial_pcm: _('Native PCM'),
			pcm_socket: _('External PCM socket'),
			alsa_card: _('ALSA audio card')
		};
		if (snapshot.media_backend && backendNameMap[snapshot.media_backend]) {
			const backend = backendNameMap[snapshot.media_backend];
			const reason = snapshot.media_backend === 'serial_pcm' &&
				['uac_unavailable', 'uac_unsupported'].includes(snapshot.fallback_reason) ?
				` (${_('UAC unavailable; using native PCM')})` : '';
			const tier = model.supportTier === 'experimental' ? ` (${_('experimental')})` : '';
			this.refs.mediaStatus.textContent += ` ${backend}${reason}${tier}`;
		} else if (snapshot.audio_policy) {
			this.refs.mediaStatus.textContent += ` ${_('Media not ready')}`;
		}
		const pureSipMode = this.state.mediaStatus === 'ready' && !this.state.mediaUrl;
		if (this.refs.httpsNotice) {
			if (!window.isSecureContext && !pureSipMode) {
				const httpsUrl = `https://${formatUrlHost(location.hostname)}${location.pathname}${location.search}`;
				this.refs.httpsNotice.replaceChildren(
					_('Browser microphone access requires HTTPS.'), ' ',
					E('a', { href: httpsUrl }, [ _('Switch to HTTPS') ]), ' ',
					_('or configure a LAN SIP softphone under SIP Service.')
				);
				this.refs.httpsNotice.hidden = false;
			} else {
				this.refs.httpsNotice.hidden = true;
			}
		}
		if (this.refs.trustLink) {
			if (window.isSecureContext && this.mediaError && !this.mediaAttached && this.state.mediaUrl) {
				let trustHost = location.hostname;
				let trustPort = '9443';
				try {
					const parsed = new URL(this.state.mediaUrl);
					if (location.hostname.includes(':') && parsed.hostname && !parsed.hostname.includes(':'))
						trustHost = parsed.hostname;
					trustPort = parsed.port || '9443';
				} catch (e) {}
				const trustUrl = `https://${formatUrlHost(trustHost)}:${trustPort}/`;
				this.refs.trustLink.replaceChildren(
					_('Browser audio WSS handshake failed. If you use a self-signed certificate,'), ' ',
					E('a', { href: trustUrl, target: '_blank', rel: 'noopener' }, [ _('trust the media certificate (%s)').format(trustUrl) ]), ' ',
					_('and retry.')
				);
				this.refs.trustLink.hidden = false;
			} else {
				this.refs.trustLink.hidden = true;
			}
		}
		if (this.mediaAttached)
			this.mediaError = false;
		this.refs.mediaAction.disabled = this.state.mediaStatus !== 'ready' || !this.state.mediaUrl || !window.isSecureContext || !model.enabled || Boolean(this.mediaStartRequest) || this.mediaAttached;
		this.refs.mediaAction.textContent = this.state.mediaPermission === 'denied' ? _('Retry browser audio') : (this.media.hasAudio() ? _('Resume browser audio') : _('Allow browser audio'));
		this.refs.permission.textContent = this.state.mediaPermission === 'denied' ? _('Microphone permission was denied. Allow it in the browser and try again.') : (this.state.mediaPermission === 'granted' ? _('Microphone permission is active.') : _('No microphone permission has been requested.'));
		this.refs.mediaBadge.textContent = this.mediaAttached ? _('Connected') : (pureSipMode ? _('Disabled') : (this.media.hasAudio() ? _('Ready') : _('Not connected')));
		this.refs.mediaBadge.className = `qvoip-badge ${this.mediaAttached ? 'qvoip-badge--success' : (pureSipMode || this.media.hasAudio() ? 'qvoip-badge--neutral' : 'qvoip-badge--warning')}`;
		this.refs.mediaSummary.textContent = pureSipMode ? _('Modem media engine is ready for SIP; browser WSS is disabled.') : (this.media.hasAudio() ? _('Microphone and playback are prepared.') : _('Permission will be requested automatically when possible.'));
		this.refs.error.textContent = model.errorText;
		this.refs.error.hidden = !model.errorText;
		surface.setIncomingModal(this, model.canAnswer);
		this.syncHistoryControls();
		this.updateTimer(model.callDurationSeconds);
		this.refs.timer.hidden = !model.callTimerVisible;
		this.refs.live.textContent = this.state.lastStatusKey !== this.lastRenderedStatus ? statusText : '';
		this.lastRenderedStatus = this.state.lastStatusKey;
		this.maybePrepareMedia(model);
	},

	async render() {
		const selector = E('select', { class: 'cbi-input-select', change: async (event) => {
			if (typeof this.clearModalCancel === 'function')
				this.clearModalCancel({ hide: true });
			this.refreshSeq++;
			this.historySeq++;
			this.historyClearing = false;
			if (this.deletingKeys)
				this.deletingKeys.clear();
			this.closeMedia();
			this.selectedModem = event.target.value;
			rpc.selectModem(this.selectedModem);
			this.state = reducer.initialState();
			this.capabilityPending = true;
			this.capabilityRetryAt = 0;
			this.mediaError = false;
			this.autoMediaAttempted = false;
			this.mediaRetryAt = 0;
			this.pollTicks = 0;
			await this.refresh({ force: true });
			await this.refreshHistory();
			serviceMapNode.replaceChildren(await this.createServiceMap().render());
			this.refs.serviceSwitch = serviceMapNode.querySelector('input[type="checkbox"]') || null;
			this.updateView();
		} }, (this.modems || []).map(m => E('option', { value: m.modem_id }, [ m.modem_id ])));
		const serviceMapNode = E('div', {}, [ await this.createServiceMap().render() ]);
		this.serviceMapNode = serviceMapNode;
		const selectorWrap = E('div', { class: 'cbi-section qvoip-topbar', hidden: (this.modems || []).length <= 1 ? '' : null }, [
			E('div', { class: 'qvoip-topbar-row' }, [
				E('label', { class: 'qvoip-status-label' }, [ _('Local modem') ]),
				selector
			])
		]);
		const serviceForm = E('div', {}, [ selectorWrap, serviceMapNode ]);
		surface.build(this, serviceForm);
		this.updateView();
		this.updateHistory();
		this.onPageHide = () => {
			if (typeof this.clearModalCancel === 'function')
				this.clearModalCancel({ hide: true });
			this.historySeq++;
			this.historyClearing = false;
			if (this.deletingKeys)
				this.deletingKeys.clear();
			this.closeMedia();
			surface.setIncomingModal(this, false);
		};
		window.addEventListener('pagehide', this.onPageHide);
		this.pollTicks = -1;
		// Single persistent 1s poller with internal tick gating (never poll.remove/poll.add).
		this.pollFn = () => {
			this.pollTicks++;
			if (this.pollTicks < this.pollCadenceTicks())
				return Promise.resolve();
			this.pollTicks = 0;
			return this.refresh();
		};
		poll.add(this.pollFn, POLL_SECONDS);
		return this.root;
	},

	remove() {
		if (this.pollFn)
			poll.remove(this.pollFn);
		if (this.onPageHide)
			window.removeEventListener('pagehide', this.onPageHide);
		if (typeof this.clearModalCancel === 'function')
			this.clearModalCancel({ hide: true });
		this.historySeq++;
		this.historyClearing = false;
		if (this.deletingKeys)
			this.deletingKeys.clear();
		this.closeMedia();
		surface.setIncomingModal(this, false);
	}
});
