#define _POSIX_C_SOURCE 200809L

#include "media.h"
#include "media_serial.h"

#include <assert.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

void qmodem_voip_profile_default(struct qmodem_voip_modem_profile *profile)
{
	memset(profile, 0, sizeof(*profile));
	profile->sample_rate = 8000U;
	profile->frame_ms = 20U;
	profile->frame_samples = 160U;
	profile->frame_bytes = 320U;
	profile->transfer_bytes = 1024U;
	profile->transfer_interval_ms = 64U;
}

void qmodem_voip_pcm_socket_close(struct qmodem_voip_media_engine *engine)
{
	(void)engine;
}

static size_t drain_fd(int fd)
{
	unsigned char buf[4096];
	size_t total = 0;
	ssize_t n;
	while ((n = read(fd, buf, sizeof(buf))) > 0)
		total += (size_t)n;
	return total;
}

int main(void)
{
	struct qmodem_voip_media_engine engine;
	int sv[2];
	int16_t pcm[QMODEM_VOIP_MEDIA_SAMPLES];
	uint64_t t;
	size_t total_written = 0;

	memset(&engine, 0, sizeof(engine));
	memset(pcm, 0x11, sizeof(pcm));
	qmodem_voip_profile_default(&engine.profile);
	qmodem_voip_media_queue_init(&engine.modem_to_canonical);
	qmodem_voip_media_queue_init(&engine.canonical_to_modem);
	assert(socketpair(AF_UNIX, SOCK_STREAM, 0, sv) == 0);
	assert(fcntl(sv[1], F_SETFL, O_NONBLOCK) == 0);
	assert(qmodem_voip_serial_adopt(&engine, sv[0], "/dev/ttyUSB1") == 0);
	atomic_store(&engine.serial.attached, 1);

	/* 60-minute virtual monotonic clock: 3,600,000 ms (1 ms ticks). */
	for (t = 0; t < 3600000ULL; t++) {
		if (t % 20ULL == 0) {
			assert(qmodem_voip_media_queue_push(&engine.canonical_to_modem,
				pcm, QMODEM_VOIP_MEDIA_SAMPLES, t) == 0);
		}
		assert(qmodem_voip_serial_playback(&engine, t) == 0);
		total_written += drain_fd(sv[1]);
	}

	/* Expected bytes in 3600s at 16000 B/s = 57,600,000 B (exact 64 ms cadence). */
	assert(total_written >= 57590000U && total_written <= 57610000U);
	assert(engine.canonical_to_modem.underruns == 0U);
	assert(atomic_load(&engine.serial.silence_fills) == 0U);
	assert(atomic_load(&engine.serial.tx_late_resets) == 0U);
	printf("PASS: 60-min (3.6M tick) virtual clock pacing bytes=%zu underruns=%llu silence=%llu\n",
		total_written,
		(unsigned long long)engine.canonical_to_modem.underruns,
		(unsigned long long)atomic_load(&engine.serial.silence_fills));

	/* Verify 24 ms jitter grace before silence fill and bounded <=250 ms drift nudge. */
	qmodem_voip_serial_reset_stream(&engine);
	qmodem_voip_media_queue_clear(&engine.canonical_to_modem);
	engine.serial.playback_primed = 1;
	engine.serial.next_playback_ms = 100U;
	assert(qmodem_voip_serial_playback(&engine, 100U) == 0);
	assert(qmodem_voip_serial_playback(&engine, 120U) == 0);
	assert(atomic_load(&engine.serial.silence_fills) == 0U);
	assert(engine.canonical_to_modem.underruns == 0U);
	assert(qmodem_voip_serial_playback(&engine, 125U) == 0);
	assert(atomic_load(&engine.serial.silence_fills) == 1U);
	(void)drain_fd(sv[1]);

	/* Drift nudge caps strictly at 250 ms cumulative per call. */
	qmodem_voip_serial_reset_stream(&engine);
	qmodem_voip_media_queue_clear(&engine.canonical_to_modem);
	for (t = 0; t < 300ULL; t++) {
		unsigned k;
		for (k = 0; k < 4U; k++)
			(void)qmodem_voip_media_queue_push(&engine.canonical_to_modem,
				pcm, QMODEM_VOIP_MEDIA_SAMPLES, t * 64ULL);
		engine.serial.rx_active = 1;
		engine.serial.last_rx_ms = t * 64ULL;
		assert(qmodem_voip_serial_playback(&engine, t * 64ULL + 1000ULL) == 0);
		(void)drain_fd(sv[1]);
	}
	assert(engine.serial.drift_nudged_ms <= 250U);
	printf("PASS: 24ms jitter grace and bounded drift nudge (%llums <= 250ms)\n",
		(unsigned long long)engine.serial.drift_nudged_ms);

	qmodem_voip_serial_close(&engine);
	assert(close(sv[1]) == 0);
	return 0;
}
