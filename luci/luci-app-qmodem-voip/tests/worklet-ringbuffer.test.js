'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const workletPath = path.join(__dirname, '..', 'htdocs', 'luci-static', 'resources', 'qmodem-voip', 'audio-worklet.js');
const source = fs.readFileSync(workletPath, 'utf8');
assert.equal(/console\.log/.test(source), false, 'audio-worklet must not call console.log');

let ProcessorClass = null;
const posted = [];
const sandbox = {
	sampleRate: 48000,
	currentTime: 1.0,
	Float32Array,
	ArrayBuffer,
	DataView,
	Math,
	AudioWorkletProcessor: class {
		constructor() {
			this.port = {
				onmessage: null,
				postMessage: (msg) => posted.push(msg)
			};
		}
	},
	registerProcessor: (_name, cls) => { ProcessorClass = cls; }
};

vm.runInNewContext(source, sandbox);
assert.ok(ProcessorClass, 'processor must register');

const proc = new ProcessorClass();
assert.ok(proc.playbackRing instanceof Float32Array);
assert.equal(proc.playbackRing.length, 19200);

function makePcmFrame(sampleVal, count = 480) {
	const buf = new ArrayBuffer(24 + count * 2);
	const view = new DataView(buf);
	view.setUint32(0, 0x514d5650, true);
	view.setUint32(8, 48000, true);
	view.setUint32(20, count, true);
	for (let i = 0; i < count; i++)
		view.setInt16(24 + i * 2, sampleVal, true);
	return buf;
}

// Overflow guard: push 50 x 480 = 24000 samples (> 19200 ring capacity)
for (let i = 0; i < 50; i++)
	proc.port.onmessage({ data: { type: 'pcm', frame: makePcmFrame(16384) } });
assert.equal(proc.available, 19200);
assert.equal(proc.overruns, 4800);

// Muted capture emits zero-frames preserving sequence continuity
proc.port.onmessage({ data: { type: 'mute', muted: true } });
const out = new Float32Array(128);
const cap = new Float32Array(480);
cap.fill(0.5);
proc.process([ [ cap ] ], [ [ out ] ]);
assert.equal(posted.length, 1);
assert.equal(posted[0].type, 'pcm');
const view = new DataView(posted[0].frame);
assert.equal(view.getUint32(12, true), 0);
assert.equal(view.getInt16(24, true), 0);
assert.ok(out[0] > 0.4 && out[0] < 0.6);

// Drain until underflow -> emits clean zeros after smooth fade
for (let i = 0; i < 160; i++)
	proc.process([ [] ], [ [ out ] ]);
assert.equal(out[127], 0);
assert.ok(proc.underruns > 0);
assert.equal(proc.primed, false);

// Prefill hysteresis: 1 frame (480 < 2880) must NOT emit yet
const pre = new ProcessorClass();
pre.port.onmessage({ data: { type: 'pcm', frame: makePcmFrame(16384) } });
const preOut = new Float32Array(128);
pre.process([ [] ], [ [ preOut ] ]);
assert.equal(pre.primed, false);
assert.equal(preOut[0], 0);

// 5 more frames (total 2880 == PLAYBACK_PREFILL_SAMPLES) primes playback
for (let i = 0; i < 5; i++)
	pre.port.onmessage({ data: { type: 'pcm', frame: makePcmFrame(16384) } });
pre.process([ [] ], [ [ preOut ] ]);
assert.equal(pre.primed, true);
assert.ok(preOut[0] > 0.4 && preOut[0] < 0.6);

// Drain to underrun from non-zero 0.5 -> smooth exponential fade, no click jump
for (let i = 0; i < 21; i++)
	pre.process([ [] ], [ [ preOut ] ]);
assert.ok(pre.primed, 'should still be primed right before final frame drains');
pre.process([ [] ], [ [ preOut ] ]); // crosses 2880 boundary at sample 64
assert.equal(pre.primed, false);
for (let i = 1; i < preOut.length; i++)
	assert.ok(Math.abs(preOut[i] - preOut[i - 1]) < 0.06, `step jump too big at ${i}: ${preOut[i - 1]} -> ${preOut[i]}`);
assert.ok(preOut[127] < 0.05 && preOut[127] >= 0);

// High-water (> 9600 samples) smoothly consumes 129 samples per 128-sample quantum with exact frac=0 return
const hw = new ProcessorClass();
for (let i = 0; i < 25; i++) // 12000 samples
	hw.port.onmessage({ data: { type: 'pcm', frame: makePcmFrame(8192) } });
const beforeAvail = hw.available;
hw.process([ [] ], [ [ new Float32Array(128) ] ]);
assert.equal(hw.available, beforeAvail - 129);
assert.equal(hw.frac, 0);

// Fast high-water (> 14400) -> high-water (9600..14400) -> normal (<= 9600) sine continuity
function makeSineFrame(startIdx, count = 480, freq = 1000, amp = 16000) {
	const buf = new ArrayBuffer(24 + count * 2);
	const view = new DataView(buf);
	view.setUint32(0, 0x514d5650, true);
	view.setUint32(8, 48000, true);
	view.setUint32(20, count, true);
	for (let i = 0; i < count; i++) {
		const s = Math.round(amp * Math.sin(2 * Math.PI * freq * (startIdx + i) / 48000));
		view.setInt16(24 + i * 2, s, true);
	}
	return buf;
}
const smooth = new ProcessorClass();
let sampleCursor = 0;
for (let i = 0; i < 36; i++) { // 17280 samples (> 14400 fast catchup)
	smooth.port.onmessage({ data: { type: 'pcm', frame: makeSineFrame(sampleCursor) } });
	sampleCursor += 480;
}
const outSeq = [];
let maxStep = 0;
let prevS = null;
for (let q = 0; q < 100; q++) {
	const block = new Float32Array(128);
	smooth.process([ [] ], [ [ block ] ]);
	assert.equal(smooth.frac, 0, `frac must return to exact 0 after quantum ${q}`);
	assert.ok(smooth.available >= 0, 'available must never go negative');
	for (let i = 0; i < block.length; i++) {
		if (prevS !== null) {
			const step = Math.abs(block[i] - prevS);
			if (step > maxStep) maxStep = step;
		}
		prevS = block[i];
		outSeq.push(block[i]);
	}
}
assert.ok(smooth.available < 9600, `expected smooth catchup below 9600, got ${smooth.available}`);
assert.ok(maxStep < 0.08, `unexpected discontinuity step jump during fractional catchup: ${maxStep}`);

// Verify available === 1 guard and non-128 variable block clamp (never negative available)
const edge = new ProcessorClass();
edge.port.onmessage({ data: { type: 'pcm', frame: makePcmFrame(12000, 1) } });
edge.primed = true;
edge.frac = 0.99;
const edgeOut = new Float32Array(16);
edge.process([ [] ], [ [ edgeOut ] ]);
assert.equal(edge.available, 0);
assert.equal(edge.frac, 0);
assert.ok(edgeOut[0] > 0.3 && edgeOut[0] < 0.4);

// Reset clears playbackRing, available, frac, primed while keeping sequence monotonic
const rst = new ProcessorClass();
rst.port.onmessage({ data: { type: 'pcm', frame: makePcmFrame(16384) } });
rst.frac = 0.5;
rst.primed = true;
rst.sequence = 7;
rst.port.onmessage({ data: { type: 'reset' } });
assert.equal(rst.available, 0);
assert.equal(rst.frac, 0);
assert.equal(rst.primed, false);
assert.equal(rst.sequence, 7);
assert.equal(rst.playbackRing[0], 0);
assert.equal(rst.playbackRing[479], 0);

console.log('PASS: AudioWorklet fixed Float32Array(19200) ring buffer, smooth fractional catchup, clamp guards, reset preserves sequence, mute zero-frames, zero console.log');
