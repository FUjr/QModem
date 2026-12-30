'use strict';

const PLAYBACK_RING_SIZE = 19200; // 400 ms at 48 kHz mono
const PLAYBACK_PREFILL_SAMPLES = 2880; // 60 ms hysteresis pre-buffer
const PLAYBACK_HIGH_WATER_SAMPLES = 9600; // 200 ms gradual drift-trim threshold
const PLAYBACK_HIGH_WATER_FAST_SAMPLES = 14400; // 300 ms faster smooth catchup threshold
const CAPTURE_FRAME_SAMPLES = 480; // 10 ms at 48 kHz mono

class QModemVoipAudioProcessor extends AudioWorkletProcessor {
	constructor() {
		super();
		this.sequence = 0;
		this.captureBuf = new Float32Array(CAPTURE_FRAME_SAMPLES);
		this.captureUsed = 0;
		this.playbackRing = new Float32Array(PLAYBACK_RING_SIZE);
		this.readIdx = 0;
		this.writeIdx = 0;
		this.available = 0;
		this.frac = 0;
		this.primed = false;
		this.lastOutputSample = 0;
		this.muted = false;
		this.warnedRate = false;
		this.overruns = 0;
		this.underruns = 0;
		this.port.onmessage = (event) => {
			if (event.data?.type === 'mute') {
				this.muted = event.data.muted === true;
				return;
			}
			if (event.data?.type === 'reset') {
				this.readIdx = 0;
				this.writeIdx = 0;
				this.available = 0;
				this.frac = 0;
				this.primed = false;
				this.lastOutputSample = 0;
				this.captureUsed = 0;
				this.playbackRing.fill(0);
				return;
			}
			if (event.data?.type === 'pcm' && event.data.frame instanceof ArrayBuffer)
				this.queuePlayback(event.data.frame);
		};
	}

	queuePlayback(frame) {
		const view = new DataView(frame);
		if (view.byteLength < 24 || view.getUint32(0, true) !== 0x514d5650 || view.getUint32(8, true) !== 48000)
			return;
		for (let offset = 24; offset + 1 < view.byteLength; offset += 2) {
			if (this.available >= PLAYBACK_RING_SIZE) {
				// Drop oldest sample to bound latency without allocating
				this.readIdx = (this.readIdx + 1) % PLAYBACK_RING_SIZE;
				this.available--;
				this.overruns++;
			}
			this.playbackRing[this.writeIdx] = view.getInt16(offset, true) / 32768;
			this.writeIdx = (this.writeIdx + 1) % PLAYBACK_RING_SIZE;
			this.available++;
		}
	}

	buildFrame() {
		const frame = new ArrayBuffer(24 + CAPTURE_FRAME_SAMPLES * 2);
		const view = new DataView(frame);
		view.setUint32(0, 0x514d5650, true);
		view.setUint8(4, 1);
		view.setUint8(5, 1);
		view.setUint8(6, 1);
		view.setUint32(8, 48000, true);
		view.setUint32(12, this.sequence++, true);
		view.setUint32(16, Math.floor(currentTime * 1000) >>> 0, true);
		view.setUint32(20, CAPTURE_FRAME_SAMPLES, true);
		if (this.muted) {
			// Emit explicit zero-frame when muted to preserve sequence continuity
			return frame;
		}
		for (let index = 0; index < CAPTURE_FRAME_SAMPLES; index++) {
			const s = this.captureBuf[index];
			view.setInt16(24 + index * 2, Math.max(-32768, Math.min(32767, Math.round(s * 32767))), true);
		}
		return frame;
	}

	process(inputs, outputs) {
		if (sampleRate !== 48000 && !this.warnedRate) {
			this.port.postMessage({ type: 'unsupported', reason: 'sample_rate' });
			this.warnedRate = true;
		}
		const input = inputs[0]?.[0];
		if (input) {
			for (let i = 0; i < input.length; i++) {
				this.captureBuf[this.captureUsed++] = input[i];
				if (this.captureUsed >= CAPTURE_FRAME_SAMPLES) {
					this.captureUsed = 0;
					const frame = this.buildFrame();
					this.port.postMessage({ type: 'pcm', frame }, [ frame ]);
				}
			}
		}
		const output = outputs[0]?.[0];
		if (output) {
			if (!this.primed && this.available >= PLAYBACK_PREFILL_SAMPLES)
				this.primed = true;
			const step = this.available > PLAYBACK_HIGH_WATER_FAST_SAMPLES
				? (132 / 128)
				: (this.available > PLAYBACK_HIGH_WATER_SAMPLES ? (129 / 128) : 1);
			for (let index = 0; index < output.length; index++) {
				if (this.primed && this.available > 0) {
					const s0 = this.playbackRing[this.readIdx];
					const s1 = this.available > 1
						? this.playbackRing[(this.readIdx + 1) % PLAYBACK_RING_SIZE]
						: s0;
					this.lastOutputSample = s0 + (s1 - s0) * this.frac;
					output[index] = this.lastOutputSample;
					this.frac += step;
					const adv = Math.floor(this.frac);
					if (adv >= this.available) {
						this.readIdx = (this.readIdx + this.available) % PLAYBACK_RING_SIZE;
						this.available = 0;
						this.frac = 0;
					} else if (adv > 0) {
						this.readIdx = (this.readIdx + adv) % PLAYBACK_RING_SIZE;
						this.available -= adv;
						this.frac -= adv;
					}
				} else {
					if (this.primed)
						this.primed = false;
					this.frac = 0;
					this.underruns++;
					this.lastOutputSample *= 0.92;
					if (Math.abs(this.lastOutputSample) < 1e-5)
						this.lastOutputSample = 0;
					output[index] = this.lastOutputSample;
				}
			}
		}
		return true;
	}
}

registerProcessor('qmodem-voip-audio', QModemVoipAudioProcessor);
