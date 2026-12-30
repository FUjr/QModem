#include "browser_media.h"

#include <assert.h>
#include <math.h>
#include <stdint.h>
#include <string.h>

void qmodem_voip_serial_close(struct qmodem_voip_media_engine *engine)
{
	(void)engine;
}

void qmodem_voip_serial_set_attached(struct qmodem_voip_media_engine *engine,
				     int attached)
{
	(void)engine;
	(void)attached;
}

static int all_zero(const uint8_t *data, size_t length)
{
	while (length--)
		if (*data++)
			return 0;
	return 1;
}

static void write_le32(uint8_t *value, uint32_t number)
{
	value[0] = (uint8_t)number;
	value[1] = (uint8_t)(number >> 8);
	value[2] = (uint8_t)(number >> 16);
	value[3] = (uint8_t)(number >> 24);
}

int main(int argc, char **argv)
{
	struct qmodem_voip_browser_media browser;
	struct qmodem_voip_media_engine engine;
	uint8_t frame[QMODEM_VOIP_BROWSER_FRAME_SIZE] = { 0 };
	size_t certificate_length;
	size_t key_length;

	assert(argc == 1);
	(void)argv;
	memset(&browser, 0, sizeof(browser));
	memset(&engine, 0, sizeof(engine));
	assert(qmodem_voip_browser_configure(&browser, &engine, "192.0.2.1",
		NULL, NULL) == 0);
	certificate_length = browser.certificate_length;
	key_length = browser.key_length;
	assert(certificate_length == 0);
	assert(key_length == 0);
	write_le32(frame, QMODEM_VOIP_BROWSER_MAGIC);
	frame[4] = QMODEM_VOIP_BROWSER_VERSION;
	frame[5] = QMODEM_VOIP_BROWSER_FORMAT_S16LE;
	frame[6] = 1;
	write_le32(frame + 8, QMODEM_VOIP_BROWSER_RATE);
	write_le32(frame + 12, 1);
	write_le32(frame + 16, 10);
	write_le32(frame + 20, QMODEM_VOIP_BROWSER_FRAME_SAMPLES);
	frame[24] = 0xe8;
	frame[25] = 0x03;
	browser.ready = 1;
	browser.attached = 1;
	browser.call_revision = 9;
	browser.client = &browser;
	assert(qmodem_voip_browser_media_receive(&browser, frame, sizeof(frame)) == 0);
	assert(browser.uplink_frames == 1);
	assert(browser.uplink_non_silent_frames == 1);
	assert(browser.uplink_peak == 1000);

	/* 1:1 rate fast path must be bit-exact */
	{
		struct qmodem_voip_resampler rs = { 0 };
		int16_t src[160], dst[160];
		size_t out_n = 0;
		for (size_t i = 0; i < 160; i++)
			src[i] = (int16_t)(i * 100 - 8000);
		assert(qmodem_voip_resampler_process(&rs, src, 160, 8000, dst, 160, 8000, &out_n) == 0);
		assert(out_n == 160);
		assert(memcmp(src, dst, sizeof(src)) == 0);
		qmodem_voip_resampler_close(&rs);
	}

	/* Stateful streaming continuity across 10 consecutive 20 ms 440 Hz frames */
	{
		struct qmodem_voip_resampler up = { 0 };
		struct qmodem_voip_resampler down = { 0 };
		int16_t in8[160], out48[9600], in48[480], out8[800];
		size_t pos48 = 0, pos8 = 0;
		int max_step48 = 0, max_step8 = 0;
		for (size_t f = 0; f < 10; f++) {
			size_t n = 0;
			for (size_t i = 0; i < 160; i++) {
				double s = 16000.0 * sin(2.0 * 3.14159265358979323846 * 440.0 * (double)(f * 160 + i) / 8000.0);
				in8[i] = (int16_t)s;
			}
			assert(qmodem_voip_resampler_process(&up, in8, 160, 8000, out48 + pos48, 9600 - pos48, 48000, &n) == 0);
			assert(n == 960);
			pos48 += n;
		}
		for (size_t i = 1; i < pos48; i++) {
			int d = out48[i] - out48[i - 1];
			if (d < 0) d = -d;
			if (d > max_step48) max_step48 = d;
		}
		assert(max_step48 < 1100);
		for (size_t f = 0; f < 10; f++) {
			size_t n = 0;
			for (size_t i = 0; i < 480; i++) {
				double s = 16000.0 * sin(2.0 * 3.14159265358979323846 * 440.0 * (double)(f * 480 + i) / 48000.0);
				in48[i] = (int16_t)s;
			}
			assert(qmodem_voip_resampler_process(&down, in48, 480, 48000, out8 + pos8, 800 - pos8, 8000, &n) == 0);
			assert(n == 80);
			pos8 += n;
		}
		for (size_t i = 1; i < pos8; i++) {
			int d = out8[i] - out8[i - 1];
			if (d < 0) d = -d;
			if (d > max_step8) max_step8 = d;
		}
		assert(max_step8 < 6000);
		qmodem_voip_resampler_close(&up);
		qmodem_voip_resampler_close(&down);
	}

	/* (a) Chunked 48000->8000 (127 + 353 = 480 -> exact 80 samples, smooth sine) */
	{
		struct qmodem_voip_resampler down = { 0 };
		int16_t in48[480], out8[80];
		size_t n1 = 0, n2 = 0, total = 0;
		int max_step = 0;
		for (size_t i = 0; i < 480; i++)
			in48[i] = (int16_t)(16000.0 * sin(2.0 * 3.14159265358979323846 * 440.0 * (double)i / 48000.0));
		assert(qmodem_voip_resampler_process(&down, in48, 127, 48000, out8, 80, 8000, &n1) == 0);
		assert(n1 == 21);
		assert(qmodem_voip_resampler_process(&down, in48 + 127, 353, 48000, out8 + n1, 80 - n1, 8000, &n2) == 0);
		total = n1 + n2;
		assert(total == 80);
		for (size_t i = 25; i < total; i++) {
			int d = out8[i] - out8[i - 1];
			if (d < 0) d = -d;
			if (d > max_step) max_step = d;
		}
		assert(max_step < 6000);
		/* Capacity pre-check must fail before mutating phase/history */
		assert(qmodem_voip_resampler_process(&down, in48, 12, 48000, out8, 1, 8000, &n1) == -1);
		assert(down.dec_phase == 0);
		qmodem_voip_resampler_close(&down);
	}

	/* (b) Pure-zero silence -> exact all-zero output (zero dither) */
	{
		struct qmodem_voip_resampler up = { 0 };
		struct qmodem_voip_resampler down = { 0 };
		int16_t z8[160] = { 0 }, out48[960], z48[480] = { 0 }, out8[80];
		size_t n = 0;
		memset(out48, 0x55, sizeof(out48));
		memset(out8, 0x55, sizeof(out8));
		assert(qmodem_voip_resampler_process(&up, z8, 160, 8000, out48, 960, 48000, &n) == 0);
		assert(n == 960);
		for (size_t i = 0; i < 960; i++)
			assert(out48[i] == 0);
		assert(qmodem_voip_resampler_process(&down, z48, 480, 48000, out8, 80, 8000, &n) == 0);
		assert(n == 80);
		for (size_t i = 0; i < 80; i++)
			assert(out8[i] == 0);
		qmodem_voip_resampler_close(&up);
		qmodem_voip_resampler_close(&down);
	}

	/* (c) 5000 Hz stopband rejection on 48000->8000 (> 60 dB attenuation) */
	{
		struct qmodem_voip_resampler down = { 0 };
		int16_t in48[1920], out8[320];
		size_t n = 0;
		double in_sq = 0.0, out_sq = 0.0;
		double in_rms, out_rms, atten_db;
		for (size_t i = 0; i < 1920; i++) {
			in48[i] = (int16_t)(20000.0 * sin(2.0 * 3.14159265358979323846 * 5000.0 * (double)i / 48000.0));
			in_sq += (double)in48[i] * (double)in48[i];
		}
		assert(qmodem_voip_resampler_process(&down, in48, 1920, 48000, out8, 320, 8000, &n) == 0);
		assert(n == 320);
		for (size_t i = 32; i < n; i++)
			out_sq += (double)out8[i] * (double)out8[i];
		in_rms = sqrt(in_sq / 1920.0);
		out_rms = sqrt(out_sq / (double)(n - 32));
		atten_db = 20.0 * log10(in_rms / (out_rms > 1e-6 ? out_rms : 1e-6));
		assert(atten_db > 60.0);
		qmodem_voip_resampler_close(&down);
	}

	/* (d) Rate-switch cleanup (8k->48k then 48k->8k on same struct) */
	{
		struct qmodem_voip_resampler rs = { 0 };
		int16_t loud8[160], out48[960], z48[480] = { 0 }, out8[80];
		size_t n = 0;
		for (size_t i = 0; i < 160; i++)
			loud8[i] = 20000;
		assert(qmodem_voip_resampler_process(&rs, loud8, 160, 8000, out48, 960, 48000, &n) == 0);
		assert(n == 960);
		assert(rs.input_rate == 8000U && rs.output_rate == 48000U);
		assert(qmodem_voip_resampler_process(&rs, z48, 480, 48000, out8, 80, 8000, &n) == 0);
		assert(n == 80);
		assert(rs.input_rate == 48000U && rs.output_rate == 8000U);
		assert(rs.dec_phase == 0U);
		for (size_t i = 0; i < 80; i++)
			assert(out8[i] == 0);
		qmodem_voip_resampler_close(&rs);
	}

	/* Setup-phase uplink gating prevents canonical_to_modem overflow */
	qmodem_voip_media_queue_init(&engine.canonical_to_modem);
	browser.uplink_gated = 1;
	browser.uplink_count = 0;
	browser.sequence_seen = 0;
	browser.last_timestamp_ms = 0;
	for (uint32_t seq = 0; seq < 4; seq++) {
		write_le32(frame + 12, seq);
		write_le32(frame + 16, 100 + seq * 10);
		assert(qmodem_voip_browser_media_receive(&browser, frame, sizeof(frame)) == 0);
	}
	assert(qmodem_voip_media_queue_count(&engine.canonical_to_modem) == 0);
	browser.uplink_gated = 0;
	for (uint32_t seq = 4; seq < 6; seq++) {
		write_le32(frame + 12, seq);
		write_le32(frame + 16, 100 + seq * 10);
		assert(qmodem_voip_browser_media_receive(&browser, frame, sizeof(frame)) == 0);
	}
	assert(qmodem_voip_media_queue_count(&engine.canonical_to_modem) == 1);
	(void)pthread_mutex_destroy(&engine.canonical_to_modem.lock);

	/* qmodem_voip_media_queue_trim keeps newest frames, leaves next_sequence untouched */
	{
		struct qmodem_voip_media_queue q;
		struct qmodem_voip_media_frame popped;
		int16_t pcm[QMODEM_VOIP_MEDIA_SAMPLES];
		uint64_t seq_before;
		qmodem_voip_media_queue_init(&q);
		for (int i = 1; i <= 12; i++) {
			for (size_t s = 0; s < QMODEM_VOIP_MEDIA_SAMPLES; s++)
				pcm[s] = (int16_t)(i * 100);
			assert(qmodem_voip_media_queue_push(&q, pcm, QMODEM_VOIP_MEDIA_SAMPLES, (uint64_t)(i * 20)) == 0);
		}
		seq_before = q.next_sequence;
		assert(qmodem_voip_media_queue_trim(&q, 12, 1) == 0);
		assert(q.count == 12 && q.dropped == 0 && q.next_sequence == seq_before);
		assert(qmodem_voip_media_queue_trim(&q, 4, 0) == 8);
		assert(q.count == 4 && q.dropped == 0 && q.next_sequence == seq_before);
		assert(qmodem_voip_media_queue_trim(&q, 2, 1) == 2);
		assert(q.count == 2 && q.dropped == 2 && q.next_sequence == seq_before);
		assert(qmodem_voip_media_queue_pop(&q, &popped) == 0);
		assert(popped.samples[0] == 1100);
		assert(qmodem_voip_media_queue_pop(&q, &popped) == 0);
		assert(popped.samples[0] == 1200);
		assert(qmodem_voip_media_queue_count(&q) == 0);
		(void)pthread_mutex_destroy(&q.lock);
	}

	qmodem_voip_browser_media_reset_call(&browser);
	assert(browser.ready == 1);
	assert(browser.attached == 0);
	assert(browser.client == NULL);
	assert(browser.call_revision == 0);
	assert(engine.browser_media_ready == 0);

	qmodem_voip_browser_media_stop(&browser);
	assert(browser.certificate_length == certificate_length);
	assert(browser.key_length == key_length);
	assert(all_zero(browser.certificate_data, sizeof(browser.certificate_data)));
	assert(all_zero(browser.key_data, sizeof(browser.key_data)));

	qmodem_voip_browser_media_release(&browser);
	assert(browser.certificate_length == 0);
	assert(browser.key_length == 0);
	assert(all_zero(browser.certificate_data, sizeof(browser.certificate_data)));
	assert(all_zero(browser.key_data, sizeof(browser.key_data)));
	return 0;
}
