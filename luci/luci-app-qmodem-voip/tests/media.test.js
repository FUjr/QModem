'use strict';

const assert = require('node:assert/strict');
const media = require('../htdocs/luci-static/resources/qmodem-voip/media.js');

const issueRequests = [];
const sockets = [];
let disconnects = 0;

class FakeWebSocket {
	constructor(url, protocol) {
		this.url = url;
		this.protocol = protocol;
		this.readyState = 0;
		this.sent = [];
		sockets.push(this);
	}

	send(frame) {
		this.sent.push(frame);
	}

	close() {
		this.readyState = 3;
	}
}

global.location = { href: 'https://10.96.210.191/cgi-bin/luci/admin/voip', origin: 'https://10.96.210.191' };

const client = media.createMediaClient({
	issueToken: async (sessionId, callRevision, httpsOrigin) => {
		issueRequests.push({ session_id: sessionId, call_revision: callRevision, https_origin: httpsOrigin });
		return { token: '0123456789abcdefghijkl', call_revision: 42 };
	},
	webSocketFactory: FakeWebSocket,
	socketOpenDelay: 0,
	onDisconnect: () => disconnects++
});

(async () => {
	const connection = client.connect({
		media: 'ready',
		url: 'wss://192.168.100.1/qmodem-voip/media',
		sessionId: '0123456789abcdef0123456789abcdef',
		callRevision: 42,
		httpsOrigin: 'https://10.96.210.191'
	});
	const duplicateConnection = client.connect({
		media: 'ready',
		url: 'wss://192.168.100.1/qmodem-voip/media',
		sessionId: '0123456789abcdef0123456789abcdef',
		callRevision: 43,
		httpsOrigin: 'https://10.96.210.191'
	});
	await Promise.resolve();

	assert.deepEqual(issueRequests, [ {
		session_id: '0123456789abcdef0123456789abcdef',
		call_revision: 42,
		https_origin: 'https://10.96.210.191'
	} ]);
	assert.equal(sockets.length, 1);
	const socket = sockets[0];
	assert.deepEqual(socket.protocol, [ 'qmodem-voip', 'qmodem-voip-token.0123456789abcdefghijkl' ]);
	const endpoint = new URL(socket.url);
	assert.equal(endpoint.origin, 'wss://10.96.210.191');
	assert.equal(endpoint.pathname, '/qmodem-voip/media');
	assert.equal(endpoint.searchParams.has('token'), false);
	assert.equal(endpoint.searchParams.get('session_id'), '0123456789abcdef0123456789abcdef');

	socket.readyState = 1;
	socket.onopen();
	assert.equal(await connection, socket);
	assert.equal(await duplicateConnection, socket);
	assert.equal(await client.connect({
		media: 'ready',
		url: 'wss://192.168.100.1/qmodem-voip/media',
		sessionId: '0123456789abcdef0123456789abcdef',
		callRevision: 44,
		httpsOrigin: 'https://10.96.210.191'
	}), socket, 'call state revisions must reuse the established transport');
	assert.equal(client.isConnected(), true);
	assert.equal(client.hasAudio(), false);
	assert.deepEqual(socket.sent, [], 'the authenticated token is header-only; startup must not send a text frame');
	client.disconnect();
	assert.equal(client.isConnected(), false);
	assert.equal(client.hasAudio(), false);

	const reconnect = client.connect({
		media: 'ready',
		url: 'wss://router.example:9443/media',
		sessionId: '0123456789abcdef0123456789abcdef',
		callRevision: 42,
		httpsOrigin: 'https://router.example'
	});
	await Promise.resolve();
	const secondSocket = sockets[1];
	secondSocket.readyState = 1;
	secondSocket.onopen();
	assert.equal(await reconnect, secondSocket);
	const secondEndpoint = new URL(secondSocket.url);
	assert.equal(secondEndpoint.origin, 'wss://router.example:9443');
	assert.equal(secondEndpoint.pathname, '/media');
	secondSocket.readyState = 3;
	secondSocket.onclose({ code: 1006 });
	assert.equal(client.isConnected(), false);
	assert.equal(disconnects, 1);

	client.close();

	const cancelledClient = media.createMediaClient({
		issueToken: async () => ({ token: 'cancelledtoken1234567890', call_revision: 51 }),
		webSocketFactory: FakeWebSocket,
		socketOpenDelay: 0
	});
	const cancelledConnection = cancelledClient.connect({
		media: 'ready',
		url: 'wss://router.example:9443/media',
		sessionId: 'fedcba9876543210fedcba9876543210',
		callRevision: 51,
		httpsOrigin: 'https://router.example'
	});
	const cancelledResult = cancelledConnection.catch((error) => error);
	await Promise.resolve();
	const cancelledSocket = sockets[2];
	assert.equal(cancelledSocket.readyState, 0);
	cancelledClient.disconnect();
	assert.equal(cancelledSocket.readyState, 0,
		'cancelling an opening transport must not call WebSocket.close()');
	cancelledSocket.onopen();
	assert.equal(cancelledSocket.readyState, 3,
		'a cancelled transport is closed only after its handshake settles');
	assert.equal((await cancelledResult).code, 'cancelled');

	// AudioWorklet reset on disconnect() and onclose while preserving capture sequence ownership in worklet
	const portMessages = [];
	const origWorkletNode = global.AudioWorkletNode;
	global.AudioWorkletNode = class FakeWorkletNode {
		constructor() {
			this.port = { onmessage: null, postMessage: (m) => portMessages.push(m) };
		}
		connect() {}
		disconnect() {}
	};
	class FakeAudioContext {
		constructor() {
			this.sampleRate = 48000;
			this.state = 'running';
			this.destination = {};
			this.audioWorklet = { addModule: async () => {} };
		}
		createMediaStreamSource() { return { connect() {}, disconnect() {} }; }
		async resume() {}
		async close() { this.state = 'closed'; }
	}
	const fakeStream = { getTracks: () => [ { stop() {} } ] };
	const workletClient = media.createMediaClient({
		issueToken: async () => ({ token: 'worklettoken1234567890', call_revision: 1 }),
		webSocketFactory: FakeWebSocket,
		socketOpenDelay: 0
	});
	await workletClient.attachAudio(fakeStream, 'fake-worklet.js', FakeAudioContext);
	const wp = workletClient.connect({
		media: 'ready', url: 'wss://router.example:9443/media',
		sessionId: '11111111111111111111111111111111', callRevision: 1,
		httpsOrigin: 'https://router.example'
	});
	await Promise.resolve();
	const wsW = sockets[sockets.length - 1];
	wsW.readyState = 1;
	wsW.onopen();
	await wp;
	portMessages.length = 0;
	workletClient.disconnect();
	assert.deepEqual(portMessages, [ { type: 'reset' } ], 'disconnect must reset worklet buffers');
	const wp2 = workletClient.connect({
		media: 'ready', url: 'wss://router.example:9443/media',
		sessionId: '11111111111111111111111111111111', callRevision: 2,
		httpsOrigin: 'https://router.example'
	});
	await Promise.resolve();
	const wsW2 = sockets[sockets.length - 1];
	wsW2.readyState = 1;
	wsW2.onopen();
	await wp2;
	portMessages.length = 0;
	wsW2.readyState = 3;
	wsW2.onclose({ code: 1006 });
	assert.deepEqual(portMessages, [ { type: 'reset' } ], 'onclose must reset worklet buffers');
	workletClient.close();
	global.AudioWorkletNode = origWorkletNode;

	// ScriptProcessor fallback: fixed ring reset on disconnect() while keeping captureSequence monotonic
	class FakeScriptAudioContext {
		constructor() {
			this.sampleRate = 48000;
			this.state = 'running';
			this.destination = {};
			this.audioWorklet = { addModule: async () => { throw new Error('no worklet'); } };
			this.node = null;
		}
		createMediaStreamSource() { return { connect() {}, disconnect() {} }; }
		createScriptProcessor() {
			this.node = { connect() {}, disconnect() {}, onaudioprocess: null };
			return this.node;
		}
		async resume() {}
		async close() { this.state = 'closed'; }
	}
	const spCtx = new FakeScriptAudioContext();
	const spClient = media.createMediaClient({
		issueToken: async () => ({ token: 'scripttoken12345678901', call_revision: 1 }),
		webSocketFactory: FakeWebSocket,
		socketOpenDelay: 0
	});
	await spClient.attachAudio(fakeStream, 'fake-worklet.js', function() { return spCtx; });
	const sp1 = spClient.connect({
		media: 'ready', url: 'wss://router.example:9443/media',
		sessionId: '22222222222222222222222222222222', callRevision: 1,
		httpsOrigin: 'https://router.example'
	});
	await Promise.resolve();
	const wsS1 = sockets[sockets.length - 1];
	wsS1.readyState = 1;
	wsS1.onopen();
	await sp1;
	const inArr = new Float32Array(480);
	inArr.fill(0.25);
	const outArr = new Float32Array(1024);
	spCtx.node.onaudioprocess({
		inputBuffer: { getChannelData: () => inArr },
		outputBuffer: { getChannelData: () => outArr }
	});
	assert.equal(wsS1.sent.length, 1);
	assert.equal(new DataView(wsS1.sent[0]).getUint32(12, true), 0);
	spClient.disconnect();
	const sp2 = spClient.connect({
		media: 'ready', url: 'wss://router.example:9443/media',
		sessionId: '22222222222222222222222222222222', callRevision: 2,
		httpsOrigin: 'https://router.example'
	});
	await Promise.resolve();
	const wsS2 = sockets[sockets.length - 1];
	wsS2.readyState = 1;
	wsS2.onopen();
	await sp2;
	spCtx.node.onaudioprocess({
		inputBuffer: { getChannelData: () => inArr },
		outputBuffer: { getChannelData: () => outArr }
	});
	assert.equal(wsS2.sent.length, 1);
	assert.equal(new DataView(wsS2.sent[0]).getUint32(12, true), 1, 'captureSequence must stay monotonic across disconnect');
	spClient.close();

	console.log('PASS: authenticated browser media handshake contract + worklet/scriptprocessor reset tests');
})().catch((error) => {
	console.error(error);
	process.exitCode = 1;
});
