#define _POSIX_C_SOURCE 200809L

#include "media.h"
#include "media_serial.h"

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

void qmodem_voip_profile_default(struct qmodem_voip_modem_profile *profile)
{
	memset(profile, 0, sizeof(*profile));
	profile->sample_rate = 8000U;
	profile->frame_ms = 20U;
	profile->frame_samples = 160U;
	profile->frame_bytes = 320U;
}

int main(int argc, char **argv)
{
	struct qmodem_voip_media_engine engine;
	struct qmodem_voip_media_device device;
	int16_t stereo_in[QMODEM_VOIP_PCM_MAX_SAMPLES * QMODEM_VOIP_PCM_MAX_CHANNELS];
	int16_t mono[QMODEM_VOIP_PCM_MAX_SAMPLES];
	int16_t stereo_out[QMODEM_VOIP_PCM_MAX_SAMPLES * QMODEM_VOIP_PCM_MAX_CHANNELS];
	char serial_path[256];
	size_t i;

	assert(argc == 4);
	memset(&engine, 0, sizeof(engine));
	assert(sizeof(engine.alsa_capture) ==
		QMODEM_VOIP_PCM_MAX_SAMPLES * QMODEM_VOIP_PCM_MAX_CHANNELS * sizeof(int16_t));
	assert(sizeof(engine.alsa_playback) ==
		QMODEM_VOIP_PCM_MAX_SAMPLES * QMODEM_VOIP_PCM_MAX_CHANNELS * sizeof(int16_t));

	/* 48 kHz 20 ms = 960 frames; 96 kHz 20 ms = 1920 frames (max). */
	for (i = 0; i < 1920U; i++) {
		stereo_in[i * 2U] = 1000;
		stereo_in[i * 2U + 1U] = 3000;
	}
	qmodem_voip_pcm_stereo_to_mono(stereo_in, 960U, mono);
	assert(mono[0] == 2000 && mono[959] == 2000);
	qmodem_voip_pcm_stereo_to_mono(stereo_in, 1920U, mono);
	assert(mono[0] == 2000 && mono[1919] == 2000);

	qmodem_voip_pcm_mono_to_stereo(mono, 1920U, stereo_out);
	assert(stereo_out[0] == 2000 && stereo_out[1] == 2000);
	assert(stereo_out[1919U * 2U] == 2000 && stereo_out[1919U * 2U + 1U] == 2000);

	/* Dynamic VID:PID UAC discovery with split capture/playback PCM devices. */
	assert(qmodem_voip_media_discover_for_profile(argv[1], argv[2], "2-1",
		"12d1:15c1", &device) == 0);
	assert(!strcmp(device.playback_pcm_name, "hw:3,0"));
	assert(!strcmp(device.capture_pcm_name, "hw:3,1"));
	assert(qmodem_voip_media_discover_for_profile(argv[1], argv[2], "2-1",
		"dead:beef", &device) != 0);

	/* Dynamic VID:PID + custom bInterfaceNumber (03) + ttyACM serial discovery. */
	assert(qmodem_voip_serial_discover_ex(argv[1], argv[3], "3-1",
		"1e0e:9001", "03", "ttyACM", serial_path, sizeof(serial_path)) == 0);
	assert(strstr(serial_path, "/ttyACM2") != NULL);
	assert(qmodem_voip_serial_discover_ex(argv[1], argv[3], "3-1",
		"1e0e:9001", "01", "ttyACM", serial_path, sizeof(serial_path)) != 0);
	assert(qmodem_voip_serial_discover_ex(argv[1], argv[3], "3-1",
		"1e0e:9999", "03", "ttyACM", serial_path, sizeof(serial_path)) != 0);

	puts("PASS: stereo UAC conversion, split PCM devices, and dynamic serial discovery");
	return 0;
}
