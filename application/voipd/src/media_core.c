#include "media.h"
#include "media_pcm_socket.h"
#include "media_serial.h"
#include "g711.h"

#include <math.h>
#include <string.h>

#ifndef QMODEM_VOIP_HOST_TEST
#include <alsa/asoundlib.h>
#endif

#ifndef QMODEM_VOIP_HOST_TEST
#include <soxr.h>
#endif

static void zero(void *value, size_t length)
{
	volatile unsigned char *bytes = value;
	while (length--)
		*bytes++ = 0;
}

void qmodem_voip_media_queue_init(struct qmodem_voip_media_queue *queue)
{
	if (!queue)
		return;
	zero(queue, sizeof(*queue));
	if (pthread_mutex_init(&queue->lock, NULL) == 0)
		queue->lock_ready = 1;
}

int qmodem_voip_media_queue_push(struct qmodem_voip_media_queue *queue,
				 const int16_t *samples, size_t sample_count,
				 uint64_t timestamp_ms)
{
	unsigned slot;
	if (!queue || !samples || sample_count != QMODEM_VOIP_MEDIA_SAMPLES)
		return -1;
	if (!queue->lock_ready || pthread_mutex_lock(&queue->lock) != 0)
		return -1;
	if (queue->count == QMODEM_VOIP_MEDIA_QUEUE_FRAMES) {
		zero(&queue->frames[queue->first], sizeof(queue->frames[0]));
		queue->first = (queue->first + 1U) % QMODEM_VOIP_MEDIA_QUEUE_FRAMES;
		queue->count--;
		queue->dropped++;
	}
	slot = (queue->first + queue->count) % QMODEM_VOIP_MEDIA_QUEUE_FRAMES;
	memcpy(queue->frames[slot].samples, samples, sizeof(queue->frames[slot].samples));
	queue->frames[slot].sequence = queue->next_sequence++;
	queue->frames[slot].timestamp_ms = timestamp_ms;
	queue->count++;
	(void)pthread_mutex_unlock(&queue->lock);
	return 0;
}

int qmodem_voip_media_queue_pop(struct qmodem_voip_media_queue *queue,
				struct qmodem_voip_media_frame *frame)
{
	if (!queue || !frame)
		return -1;
	if (!queue->lock_ready || pthread_mutex_lock(&queue->lock) != 0)
		return -1;
	if (!queue->count) {
		zero(frame, sizeof(*frame));
		frame->sequence = queue->next_sequence++;
		queue->underruns++;
		(void)pthread_mutex_unlock(&queue->lock);
		return 1;
	}
	*frame = queue->frames[queue->first];
	zero(&queue->frames[queue->first], sizeof(queue->frames[0]));
	queue->first = (queue->first + 1U) % QMODEM_VOIP_MEDIA_QUEUE_FRAMES;
	queue->count--;
	(void)pthread_mutex_unlock(&queue->lock);
	return 0;
}

void qmodem_voip_media_queue_clear(struct qmodem_voip_media_queue *queue)
{
	if (!queue || !queue->lock_ready || pthread_mutex_lock(&queue->lock) != 0)
		return;
	zero(queue->frames, sizeof(queue->frames));
	queue->first = 0;
	queue->count = 0;
	(void)pthread_mutex_unlock(&queue->lock);
}

unsigned qmodem_voip_media_queue_trim(struct qmodem_voip_media_queue *queue,
				      unsigned max_frames,
				      int count_dropped)
{
	unsigned trimmed = 0;
	if (!queue || !queue->lock_ready || pthread_mutex_lock(&queue->lock) != 0)
		return 0;
	while (queue->count > max_frames) {
		zero(&queue->frames[queue->first], sizeof(queue->frames[0]));
		queue->first = (queue->first + 1U) % QMODEM_VOIP_MEDIA_QUEUE_FRAMES;
		queue->count--;
		if (count_dropped)
			queue->dropped++;
		trimmed++;
	}
	(void)pthread_mutex_unlock(&queue->lock);
	return trimmed;
}

void qmodem_voip_media_queue_drift(struct qmodem_voip_media_queue *queue,
				   int observed_ppm)
{
	if (!queue)
		return;
	if (!queue->lock_ready || pthread_mutex_lock(&queue->lock) != 0)
		return;
	if (observed_ppm > 100)
		observed_ppm = 100;
	if (observed_ppm < -100)
		observed_ppm = -100;
	queue->drift_ppm = observed_ppm;
	(void)pthread_mutex_unlock(&queue->lock);
}

unsigned qmodem_voip_media_queue_count(struct qmodem_voip_media_queue *queue)
{
	unsigned count = 0;
	if (!queue)
		return 0;
	if (!queue->lock_ready || pthread_mutex_lock(&queue->lock) != 0)
		return 0;
	count = queue->count;
	(void)pthread_mutex_unlock(&queue->lock);
	return count;
}

/* 144-tap Kaiser-windowed sinc (fc = 3650 / 48000, beta = 6.5).
 * Each polyphase upsampler branch and the full downsampler are normalized
 * independently to unit DC gain (|sum - 1.0| < 1e-6). */
static const float fir6_up[6][24] = {
	{
		9.692397e-05f, -0.000118317301f, -0.000372766925f, 0.00206964044f, -0.00587492669f, 0.0127248745f,
		-0.0233494733f, 0.0380683914f, -0.0567900613f, 0.0795557424f, -0.108997628f, 0.167661875f,
		0.903681993f, 0.0103158383f, -0.0426299423f, 0.0465770066f, -0.0412068218f, 0.0321628228f,
		-0.0224914979f, 0.0140216071f, -0.00764694158f, 0.00351185678f, -0.00125529885f, 0.000285090122f
	},
	{
		0.000257064181f, -0.000655332406f, 0.000881859916f, -0.000271826109f, -0.00222869823f, 0.00798864756f,
		-0.0185434259f, 0.0354990885f, -0.0608147196f, 0.0984712169f, -0.162631616f, 0.350961745f,
		0.83517468f, -0.105333783f, 0.0211058203f, 0.0084187258f, -0.018909093f, 0.0201752f,
		-0.0169462375f, 0.0121208699f, -0.00747723272f, 0.00391317392f, -0.00165391841f, 0.000497754256f
	},
	{
		0.000422156969f, -0.00120350497f, 0.00225586072f, -0.00309056067f, 0.00271539669f, 0.000413057744f,
		-0.00836803298f, 0.0238014143f, -0.0505253337f, 0.0963286757f, -0.187777221f, 0.538911402f,
		0.707781911f, -0.171265244f, 0.0699066445f, -0.0262083299f, 0.00446783239f, 0.00549364043f,
		-0.00857469626f, 0.00792964641f, -0.0057398607f, 0.00339343469f, -0.00159444474f, 0.000526164949f
	},
	{
		0.000526164949f, -0.00159444474f, 0.00339343469f, -0.0057398607f, 0.00792964641f, -0.00857469626f,
		0.00549364043f, 0.00446783239f, -0.0262083299f, 0.0699066445f, -0.171265244f, 0.707781911f,
		0.538911402f, -0.187777221f, 0.0963286757f, -0.0505253337f, 0.0238014143f, -0.00836803298f,
		0.000413057744f, 0.00271539669f, -0.00309056067f, 0.00225586072f, -0.00120350497f, 0.000422156969f
	},
	{
		0.000497754256f, -0.00165391841f, 0.00391317392f, -0.00747723272f, 0.0121208699f, -0.0169462375f,
		0.0201752f, -0.018909093f, 0.0084187258f, 0.0211058203f, -0.105333783f, 0.83517468f,
		0.350961745f, -0.162631616f, 0.0984712169f, -0.0608147196f, 0.0354990885f, -0.0185434259f,
		0.00798864756f, -0.00222869823f, -0.000271826109f, 0.000881859916f, -0.000655332406f, 0.000257064181f
	},
	{
		0.000285090122f, -0.00125529885f, 0.00351185678f, -0.00764694158f, 0.0140216071f, -0.0224914979f,
		0.0321628228f, -0.0412068218f, 0.0465770066f, -0.0426299423f, 0.0103158383f, 0.903681993f,
		0.167661875f, -0.108997628f, 0.0795557424f, -0.0567900613f, 0.0380683914f, -0.0233494733f,
		0.0127248745f, -0.00587492669f, 0.00206964044f, -0.000372766925f, -0.000118317301f, 9.692397e-05f
	}
};

static const float fir6_down[144] = {
	1.61529479e-05f, 4.28445819e-05f, 7.03631522e-05f, 8.76987178e-05f, 8.29601049e-05f, 4.75119414e-05f,
	-1.97182708e-05f, -0.000109223482f, -0.000200594586f, -0.000265754614f, -0.00027565661f, -0.000209202903f,
	-6.21237923e-05f, 0.000146978549f, 0.000375996344f, 0.000565601862f, 0.000652204093f, 0.000585271511f,
	0.000344917731f, -4.53049324e-05f, -0.00051512022f, -0.000956693199f, -0.00124622148f, -0.00127440761f,
	-0.000979090924f, -0.000371454487f, 0.000452589651f, 0.00132167642f, 0.00202017114f, 0.00233678287f,
	0.00212067482f, 0.00133145845f, 6.8846537e-05f, -0.00142919028f, -0.0028244094f, -0.00374833983f,
	-0.00389132625f, -0.00309061073f, -0.00139474473f, 0.000915654353f, 0.00336257671f, 0.00536012277f,
	0.00634432025f, 0.0059165908f, 0.00396710867f, 0.00074467744f, -0.00315155624f, -0.00686735846f,
	-0.00946439616f, -0.010135917f, -0.00842132699f, -0.00436828192f, 0.00140313909f, 0.00776233105f,
	0.0132584311f, 0.0164120812f, 0.0160556138f, 0.0116517134f, 0.00351768197f, -0.00710452953f,
	-0.0181650929f, -0.0271056183f, -0.031297829f, -0.0285456926f, -0.0175558571f, 0.00171919481f,
	0.0279418323f, 0.0584943779f, 0.0898232386f, 0.117969781f, 0.139197573f, 0.150603905f,
	0.150603905f, 0.139197573f, 0.117969781f, 0.0898232386f, 0.0584943779f, 0.0279418323f,
	0.00171919481f, -0.0175558571f, -0.0285456926f, -0.031297829f, -0.0271056183f, -0.0181650929f,
	-0.00710452953f, 0.00351768197f, 0.0116517134f, 0.0160556138f, 0.0164120812f, 0.0132584311f,
	0.00776233105f, 0.00140313909f, -0.00436828192f, -0.00842132699f, -0.010135917f, -0.00946439616f,
	-0.00686735846f, -0.00315155624f, 0.00074467744f, 0.00396710867f, 0.0059165908f, 0.00634432025f,
	0.00536012277f, 0.00336257671f, 0.000915654353f, -0.00139474473f, -0.00309061073f, -0.00389132625f,
	-0.00374833983f, -0.0028244094f, -0.00142919028f, 6.8846537e-05f, 0.00133145845f, 0.00212067482f,
	0.00233678287f, 0.00202017114f, 0.00132167642f, 0.000452589651f, -0.000371454487f, -0.000979090924f,
	-0.00127440761f, -0.00124622148f, -0.000956693199f, -0.00051512022f, -4.53049324e-05f, 0.000344917731f,
	0.000585271511f, 0.000652204093f, 0.000565601862f, 0.000375996344f, 0.000146978549f, -6.21237923e-05f,
	-0.000209202903f, -0.00027565661f, -0.000265754614f, -0.000200594586f, -0.000109223482f, -1.97182708e-05f,
	4.75119414e-05f, 8.29601049e-05f, 8.76987178e-05f, 7.03631522e-05f, 4.28445819e-05f, 1.61529479e-05f
};

void qmodem_voip_resampler_reset(struct qmodem_voip_resampler *resampler)
{
	if (!resampler)
		return;
#ifndef QMODEM_VOIP_HOST_TEST
	if (resampler->handle)
		(void)soxr_clear(resampler->handle);
#endif
	resampler->host_last_sample = 0;
	resampler->host_seeded = 0;
	zero(resampler->fir_hist, sizeof(resampler->fir_hist));
	resampler->fir_pos = 0;
	resampler->dec_phase = 0;
}

void qmodem_voip_resampler_close(struct qmodem_voip_resampler *resampler)
{
	if (!resampler)
		return;
#ifndef QMODEM_VOIP_HOST_TEST
	if (resampler->handle)
		soxr_delete(resampler->handle);
#endif
	zero(resampler, sizeof(*resampler));
}

int qmodem_voip_resampler_process(struct qmodem_voip_resampler *resampler,
				  const int16_t *input, size_t input_samples,
				  unsigned input_rate, int16_t *output,
				  size_t output_capacity, unsigned output_rate,
				  size_t *output_samples)
{
	if (!resampler || !input || !output || !output_samples ||
	    !input_rate || !output_rate || !output_capacity)
		return -1;
	if (input_samples == 0) {
		*output_samples = 0;
		return 0;
	}
	if (input_rate == output_rate) {
		if (input_samples > output_capacity)
			return -1;
		memcpy(output, input, input_samples * sizeof(int16_t));
		*output_samples = input_samples;
		return 0;
	}
	if (input_rate == 8000U && output_rate == 48000U) {
		if (input_samples > output_capacity / 6U)
			return -1;
		if (resampler->input_rate != input_rate ||
		    resampler->output_rate != output_rate) {
			qmodem_voip_resampler_close(resampler);
			resampler->input_rate = input_rate;
			resampler->output_rate = output_rate;
		}
		for (size_t i = 0; i < input_samples; i++) {
			unsigned pos = resampler->fir_pos;
			resampler->fir_hist[pos] = input[i];
			for (unsigned p = 0; p < 6U; p++) {
				float acc = 0.0f;
				unsigned idx = pos;
				for (unsigned k = 0; k < 24U; k++) {
					acc += (float)resampler->fir_hist[idx] * fir6_up[p][k];
					idx = idx ? (idx - 1U) : 23U;
				}
				if (acc > 32767.0f)
					acc = 32767.0f;
				if (acc < -32768.0f)
					acc = -32768.0f;
				output[i * 6U + p] = (int16_t)(acc >= 0.0f ? acc + 0.5f : acc - 0.5f);
			}
			resampler->fir_pos = (pos + 1U) % 24U;
		}
		*output_samples = input_samples * 6U;
		return 0;
	}
	if (input_rate == 48000U && output_rate == 8000U) {
		int rate_changed = (resampler->input_rate != input_rate ||
				    resampler->output_rate != output_rate);
		size_t eff_phase = rate_changed ? 0U : resampler->dec_phase;
		size_t out_needed = (eff_phase + input_samples) / 6U;
		size_t out_idx = 0;
		if (out_needed > output_capacity)
			return -1;
		if (rate_changed) {
			qmodem_voip_resampler_close(resampler);
			resampler->input_rate = input_rate;
			resampler->output_rate = output_rate;
		}
		for (size_t i = 0; i < input_samples; i++) {
			unsigned pos = resampler->fir_pos;
			resampler->fir_hist[pos] = input[i];
			resampler->fir_pos = (pos + 1U) % 144U;
			resampler->dec_phase++;
			if (resampler->dec_phase == 6U) {
				float acc = 0.0f;
				unsigned idx = pos;
				resampler->dec_phase = 0U;
				for (unsigned k = 0; k < 144U; k++) {
					acc += (float)resampler->fir_hist[idx] * fir6_down[k];
					idx = idx ? (idx - 1U) : 143U;
				}
				if (acc > 32767.0f)
					acc = 32767.0f;
				if (acc < -32768.0f)
					acc = -32768.0f;
				output[out_idx++] = (int16_t)(acc >= 0.0f ? acc + 0.5f : acc - 0.5f);
			}
		}
		*output_samples = out_idx;
		return 0;
	}
#ifdef QMODEM_VOIP_HOST_TEST
	{
		size_t required = (input_samples * output_rate + input_rate / 2U) / input_rate;
		double prev;
		if (!required || required > output_capacity)
			return -1;
		if (resampler->input_rate != input_rate ||
		    resampler->output_rate != output_rate) {
			qmodem_voip_resampler_close(resampler);
			resampler->input_rate = input_rate;
			resampler->output_rate = output_rate;
		}
		prev = resampler->host_seeded ? (double)resampler->host_last_sample : (double)input[0];
		for (size_t i = 0; i < required; i++) {
			double pos = ((double)(i + 1U) * (double)input_rate) / (double)output_rate - 1.0;
			double value;
			if (pos < 0.0) {
				double t = pos + 1.0;
				value = prev + ((double)input[0] - prev) * t;
			} else {
				size_t idx = (size_t)pos;
				double t = pos - (double)idx;
				double a = (double)input[idx];
				double b = (double)input[idx + 1U < input_samples ? idx + 1U : input_samples - 1U];
				value = a + (b - a) * t;
			}
			if (value > 32767.0)
				value = 32767.0;
			if (value < -32768.0)
				value = -32768.0;
			output[i] = (int16_t)(value >= 0.0 ? value + 0.5 : value - 0.5);
		}
		resampler->host_last_sample = input[input_samples - 1U];
		resampler->host_seeded = 1;
		*output_samples = required;
		return 0;
	}
#else
	{
		size_t idone = 0;
		size_t odone = 0;
		soxr_error_t error = NULL;
		if (!resampler->handle || resampler->input_rate != input_rate ||
		    resampler->output_rate != output_rate) {
			soxr_io_spec_t io_spec = soxr_io_spec(SOXR_INT16_I, SOXR_INT16_I);
			soxr_quality_spec_t q_spec = soxr_quality_spec(SOXR_MQ | SOXR_MINIMUM_PHASE, 0);
			soxr_runtime_spec_t rt_spec = soxr_runtime_spec(1);
			io_spec.flags = SOXR_NO_DITHER;
			qmodem_voip_resampler_close(resampler);
			resampler->handle = soxr_create((double)input_rate, (double)output_rate,
				1U, &error, &io_spec, &q_spec, &rt_spec);
			if (error || !resampler->handle) {
				qmodem_voip_resampler_close(resampler);
				return -1;
			}
			resampler->input_rate = input_rate;
			resampler->output_rate = output_rate;
		}
		error = soxr_process(resampler->handle, input, input_samples, &idone,
			output, output_capacity, &odone);
		if (error || idone != input_samples)
			return -1;
		*output_samples = odone;
		return 0;
	}
#endif
}

int qmodem_voip_media_g711_encode(enum qmodem_voip_media_codec codec,
				  const int16_t *input, size_t samples, uint8_t *output)
{
	if (!input || !output || (codec != QMODEM_VOIP_MEDIA_PCMA && codec != QMODEM_VOIP_MEDIA_PCMU))
		return -1;
	for (size_t i = 0; i < samples; i++)
		output[i] = codec == QMODEM_VOIP_MEDIA_PCMA
			? qmodem_g711_alaw_encode(input[i]) : qmodem_g711_ulaw_encode(input[i]);
	return 0;
}

int qmodem_voip_media_g711_decode(enum qmodem_voip_media_codec codec,
				  const uint8_t *input, size_t samples, int16_t *output)
{
	if (!input || !output || (codec != QMODEM_VOIP_MEDIA_PCMA && codec != QMODEM_VOIP_MEDIA_PCMU))
		return -1;
	for (size_t i = 0; i < samples; i++)
		output[i] = codec == QMODEM_VOIP_MEDIA_PCMA
			? qmodem_g711_alaw_decode(input[i]) : qmodem_g711_ulaw_decode(input[i]);
	return 0;
}

int qmodem_voip_media_resample(const int16_t *input, size_t input_samples,
			       unsigned input_rate, int16_t *output,
			       size_t output_capacity, unsigned output_rate,
			       size_t *output_samples)
{
	size_t required;
	if (!input || !output || !output_samples || !input_rate || !output_rate)
		return -1;
	if (input_rate == output_rate) {
		if (input_samples > output_capacity)
			return -1;
		if (input_samples)
			memcpy(output, input, input_samples * sizeof(int16_t));
		*output_samples = input_samples;
		return 0;
	}
	required = (input_samples * output_rate + input_rate / 2U) / input_rate;
	if (!required || required > output_capacity)
		return -1;
#ifdef QMODEM_VOIP_HOST_TEST
	for (size_t i = 0; i < required; i++)
		output[i] = input[(i * input_rate) / output_rate];
#else
	{
		soxr_error_t error;
		soxr_io_spec_t io_spec = soxr_io_spec(SOXR_INT16_I, SOXR_INT16_I);
		size_t done = 0;
		error = soxr_oneshot(input_rate, output_rate, 1, input, input_samples, NULL,
			output, output_capacity, &done, &io_spec, NULL, NULL);
		if (error || done != required)
			return -1;
	}
#endif
	*output_samples = required;
	return 0;
}

void qmodem_voip_media_tone_analyse(const int16_t *samples, size_t count,
				    unsigned rate, struct qmodem_voip_media_tone *tone)
{
	double energy = 0.0;
	double crossings = 0.0;
	if (!tone)
		return;
	zero(tone, sizeof(*tone));
	if (!samples || count < 2 || !rate)
		return;
	for (size_t i = 0; i < count; i++) {
		double value = samples[i];
		energy += value * value;
		if (samples[i] == 32767 || samples[i] == -32768)
			tone->clipped++;
		if (i && ((samples[i - 1] < 0 && samples[i] >= 0) ||
			  (samples[i - 1] >= 0 && samples[i] < 0)))
			crossings += 0.5;
	}
	tone->rms = sqrt(energy / (double)count);
	tone->frequency_hz = crossings * rate / (double)count;
	tone->valid = tone->rms > 1000.0 && tone->rms < 30000.0 &&
		tone->frequency_hz >= 900.0 && tone->frequency_hz <= 1100.0 && !tone->clipped;
}

int qmodem_voip_media_attach(struct qmodem_voip_media_engine *engine,
			     enum qmodem_voip_media_attachment attachment,
			     uint64_t session_id)
{
	if (!engine || !atomic_load(&engine->ready) || !session_id || attachment == QMODEM_VOIP_MEDIA_ATTACH_NONE ||
		attachment > QMODEM_VOIP_MEDIA_ATTACH_SOCKET ||
		(engine->session_id && engine->session_id != session_id))
		return -1;
	engine->session_id = session_id;
	engine->attachment = attachment;
	return 0;
}

void qmodem_voip_media_detach(struct qmodem_voip_media_engine *engine)
{
	if (!engine)
		return;
	if (engine->ops && engine->ops->detach)
		engine->ops->detach(engine);
	else if (engine->backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL)
		qmodem_voip_serial_set_attached(engine, 0);
	qmodem_voip_media_queue_clear(&engine->modem_to_canonical);
	qmodem_voip_media_queue_clear(&engine->canonical_to_modem);
	qmodem_voip_resampler_reset(&engine->alsa_capture_resampler);
	qmodem_voip_resampler_reset(&engine->alsa_playback_resampler);
	engine->alsa_capture_used = engine->alsa_canonical_used = engine->alsa_playback_used = engine->alsa_playback_count = 0;
#ifndef QMODEM_VOIP_HOST_TEST
	if (!engine->ops &&
	    (engine->backend == QMODEM_VOIP_MEDIA_BACKEND_UAC ||
	     engine->backend == QMODEM_VOIP_MEDIA_BACKEND_ALSA_CARD)) {
		if (engine->capture_pcm) {
			snd_pcm_drop(engine->capture_pcm);
			snd_pcm_prepare(engine->capture_pcm);
		}
		if (engine->playback_pcm) {
			snd_pcm_drop(engine->playback_pcm);
			snd_pcm_prepare(engine->playback_pcm);
		}
	}
#endif
	zero(&engine->rtp, sizeof(engine->rtp));
	engine->attachment = QMODEM_VOIP_MEDIA_ATTACH_NONE;
	engine->session_id = 0;
}

void qmodem_voip_media_release(struct qmodem_voip_media_engine *engine)
{
	struct qmodem_voip_modem_profile profile;

	if (!engine)
		return;
	profile = engine->profile;
	if (engine->ops && engine->ops->close) {
		engine->ops->close(engine);
	} else {
#ifndef QMODEM_VOIP_HOST_TEST
		if ((engine->backend == QMODEM_VOIP_MEDIA_BACKEND_UAC ||
		     engine->backend == QMODEM_VOIP_MEDIA_BACKEND_ALSA_CARD) &&
		    engine->capture_pcm)
			snd_pcm_close(engine->capture_pcm);
		if ((engine->backend == QMODEM_VOIP_MEDIA_BACKEND_UAC ||
		     engine->backend == QMODEM_VOIP_MEDIA_BACKEND_ALSA_CARD) &&
		    engine->playback_pcm)
			snd_pcm_close(engine->playback_pcm);
#endif
		if (engine->backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL)
			qmodem_voip_serial_close(engine);
		if (engine->backend == QMODEM_VOIP_MEDIA_BACKEND_PCM_SOCKET)
			qmodem_voip_pcm_socket_close(engine);
	}
	if (engine->modem_to_canonical.lock_ready)
		(void)pthread_mutex_destroy(&engine->modem_to_canonical.lock);
	if (engine->canonical_to_modem.lock_ready)
		(void)pthread_mutex_destroy(&engine->canonical_to_modem.lock);
	qmodem_voip_resampler_close(&engine->alsa_capture_resampler);
	qmodem_voip_resampler_close(&engine->alsa_playback_resampler);
	zero(engine, sizeof(*engine));
	engine->profile = profile;
}

int qmodem_voip_media_rtp_receive(struct qmodem_voip_media_engine *engine,
				   const uint8_t *packet, size_t length,
				   uint32_t source_address, uint16_t source_port,
				   void (*dtmf)(unsigned digit, void *opaque), void *opaque)
{
	unsigned payload_type;
	unsigned offset;
	if (!engine || !packet || length < 12 || (packet[0] >> 6) != 2)
		return -1;
	offset = 12U + (packet[0] & 15U) * 4U;
	if (packet[0] & 0x10U) {
		if (length < offset + 4U)
			return -1;
		offset += 4U + ((unsigned)packet[offset + 2] << 8 | packet[offset + 3]);
	}
	if (offset > length)
		return -1;
	payload_type = packet[1] & 127U;
	engine->rtp.address = source_address;
	engine->rtp.port = source_port;
	engine->rtp.sequence = (uint16_t)((packet[2] << 8) | packet[3]);
	engine->rtp.timestamp = ((uint32_t)packet[4] << 24) | ((uint32_t)packet[5] << 16) |
		((uint32_t)packet[6] << 8) | packet[7];
	if (payload_type == 101U && length >= offset + 4U && dtmf)
		dtmf(packet[offset] & 15U, opaque);
	return payload_type == QMODEM_VOIP_MEDIA_PCMA || payload_type == QMODEM_VOIP_MEDIA_PCMU ||
		payload_type == 101U ? 0 : -1;
}
