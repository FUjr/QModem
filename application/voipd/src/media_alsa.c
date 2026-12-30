#define _POSIX_C_SOURCE 200809L

#include "media.h"
#include "media_pcm_socket.h"
#include "media_serial.h"

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <alloca.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <syslog.h>

#define QMODEM_VOIP_PI 3.14159265358979323846

#ifndef QMODEM_VOIP_HOST_TEST
#include <alsa/asoundlib.h>
#endif

void qmodem_voip_pcm_stereo_to_mono(const int16_t *interleaved, size_t frames,
				    int16_t *mono)
{
	size_t i;
	if (!interleaved || !mono)
		return;
	for (i = 0; i < frames; i++) {
		int32_t sum = (int32_t)interleaved[i * 2U] +
			(int32_t)interleaved[i * 2U + 1U];
		mono[i] = (int16_t)(sum / 2);
	}
}

void qmodem_voip_pcm_mono_to_stereo(const int16_t *mono, size_t frames,
				    int16_t *interleaved)
{
	size_t i;
	if (!mono || !interleaved)
		return;
	for (i = 0; i < frames; i++) {
		interleaved[i * 2U] = mono[i];
		interleaved[i * 2U + 1U] = mono[i];
	}
}

static int line(const char *path, char *value, size_t size)
{
	FILE *file = fopen(path, "r");
	if (!file || !fgets(value, (int)size, file)) {
		if (file)
			fclose(file);
		return -1;
	}
	fclose(file);
	value[strcspn(value, "\r\n")] = '\0';
	return 0;
}

static int valid_hex_id(const char *value)
{
	size_t len = value ? strlen(value) : 0;
	return len > 0 && len <= 4 &&
		strspn(value, "0123456789abcdefABCDEF") == len;
}

static int split_usb_id(const char *usb_id, char vendor[8], char product[8])
{
	const char *colon;
	size_t vlen;
	if (!usb_id || !usb_id[0] || !strcmp(usb_id, "*"))
		return 0;
	colon = strchr(usb_id, ':');
	if (!colon)
		return -1;
	vlen = (size_t)(colon - usb_id);
	if (vlen == 0 || vlen > 4 || strlen(colon + 1) == 0 || strlen(colon + 1) > 4)
		return -1;
	memcpy(vendor, usb_id, vlen);
	vendor[vlen] = '\0';
	(void)snprintf(product, 8, "%s", colon + 1);
	return (valid_hex_id(vendor) && valid_hex_id(product)) ? 1 : -1;
}

static int identity(const char *root, const char *slot, const char *expected_usb_id)
{
	char path[256], value[128];
	char exp_vendor[8] = { 0 }, exp_product[8] = { 0 };
	int check_exact = split_usb_id(expected_usb_id, exp_vendor, exp_product);
	if (check_exact < 0)
		return -1;
	(void)snprintf(path, sizeof(path), "%s/%s/idVendor", root, slot);
	if (line(path, value, sizeof(value)) || !valid_hex_id(value))
		return -1;
	if (check_exact && strcasecmp(value, exp_vendor) != 0)
		return -1;
	(void)snprintf(path, sizeof(path), "%s/%s/idProduct", root, slot);
	if (line(path, value, sizeof(value)) || !valid_hex_id(value))
		return -1;
	if (check_exact && strcasecmp(value, exp_product) != 0)
		return -1;
	return 0;
}

static int card_for_slot(const char *root, const char *slot, unsigned *card)
{
	char path[512];
	DIR *interfaces;
	struct dirent *entry;
	(void)snprintf(path, sizeof(path), "%s/%s", root, slot);
	interfaces = opendir(path);
	if (!interfaces)
		return -1;
	while ((entry = readdir(interfaces))) {
		DIR *sound;
		struct dirent *sound_entry;
		if (entry->d_name[0] == '.')
			continue;
		(void)snprintf(path, sizeof(path), "%s/%s/%s/sound", root, slot, entry->d_name);
		sound = opendir(path);
		if (!sound)
			continue;
		while ((sound_entry = readdir(sound))) {
			unsigned parsed;
			if (sscanf(sound_entry->d_name, "card%u", &parsed) == 1) {
				closedir(sound);
				closedir(interfaces);
				*card = parsed;
				return 0;
			}
		}
		closedir(sound);
	}
	closedir(interfaces);
	return -1;
}

static int find_card_pcm(const char *proc, unsigned card,
			 unsigned *capture_device, unsigned *playback_device)
{
	char path[256], text[1024];
	FILE *file;
	int have_cap = 0, have_play = 0;
	unsigned cap_dev = 0, play_dev = 0;

	(void)snprintf(path, sizeof(path), "%s/pcm", proc);
	file = fopen(path, "r");
	if (!file)
		return -1;
	while (fgets(text, sizeof(text), file)) {
		unsigned parsed_card, parsed_device;
		int cap, play;
		if (sscanf(text, "%u-%u:", &parsed_card, &parsed_device) != 2 ||
		    parsed_card != card)
			continue;
		cap = strstr(text, "capture") != NULL;
		play = strstr(text, "playback") != NULL;
		if (cap && play) {
			*capture_device = parsed_device;
			*playback_device = parsed_device;
			fclose(file);
			return 0;
		}
		if (cap && !have_cap) {
			cap_dev = parsed_device;
			have_cap = 1;
		}
		if (play && !have_play) {
			play_dev = parsed_device;
			have_play = 1;
		}
	}
	fclose(file);
	if (have_cap && have_play) {
		*capture_device = cap_dev;
		*playback_device = play_dev;
		return 0;
	}
	return -1;
}

static int valid_alsa_name(const char *name)
{
	const unsigned char *p = (const unsigned char *)name;
	if (!name || !name[0] || strlen(name) >= 32U)
		return 0;
	while (*p) {
		if (!isalnum(*p) && *p != ':' && *p != ',' && *p != '_' && *p != '-' && *p != '.')
			return 0;
		p++;
	}
	return 1;
}

int qmodem_voip_media_discover_for_profile(const char *sysfs_root,
					   const char *proc_root,
					   const char *recorded_slot,
					   const char *expected_usb_id,
					   struct qmodem_voip_media_device *device)
{
	DIR *directory;
	struct dirent *entry;
	unsigned card = 0, cap_dev = 0, play_dev = 0;
	char found[64] = { 0 };
	if (!sysfs_root || !proc_root || !recorded_slot || !device ||
	    strlen(recorded_slot) >= sizeof(found))
		return -1;
	directory = opendir(sysfs_root);
	if (!directory)
		return -1;
	while ((entry = readdir(directory))) {
		if (!strcmp(entry->d_name, recorded_slot) &&
		    identity(sysfs_root, entry->d_name, expected_usb_id) == 0) {
			memcpy(found, entry->d_name, strlen(entry->d_name) + 1U);
			break;
		}
	}
	closedir(directory);
	if (!found[0])
		return -1;
	if (card_for_slot(sysfs_root, found, &card) ||
	    find_card_pcm(proc_root, card, &cap_dev, &play_dev))
		return -2; /* Exact modem present, but no duplex/paired UAC endpoint. */
	memset(device, 0, sizeof(*device));
	(void)snprintf(device->slot, sizeof(device->slot), "%s", found);
	(void)snprintf(device->pcm_name, sizeof(device->pcm_name), "hw:%u,%u", card, cap_dev);
	(void)snprintf(device->capture_pcm_name, sizeof(device->capture_pcm_name),
		"hw:%u,%u", card, cap_dev);
	(void)snprintf(device->playback_pcm_name, sizeof(device->playback_pcm_name),
		"hw:%u,%u", card, play_dev);
	device->card = card;
	device->device = cap_dev;
	device->capture_channels = 1U;
	device->playback_channels = 1U;
	device->full_duplex = 1;
	return 0;
}

int qmodem_voip_media_discover(const char *sysfs_root, const char *proc_root,
				const char *recorded_slot, struct qmodem_voip_media_device *device)
{
	return qmodem_voip_media_discover_for_profile(sysfs_root, proc_root,
		recorded_slot, NULL, device);
}

#ifndef QMODEM_VOIP_HOST_TEST
static int configure(snd_pcm_t *pcm, snd_pcm_stream_t stream, unsigned *rate,
		     unsigned *channels_out)
{
	snd_pcm_hw_params_t *params;
	snd_pcm_sw_params_t *software;
	snd_pcm_uframes_t period, buffer;
	int rc;
	unsigned channels = 1U;
	int direction = 0;
	snd_pcm_hw_params_alloca(&params);
	snd_pcm_sw_params_alloca(&software);
	if ((rc = snd_pcm_hw_params_any(pcm, params)) < 0 ||
		(rc = snd_pcm_hw_params_set_access(pcm, params, SND_PCM_ACCESS_RW_INTERLEAVED)) < 0 ||
		(rc = snd_pcm_hw_params_set_format(pcm, params, SND_PCM_FORMAT_S16_LE)) < 0 ||
		(rc = snd_pcm_hw_params_set_channels_near(pcm, params, &channels)) < 0 ||
		(channels != 1U && channels != QMODEM_VOIP_PCM_MAX_CHANNELS) ||
		(rc = snd_pcm_hw_params_set_rate_near(pcm, params, rate, &direction)) < 0)
		return rc < 0 ? rc : -EINVAL;
	/* ALSA's default can buffer seconds and delay playback until it fills. */
	period = *rate / 50U;
	buffer = period * 4U;
	if ((rc = snd_pcm_hw_params_set_period_size_near(pcm, params, &period, &direction)) < 0 ||
		(rc = snd_pcm_hw_params_set_buffer_size_near(pcm, params, &buffer)) < 0 ||
		(rc = snd_pcm_hw_params(pcm, params)) < 0 ||
		(rc = snd_pcm_sw_params_current(pcm, software)) < 0 ||
		(rc = snd_pcm_sw_params_set_start_threshold(pcm, software, period)) < 0 ||
		(rc = snd_pcm_sw_params_set_avail_min(pcm, software, period)) < 0 ||
		(rc = snd_pcm_sw_params(pcm, software)) < 0 ||
		(rc = snd_pcm_prepare(pcm)) < 0)
		return rc < 0 ? rc : -EINVAL;
	if (channels_out)
		*channels_out = channels;
	(void)stream;
	return 0;
}
#endif

int qmodem_voip_media_probe(struct qmodem_voip_media_device *device)
{
#ifdef QMODEM_VOIP_HOST_TEST
	return device && device->full_duplex && device->capture_rate &&
		device->playback_rate ? 0 : -1;
#else
	snd_pcm_t *capture = NULL, *playback = NULL;
	unsigned capture_rate, playback_rate;
	unsigned capture_channels = 1U, playback_channels = 1U;
	const char *cap_name, *play_name;
	int rc;
	if (!device || !device->full_duplex)
		return -EINVAL;
	cap_name = device->capture_pcm_name[0] ? device->capture_pcm_name : device->pcm_name;
	play_name = device->playback_pcm_name[0] ? device->playback_pcm_name : device->pcm_name;
	capture_rate = device->capture_rate ? device->capture_rate : 8000U;
	playback_rate = device->playback_rate ? device->playback_rate : 8000U;
	rc = snd_pcm_open(&capture, cap_name, SND_PCM_STREAM_CAPTURE, SND_PCM_NONBLOCK);
	if (rc >= 0)
		rc = snd_pcm_open(&playback, play_name, SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK);
	if (rc >= 0)
		rc = configure(capture, SND_PCM_STREAM_CAPTURE, &capture_rate, &capture_channels);
	if (rc >= 0)
		rc = configure(playback, SND_PCM_STREAM_PLAYBACK, &playback_rate, &playback_channels);
	if (capture)
		snd_pcm_close(capture);
	if (playback)
		snd_pcm_close(playback);
	if (rc < 0)
		return rc;
	if (!capture_rate || !playback_rate || capture_rate % 50U || playback_rate % 50U ||
	    capture_rate / 50U > QMODEM_VOIP_PCM_MAX_SAMPLES ||
	    playback_rate / 50U > QMODEM_VOIP_PCM_MAX_SAMPLES)
		return -EINVAL;
	device->capture_rate = capture_rate;
	device->playback_rate = playback_rate;
	device->capture_channels = capture_channels;
	device->playback_channels = playback_channels;
	return 0;
#endif
}

static int alsa_capture_impl(struct qmodem_voip_media_engine *engine,
			     uint64_t timestamp_ms)
{
#ifdef QMODEM_VOIP_HOST_TEST
	(void)engine;
	(void)timestamp_ms;
	return -1;
#else
	int16_t mono[QMODEM_VOIP_PCM_MAX_SAMPLES];
	size_t expected, produced = 0;
	unsigned ch;
	const int16_t *source;
	snd_pcm_sframes_t received;
	if (!engine || !atomic_load(&engine->ready) || !engine->device.capture_rate)
		return -1;
	expected = engine->device.capture_rate / 50U;
	ch = engine->device.capture_channels ? engine->device.capture_channels : 1U;
	if (!expected || expected > QMODEM_VOIP_PCM_MAX_SAMPLES ||
	    ch > QMODEM_VOIP_PCM_MAX_CHANNELS || !engine->capture_pcm)
		return -1;
	received = snd_pcm_readi(engine->capture_pcm,
		engine->alsa_capture + engine->alsa_capture_used * ch,
		expected - engine->alsa_capture_used);
	if (received == -EAGAIN || received == 0) {
		engine->alsa_io_errors = 0;
		return 0;
	}
	if (received < 0) {
		if (received == -ENODEV || received == -EIO || ++engine->alsa_io_errors >= 50)
			atomic_store(&engine->alsa_io_failed, 1);
		engine->alsa_capture_used = 0;
		if (received == -EPIPE || received == -ESTRPIPE)
			(void)snd_pcm_prepare(engine->capture_pcm);
		return -1;
	}
	engine->alsa_io_errors = 0;
	engine->alsa_capture_used += (size_t)received;
	if (engine->alsa_capture_used != expected)
		return 0;
	engine->alsa_capture_used = 0;
	if (ch == 2U) {
		qmodem_voip_pcm_stereo_to_mono(engine->alsa_capture, expected, mono);
		source = mono;
	} else {
		source = engine->alsa_capture;
	}
	if (qmodem_voip_resampler_process(&engine->alsa_capture_resampler, source, expected,
		engine->device.capture_rate,
		engine->alsa_canonical + engine->alsa_canonical_used,
		(sizeof(engine->alsa_canonical) / sizeof(engine->alsa_canonical[0])) -
			engine->alsa_canonical_used,
		QMODEM_VOIP_MEDIA_RATE, &produced))
		return -1;
	engine->alsa_canonical_used += produced;
	while (engine->alsa_canonical_used >= QMODEM_VOIP_MEDIA_SAMPLES) {
		size_t rem = engine->alsa_canonical_used - QMODEM_VOIP_MEDIA_SAMPLES;
		if (qmodem_voip_media_queue_push(&engine->modem_to_canonical,
			engine->alsa_canonical, QMODEM_VOIP_MEDIA_SAMPLES, timestamp_ms))
			return -1;
		if (rem)
			memmove(engine->alsa_canonical,
				engine->alsa_canonical + QMODEM_VOIP_MEDIA_SAMPLES,
				rem * sizeof(int16_t));
		engine->alsa_canonical_used = rem;
	}
	return 0;
#endif
}

static int alsa_playback_impl(struct qmodem_voip_media_engine *engine,
			      uint64_t timestamp_ms)
{
#ifdef QMODEM_VOIP_HOST_TEST
	(void)engine;
	(void)timestamp_ms;
	return -1;
#else
	struct qmodem_voip_media_frame frame;
	int16_t mono[QMODEM_VOIP_PCM_MAX_SAMPLES];
	size_t expected, produced = 0;
	unsigned ch;
	snd_pcm_sframes_t written;
	if (!engine || !atomic_load(&engine->ready) || !engine->device.playback_rate || !engine->playback_pcm)
		return -1;
	expected = engine->device.playback_rate / 50U;
	ch = engine->device.playback_channels ? engine->device.playback_channels : 1U;
	if (!expected || expected > QMODEM_VOIP_PCM_MAX_SAMPLES ||
	    ch > QMODEM_VOIP_PCM_MAX_CHANNELS)
		return -1;
	if (!engine->alsa_playback_count) {
		int16_t *dst = (ch == 2U) ? mono : engine->alsa_playback;
		if (qmodem_voip_media_queue_pop(&engine->canonical_to_modem, &frame) < 0)
			return 0;
		if (qmodem_voip_resampler_process(&engine->alsa_playback_resampler,
			frame.samples, QMODEM_VOIP_MEDIA_SAMPLES,
			QMODEM_VOIP_MEDIA_RATE, dst, QMODEM_VOIP_PCM_MAX_SAMPLES,
			engine->device.playback_rate, &produced))
			return -1;
		if (!produced)
			return 0;
		if (ch == 2U)
			qmodem_voip_pcm_mono_to_stereo(mono, produced, engine->alsa_playback);
		engine->alsa_playback_count = produced;
		engine->alsa_playback_used = 0;
	}
	written = snd_pcm_writei(engine->playback_pcm,
		engine->alsa_playback + engine->alsa_playback_used * ch,
		engine->alsa_playback_count - engine->alsa_playback_used);
	if (written == -EAGAIN || written == 0)
		return 0;
	if (written < 0) {
		if (written == -ENODEV || written == -EIO)
			atomic_store(&engine->alsa_io_failed, 1);
		engine->alsa_playback_count = engine->alsa_playback_used = 0;
		if (written == -EPIPE || written == -ESTRPIPE)
			(void)snd_pcm_prepare(engine->playback_pcm);
		return -1;
	}
	engine->alsa_playback_used += (size_t)written;
	if (engine->alsa_playback_used == engine->alsa_playback_count)
		engine->alsa_playback_count = engine->alsa_playback_used = 0;
	(void)timestamp_ms;
	return 0;
#endif
}

static void alsa_detach_impl(struct qmodem_voip_media_engine *engine)
{
	qmodem_voip_resampler_reset(&engine->alsa_capture_resampler);
	qmodem_voip_resampler_reset(&engine->alsa_playback_resampler);
	engine->alsa_canonical_used = 0;
#ifndef QMODEM_VOIP_HOST_TEST
	if (engine->capture_pcm) {
		snd_pcm_drop(engine->capture_pcm);
		snd_pcm_prepare(engine->capture_pcm);
	}
	if (engine->playback_pcm) {
		snd_pcm_drop(engine->playback_pcm);
		snd_pcm_prepare(engine->playback_pcm);
	}
#else
	(void)engine;
#endif
}

static void alsa_close_impl(struct qmodem_voip_media_engine *engine)
{
	qmodem_voip_resampler_close(&engine->alsa_capture_resampler);
	qmodem_voip_resampler_close(&engine->alsa_playback_resampler);
#ifndef QMODEM_VOIP_HOST_TEST
	if (engine->capture_pcm)
		snd_pcm_close(engine->capture_pcm);
	if (engine->playback_pcm)
		snd_pcm_close(engine->playback_pcm);
#else
	(void)engine;
#endif
}

static const struct qmodem_voip_media_ops alsa_media_ops = {
	.name = "alsa",
	.capture = alsa_capture_impl,
	.playback = alsa_playback_impl,
	.detach = alsa_detach_impl,
	.close = alsa_close_impl
};

int qmodem_voip_media_capture(struct qmodem_voip_media_engine *engine,
				uint64_t timestamp_ms)
{
	if (engine && engine->ops && engine->ops->capture)
		return engine->ops->capture(engine, timestamp_ms);
	if (engine && engine->backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL)
		return qmodem_voip_serial_capture(engine, timestamp_ms);
	if (engine && engine->backend == QMODEM_VOIP_MEDIA_BACKEND_PCM_SOCKET)
		return qmodem_voip_pcm_socket_capture(engine, timestamp_ms);
	return alsa_capture_impl(engine, timestamp_ms);
}

int qmodem_voip_media_playback(struct qmodem_voip_media_engine *engine,
				uint64_t timestamp_ms)
{
	if (engine && engine->ops && engine->ops->playback)
		return engine->ops->playback(engine, timestamp_ms);
	if (engine && engine->backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL)
		return qmodem_voip_serial_playback(engine, timestamp_ms);
	if (engine && engine->backend == QMODEM_VOIP_MEDIA_BACKEND_PCM_SOCKET)
		return qmodem_voip_pcm_socket_playback(engine, timestamp_ms);
	return alsa_playback_impl(engine, timestamp_ms);
}

int qmodem_voip_media_self_test(struct qmodem_voip_media_device *device,
				 struct qmodem_voip_media_tone *tone)
{
	int16_t canonical[QMODEM_VOIP_MEDIA_SAMPLES];
	int16_t playback[QMODEM_VOIP_BROWSER_SAMPLES];
	int16_t capture[QMODEM_VOIP_BROWSER_SAMPLES];
	int16_t measured[QMODEM_VOIP_MEDIA_SAMPLES];
	size_t playback_samples = 0, capture_samples = 0, measured_samples = 0;
	unsigned i;
	if (!device || !tone || !device->full_duplex || !device->capture_rate || !device->playback_rate)
		return -1;
	for (i = 0; i < QMODEM_VOIP_MEDIA_SAMPLES; i++)
		canonical[i] = (int16_t)(12000.0 * sin((2.0 * QMODEM_VOIP_PI * 1000.0 * i) / QMODEM_VOIP_MEDIA_RATE));
	if (qmodem_voip_media_resample(canonical, QMODEM_VOIP_MEDIA_SAMPLES,
		QMODEM_VOIP_MEDIA_RATE, playback, QMODEM_VOIP_BROWSER_SAMPLES,
		device->playback_rate, &playback_samples))
		return -1;
#ifdef QMODEM_VOIP_HOST_TEST
	if (playback_samples > QMODEM_VOIP_BROWSER_SAMPLES)
		return -1;
	memcpy(capture, playback, playback_samples * sizeof(*capture));
	capture_samples = playback_samples;
#else
	{
		snd_pcm_t *out = NULL, *in = NULL;
		unsigned out_ch = 1U, in_ch = 1U;
		const char *play_name = device->playback_pcm_name[0] ?
			device->playback_pcm_name : device->pcm_name;
		const char *cap_name = device->capture_pcm_name[0] ?
			device->capture_pcm_name : device->pcm_name;
		int written, read;
		if (snd_pcm_open(&out, play_name, SND_PCM_STREAM_PLAYBACK, 0) < 0 ||
			snd_pcm_open(&in, cap_name, SND_PCM_STREAM_CAPTURE, 0) < 0 ||
			configure(out, SND_PCM_STREAM_PLAYBACK, &device->playback_rate, &out_ch) ||
			configure(in, SND_PCM_STREAM_CAPTURE, &device->capture_rate, &in_ch)) {
			if (out)
				snd_pcm_close(out);
			if (in)
				snd_pcm_close(in);
			return -1;
		}
		if (out_ch == 2U) {
			int16_t stereo_out[QMODEM_VOIP_BROWSER_SAMPLES * QMODEM_VOIP_PCM_MAX_CHANNELS];
			qmodem_voip_pcm_mono_to_stereo(playback, playback_samples, stereo_out);
			written = (int)snd_pcm_writei(out, stereo_out, playback_samples);
		} else {
			written = (int)snd_pcm_writei(out, playback, playback_samples);
		}
		if (in_ch == 2U) {
			int16_t stereo_in[QMODEM_VOIP_BROWSER_SAMPLES * QMODEM_VOIP_PCM_MAX_CHANNELS];
			read = (int)snd_pcm_readi(in, stereo_in, QMODEM_VOIP_BROWSER_SAMPLES);
			if (read > 0)
				qmodem_voip_pcm_stereo_to_mono(stereo_in, (size_t)read, capture);
		} else {
			read = (int)snd_pcm_readi(in, capture, QMODEM_VOIP_BROWSER_SAMPLES);
		}
		snd_pcm_close(out);
		snd_pcm_close(in);
		if (written != (int)playback_samples || read <= 0)
			return -1;
		capture_samples = (size_t)read;
	}
#endif
	if (qmodem_voip_media_resample(capture, capture_samples, device->capture_rate,
		measured, QMODEM_VOIP_MEDIA_SAMPLES, QMODEM_VOIP_MEDIA_RATE, &measured_samples) ||
		measured_samples != QMODEM_VOIP_MEDIA_SAMPLES)
		return -1;
	qmodem_voip_media_tone_analyse(measured, measured_samples, QMODEM_VOIP_MEDIA_RATE, tone);
	memset(canonical, 0, sizeof(canonical));
	memset(playback, 0, sizeof(playback));
	memset(capture, 0, sizeof(capture));
	memset(measured, 0, sizeof(measured));
	return tone->valid ? 0 : -1;
}

static int recorded_media(char *slot, size_t slot_size, char *method,
			  size_t method_size, char *cap_dev, size_t cap_size,
			  char *play_dev, size_t play_size)
{
	const char *journal = getenv("QMODEM_VOIP_JOURNAL");
	char text[256];
	FILE *file;
	if (!journal)
		journal = "/var/lib/qmodem_voip/modem-safety.journal";
	file = fopen(journal, "r");
	if (!file)
		return -1;
	while (fgets(text, sizeof(text), file)) {
		if (strncmp(text, "slot=", 5) == 0) {
			text[5 + strcspn(text + 5, "\r\n")] = '\0';
			if (text[5] && strlen(text + 5) < slot_size)
				(void)snprintf(slot, slot_size, "%s", text + 5);
		} else if (strncmp(text, "media_method=", 13) == 0) {
			text[13 + strcspn(text + 13, "\r\n")] = '\0';
			if (text[13] && strlen(text + 13) < method_size)
				(void)snprintf(method, method_size, "%s", text + 13);
		} else if (strncmp(text, "alsa_capture_device=", 20) == 0 && cap_dev) {
			text[20 + strcspn(text + 20, "\r\n")] = '\0';
			if (text[20] && strlen(text + 20) < cap_size)
				(void)snprintf(cap_dev, cap_size, "%s", text + 20);
		} else if (strncmp(text, "alsa_playback_device=", 21) == 0 && play_dev) {
			text[21 + strcspn(text + 21, "\r\n")] = '\0';
			if (text[21] && strlen(text + 21) < play_size)
				(void)snprintf(play_dev, play_size, "%s", text + 21);
		}
	}
	fclose(file);
	return slot[0] && method[0] ? 0 : -1;
}

static int start_alsa_streams(struct qmodem_voip_media_engine *engine,
			      enum qmodem_voip_media_backend backend)
{
	int rc;
	struct qmodem_voip_media_tone tone = { 0 };
	engine->device.capture_rate = engine->device.playback_rate =
		engine->profile.sample_rate ? engine->profile.sample_rate : 8000U;
#ifdef QMODEM_VOIP_HOST_TEST
	engine->device.capture_rate = QMODEM_VOIP_BROWSER_RATE;
	engine->device.playback_rate = QMODEM_VOIP_BROWSER_RATE;
#endif
	if ((rc = qmodem_voip_media_probe(&engine->device)) != 0) {
		syslog(LOG_ERR, "qmodem_voip media: ALSA probe failed for %s/%s (%d)",
			engine->device.capture_pcm_name, engine->device.playback_pcm_name, rc);
		qmodem_voip_media_release(engine);
		return rc == -EINVAL || rc == -ENOENT || rc == -ENODEV ? -2 : -1;
	}
	if (getenv("QMODEM_VOIP_STARTUP_TONE_TEST") &&
		qmodem_voip_media_self_test(&engine->device, &tone)) {
		qmodem_voip_media_release(engine);
		return -1;
	}
#ifndef QMODEM_VOIP_HOST_TEST
	engine->backend = backend;
	engine->ops = &alsa_media_ops;
	const char *cap_name = engine->device.capture_pcm_name[0] ?
		engine->device.capture_pcm_name : engine->device.pcm_name;
	const char *play_name = engine->device.playback_pcm_name[0] ?
		engine->device.playback_pcm_name : engine->device.pcm_name;
	if (snd_pcm_open(&engine->capture_pcm, cap_name,
		SND_PCM_STREAM_CAPTURE, SND_PCM_NONBLOCK) < 0 ||
		snd_pcm_open(&engine->playback_pcm, play_name,
		SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK) < 0 ||
		configure(engine->capture_pcm, SND_PCM_STREAM_CAPTURE,
			&engine->device.capture_rate, &engine->device.capture_channels) ||
		configure(engine->playback_pcm, SND_PCM_STREAM_PLAYBACK,
			&engine->device.playback_rate, &engine->device.playback_channels)) {
		qmodem_voip_media_release(engine);
		return -1;
	}
#endif
	engine->backend = backend;
	engine->ops = &alsa_media_ops;
	atomic_store(&engine->ready, 1);
	engine->browser_media_ready = 0;
	return atomic_load(&engine->ready) ? 0 : -1;
}

int qmodem_voip_media_engine_start(struct qmodem_voip_media_engine *engine)
{
	char slot[64] = { 0 };
	char method[32] = { 0 };
	char cap_dev[32] = { 0 };
	char play_dev[32] = { 0 };
	int rc;
	const char *sysfs = getenv("QMODEM_VOIP_SYSFS_ROOT");
	const char *proc = getenv("QMODEM_VOIP_PROC_ASOUND_ROOT");
	const char *devices = getenv("QMODEM_VOIP_DEVICE_ROOT");
	if (!engine || recorded_media(slot, sizeof(slot), method, sizeof(method),
		cap_dev, sizeof(cap_dev), play_dev, sizeof(play_dev))) {
		syslog(LOG_ERR, "qmodem_voip media: journal slot unavailable");
		return -1;
	}
	if (!sysfs)
		sysfs = "/sys/bus/usb/devices";
	if (!proc)
		proc = "/proc/asound";
	if (!devices)
		devices = "/dev";
	qmodem_voip_media_release(engine);
	qmodem_voip_media_queue_init(&engine->modem_to_canonical);
	qmodem_voip_media_queue_init(&engine->canonical_to_modem);
	if (strcmp(method, "serial_pcm") == 0) {
		if (qmodem_voip_serial_start(engine, sysfs, devices, slot)) {
			qmodem_voip_media_release(engine);
			syslog(LOG_ERR, "qmodem_voip media: serial PCM discovery failed");
			return -1;
		}
		return 0;
	}
	if (strcmp(method, "pcm_socket") == 0) {
		if (qmodem_voip_pcm_socket_start(engine)) {
			qmodem_voip_media_release(engine);
			syslog(LOG_ERR, "qmodem_voip media: PCM socket path missing from profile");
			return -1;
		}
		return 0;
	}
	if (strcmp(method, "alsa_card") == 0) {
		const char *cap = cap_dev[0] ? cap_dev : engine->profile.alsa_capture_device;
		const char *play = play_dev[0] ? play_dev :
			(engine->profile.alsa_playback_device[0] ?
			 engine->profile.alsa_playback_device : cap);
		if (!valid_alsa_name(cap) || !valid_alsa_name(play)) {
			syslog(LOG_ERR, "qmodem_voip media: invalid or missing ALSA card device");
			qmodem_voip_media_release(engine);
			return -1;
		}
		memset(&engine->device, 0, sizeof(engine->device));
		(void)snprintf(engine->device.slot, sizeof(engine->device.slot), "%s", slot);
		(void)snprintf(engine->device.pcm_name, sizeof(engine->device.pcm_name), "%s", cap);
		(void)snprintf(engine->device.capture_pcm_name,
			sizeof(engine->device.capture_pcm_name), "%s", cap);
		(void)snprintf(engine->device.playback_pcm_name,
			sizeof(engine->device.playback_pcm_name), "%s", play);
		engine->device.capture_channels = 1U;
		engine->device.playback_channels = 1U;
		engine->device.full_duplex = 1;
		return start_alsa_streams(engine, QMODEM_VOIP_MEDIA_BACKEND_ALSA_CARD);
	}
	if (strcmp(method, "uac") != 0) {
		qmodem_voip_media_release(engine);
		return -1;
	}
	if ((rc = qmodem_voip_media_discover_for_profile(sysfs, proc, slot,
		engine->profile.usb_id, &engine->device)) != 0) {
		syslog(LOG_ERR, "qmodem_voip media: UAC discovery failed for recorded slot");
		qmodem_voip_media_release(engine);
		return rc;
	}
	return start_alsa_streams(engine, QMODEM_VOIP_MEDIA_BACKEND_UAC);
}
