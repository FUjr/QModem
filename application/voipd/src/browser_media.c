#define _POSIX_C_SOURCE 200809L

#include "browser_media.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <netinet/in.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

#ifndef QMODEM_VOIP_HOST_TEST
#include <libwebsockets.h>
#if defined(LWS_OPENSSL_SUPPORT)
#include <openssl/bio.h>
#include <openssl/err.h>
#include <openssl/pem.h>
#include <openssl/x509.h>
#endif
#define QMODEM_VOIP_BROWSER_SOCKET_PATH "/var/run/qmodem_voip/websocket.sock"
#endif

static void secure_zero(void *value, size_t length)
{
	volatile unsigned char *bytes = value;
	while (length--)
		*bytes++ = 0;
}

static int copy_string(char *destination, size_t size, const char *source)
{
	if (!destination || !size || !source || !source[0] || strlen(source) >= size)
		return -1;
	(void)snprintf(destination, size, "%s", source);
	return 0;
}

static int random_bytes(uint8_t *output, size_t length)
{
	int file;
	size_t done = 0;
	if (!output || !length)
		return -1;
	file = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
	if (file < 0)
		return -1;
	while (done < length) {
		ssize_t received = read(file, output + done, length - done);
		if (received < 0 && errno == EINTR)
			continue;
		if (received <= 0) {
			(void)close(file);
			secure_zero(output, length);
			return -1;
		}
		done += (size_t)received;
	}
	(void)close(file);
	return 0;
}

static int constant_time_equal(const uint8_t *left, const uint8_t *right, size_t length)
{
	uint8_t different = 0;
	while (length--)
		different |= *left++ ^ *right++;
	return different == 0;
}

static const char base64url[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

static int base64url_value(unsigned char value)
{
	const char *position = strchr(base64url, value);
	return position ? (int)(position - base64url) : -1;
}

static void encode_token(const uint8_t input[QMODEM_VOIP_BROWSER_TOKEN_BYTES], char output[23])
{
	unsigned accumulator = 0;
	unsigned bits = 0;
	size_t position = 0;
	for (size_t i = 0; i < QMODEM_VOIP_BROWSER_TOKEN_BYTES; i++) {
		accumulator = (accumulator << 8) | input[i];
		bits += 8;
		while (bits >= 6) {
			bits -= 6;
			output[position++] = base64url[(accumulator >> bits) & 63U];
		}
	}
	if (bits)
		output[position++] = base64url[(accumulator << (6U - bits)) & 63U];
	output[position] = '\0';
}

static int decode_token(const char *input, uint8_t output[QMODEM_VOIP_BROWSER_TOKEN_BYTES])
{
	unsigned accumulator = 0;
	unsigned bits = 0;
	size_t position = 0;
	if (!input || strlen(input) != QMODEM_VOIP_BROWSER_TOKEN_TEXT)
		return -1;
	for (size_t i = 0; input[i]; i++) {
		int value = base64url_value((unsigned char)input[i]);
		if (value < 0)
			return -1;
		accumulator = (accumulator << 6) | (unsigned)value;
		bits += 6;
		while (bits >= 8) {
			bits -= 8;
			if (position >= QMODEM_VOIP_BROWSER_TOKEN_BYTES)
				return -1;
			output[position++] = (uint8_t)(accumulator >> bits);
		}
	}
	return position == QMODEM_VOIP_BROWSER_TOKEN_BYTES && bits == 4U ? 0 : -1;
}

static void clear_slot(struct qmodem_voip_browser_token *slot)
{
	secure_zero(slot, sizeof(*slot));
}

static void expire_tokens(struct qmodem_voip_browser_tokens *tokens, uint64_t now)
{
	for (size_t i = 0; i < QMODEM_VOIP_BROWSER_TOKEN_SLOTS; i++)
		if (tokens->slots[i].active && now >= tokens->slots[i].expires_at)
			clear_slot(&tokens->slots[i]);
}

void qmodem_voip_browser_tokens_init(struct qmodem_voip_browser_tokens *tokens)
{
	if (tokens)
		secure_zero(tokens, sizeof(*tokens));
}

void qmodem_voip_browser_tokens_clear(struct qmodem_voip_browser_tokens *tokens)
{
	if (tokens)
		secure_zero(tokens, sizeof(*tokens));
}

int qmodem_voip_browser_token_issue(struct qmodem_voip_browser_tokens *tokens,
				    const char *session_id, uint64_t call_revision,
				    const char *origin, const char *peer_address,
				    uint64_t now, char token[23])
{
	struct qmodem_voip_browser_token *slot = NULL;
	if (!tokens || !token || !call_revision || copy_string((char[65]){ 0 }, 65, session_id) ||
	    copy_string((char[193]){ 0 }, 193, origin) || strncmp(origin, "https://", 8) != 0)
		return -1;
	expire_tokens(tokens, now);
	for (size_t i = 0; i < QMODEM_VOIP_BROWSER_TOKEN_SLOTS; i++)
		if (!tokens->slots[i].active) {
			slot = &tokens->slots[i];
			break;
		}
	if (!slot) {
		slot = &tokens->slots[0];
		for (size_t i = 1; i < QMODEM_VOIP_BROWSER_TOKEN_SLOTS; i++)
			if (tokens->slots[i].expires_at < slot->expires_at)
				slot = &tokens->slots[i];
		clear_slot(slot);
	}
	if (random_bytes(slot->secret, sizeof(slot->secret)) ||
	    copy_string(slot->session_id, sizeof(slot->session_id), session_id) ||
	    copy_string(slot->origin, sizeof(slot->origin), origin)) {
		clear_slot(slot);
		return -1;
	}
	slot->call_revision = call_revision;
	if (peer_address && copy_string(slot->peer_address, sizeof(slot->peer_address), peer_address)) {
		clear_slot(slot);
		return -1;
	}
	slot->expires_at = now + QMODEM_VOIP_BROWSER_TOKEN_TTL;
	slot->active = 1;
	encode_token(slot->secret, token);
	return 0;
}

int qmodem_voip_browser_token_consume(struct qmodem_voip_browser_tokens *tokens,
				      const char *token, const char *session_id,
				      uint64_t call_revision, const char *origin,
				      const char *peer_address, uint64_t now)
{
	uint8_t secret[QMODEM_VOIP_BROWSER_TOKEN_BYTES];
	int accepted = -1;
	if (!tokens || !session_id || !origin || decode_token(token, secret) != 0)
		return -1;
	expire_tokens(tokens, now);
	for (size_t i = 0; i < QMODEM_VOIP_BROWSER_TOKEN_SLOTS; i++) {
		struct qmodem_voip_browser_token *slot = &tokens->slots[i];
		if (!slot->active || !constant_time_equal(slot->secret, secret, sizeof(secret)))
			continue;
		/* Call revisions advance for state notifications.  The browser context
		 * is call-scoped and is cleared on idle, so a token issued earlier in
		 * the same setup/active transition may safely finish its handshake. */
		if (slot->call_revision <= call_revision && strcmp(slot->session_id, session_id) == 0 &&
		    strcmp(slot->origin, origin) == 0 && peer_address && peer_address[0] &&
		    ((!slot->peer_address[0] && copy_string(slot->peer_address,
			    sizeof(slot->peer_address), peer_address) == 0) ||
		     (slot->peer_address[0] && strcmp(slot->peer_address, peer_address) == 0)))
			accepted = 0;
		clear_slot(slot);
		break;
	}
	secure_zero(secret, sizeof(secret));
	return accepted;
}

static uint32_t read_le32(const uint8_t *value)
{
	return (uint32_t)value[0] | ((uint32_t)value[1] << 8) |
		((uint32_t)value[2] << 16) | ((uint32_t)value[3] << 24);
}

int qmodem_voip_browser_frame_parse(const uint8_t *data, size_t length,
				    struct qmodem_voip_browser_frame *frame)
{
	if (!data || !frame || length != QMODEM_VOIP_BROWSER_FRAME_SIZE ||
	    read_le32(data) != QMODEM_VOIP_BROWSER_MAGIC || data[4] != QMODEM_VOIP_BROWSER_VERSION ||
	    data[5] != QMODEM_VOIP_BROWSER_FORMAT_S16LE || data[6] != 1U || data[7] != 0U ||
	    read_le32(data + 8) != QMODEM_VOIP_BROWSER_RATE ||
	    read_le32(data + 20) != QMODEM_VOIP_BROWSER_FRAME_SAMPLES)
		return -1;
	frame->sequence = read_le32(data + 12);
	frame->timestamp_ms = read_le32(data + 16);
	for (size_t i = 0; i < QMODEM_VOIP_BROWSER_FRAME_SAMPLES; i++)
		frame->samples[i] = (int16_t)((uint16_t)data[24 + i * 2] |
			((uint16_t)data[25 + i * 2] << 8));
	return 0;
}

static int copy_optional_string(char *destination, size_t size, const char *source)
{
	if (!destination || !size)
		return -1;
	if (!source || !source[0]) {
		destination[0] = '\0';
		return 0;
	}
	if (strlen(source) >= size)
		return -1;
	(void)snprintf(destination, size, "%s", source);
	return 0;
}

static int is_line_start(const uint8_t *buf, const char *ptr)
{
	return (const uint8_t *)ptr == buf || ptr[-1] == '\n';
}

static void strip_cr_inplace(uint8_t *buffer, size_t *length)
{
	size_t read_pos = 0;
	size_t write_pos = 0;
	size_t total = *length;
	while (read_pos < total) {
		if (buffer[read_pos] != '\r')
			buffer[write_pos++] = buffer[read_pos];
		read_pos++;
	}
	if (write_pos < total)
		secure_zero(buffer + write_pos, total - write_pos);
	buffer[write_pos] = '\0';
	*length = write_pos;
}

static const char *find_pem_block(const char *buf, const char *start,
				  const char **label_out, size_t *label_len_out,
				  int *saw_header_out)
{
	const char *scan = start;
	while ((scan = strstr(scan, "-----BEGIN ")) != NULL) {
		const char *label_start;
		const char *line_end;
		const char *marker_end;
		if (!is_line_start((const uint8_t *)buf, scan)) {
			scan += 11;
			continue;
		}
		if (saw_header_out)
			*saw_header_out = 1;
		label_start = scan + 11;
		line_end = strchr(label_start, '\n');
		marker_end = strstr(label_start, "-----");
		if (!marker_end || (line_end && marker_end > line_end)) {
			if (!line_end)
				break;
			scan = line_end + 1;
			continue;
		}
		*label_out = label_start;
		*label_len_out = (size_t)(marker_end - label_start);
		return scan;
	}
	return NULL;
}

static const char *find_pem_end(const char *buf, const char *begin,
				const char *end_marker)
{
	const char *scan = strchr(begin, '\n');
	size_t marker_len = strlen(end_marker);
	if (!scan)
		return NULL;
	scan++;
	while ((scan = strstr(scan, end_marker)) != NULL) {
		if (is_line_start((const uint8_t *)buf, scan)) {
			const char *after = scan + marker_len;
			if (*after == '\0' || *after == '\n' || *after == '\r')
				return scan;
		}
		scan += marker_len;
	}
	return NULL;
}

int qmodem_voip_extract_tls_chain(const uint8_t *input, size_t total,
				  uint8_t *chain_out, size_t chain_capacity,
				  size_t *chain_length_out)
{
	const char *text;
	const char *scan;
	const char *label = NULL;
	size_t label_len = 0;
	int saw_header = 0;
	int cert_index = 0;
	size_t out_len = 0;

	if (!input || !chain_out || !chain_length_out || !chain_capacity)
		return -1;
	*chain_length_out = 0;
	chain_out[0] = '\0';
	if (total == 0 || memchr(input, '\0', total) != NULL)
		return 0;
	text = (const char *)input;
	scan = text;
	while ((scan = find_pem_block(text, scan, &label, &label_len, &saw_header)) != NULL) {
		const char *end;
		const char *end_marker = "-----END CERTIFICATE-----";
		size_t end_marker_len = strlen(end_marker);
		if (label_len != 11U || memcmp(label, "CERTIFICATE", 11U) != 0) {
			const char *nl = strchr(scan, '\n');
			if (!nl)
				break;
			scan = nl + 1;
			continue;
		}
		end = find_pem_end(text, scan, end_marker);
		if (!end) {
			secure_zero(chain_out, out_len);
			*chain_length_out = 0;
			return -1;
		}
		if (cert_index >= 1) {
			size_t block_len = (size_t)(end - scan) + end_marker_len;
			for (size_t i = 0; i < block_len; i++) {
				unsigned char ch = (unsigned char)scan[i];
				if (ch == '\r')
					continue;
				if (out_len + 2U > chain_capacity) {
					secure_zero(chain_out, out_len);
					*chain_length_out = 0;
					return -1;
				}
				chain_out[out_len++] = ch;
			}
			if (out_len + 2U > chain_capacity) {
				secure_zero(chain_out, out_len);
				*chain_length_out = 0;
				return -1;
			}
			chain_out[out_len++] = '\n';
		}
		cert_index++;
		scan = end + end_marker_len;
	}
	chain_out[out_len] = '\0';
	*chain_length_out = out_len;
	return 0;
}

int qmodem_voip_normalize_tls_buffer(uint8_t *output, size_t total,
				     size_t capacity, size_t *length_out,
				     int is_key)
{
	const char *text;
	const char *scan;
	const char *begin = NULL;
	const char *end = NULL;
	char end_marker[96];
	int saw_header = 0;

	if (!output || !length_out || total == 0 || total >= capacity)
		return -1;
	/* Binary DER buffers contain NUL bytes; pass through verbatim. */
	if (memchr(output, '\0', total) != NULL) {
		*length_out = total;
		return 0;
	}
	output[total] = '\0';
	text = (const char *)output;
	scan = text;
	while (1) {
		const char *label_start = NULL;
		size_t label_len = 0;
		scan = find_pem_block(text, scan, &label_start, &label_len, &saw_header);
		if (!scan)
			break;
		if (!is_key) {
			if (label_len == 11U && !memcmp(label_start, "CERTIFICATE", 11U)) {
				begin = scan;
				break;
			}
		} else if (label_len >= 11U &&
			   !memcmp(label_start + label_len - 11U, "PRIVATE KEY", 11U) &&
			   !(label_len == 21U && !memcmp(label_start, "ENCRYPTED PRIVATE KEY", 21U)) &&
			   label_len + 16U < sizeof(end_marker)) {
			begin = scan;
			(void)snprintf(end_marker, sizeof(end_marker),
				       "-----END %.*s-----", (int)label_len, label_start);
			break;
		}
		scan = label_start + label_len + 5;
	}
	if (!saw_header) {
		*length_out = total;
		return 0;
	}
	if (!begin) {
		secure_zero(output, total);
		return -1;
	}
	if (!is_key)
		(void)snprintf(end_marker, sizeof(end_marker), "-----END CERTIFICATE-----");
	end = find_pem_end(text, begin, end_marker);
	if (!end) {
		secure_zero(output, total);
		return -1;
	}
	{
		size_t block_len = (size_t)(end - begin) + strlen(end_marker);
		if (block_len + 2U > capacity) {
			secure_zero(output, total);
			return -1;
		}
		if (begin != text)
			memmove(output, begin, block_len);
		output[block_len++] = '\n';
		if (block_len < total)
			secure_zero(output + block_len, total - block_len);
		output[block_len] = '\0';
		strip_cr_inplace(output, &block_len);
		*length_out = block_len;
	}
	return 0;
}

#ifndef QMODEM_VOIP_HOST_TEST
static void clear_tls_cache(struct qmodem_voip_browser_media *browser)
{
	secure_zero(browser->certificate_data, sizeof(browser->certificate_data));
	secure_zero(browser->chain_data, sizeof(browser->chain_data));
	secure_zero(browser->key_data, sizeof(browser->key_data));
	browser->certificate_length = 0;
	browser->chain_length = 0;
	browser->key_length = 0;
}

static int load_tls_file(const char *path, uint8_t *output, size_t capacity,
			 size_t *length_out, uint8_t *chain_out,
			 size_t chain_capacity, size_t *chain_length_out,
			 int is_key)
{
	int fd;
	size_t total = 0;
	if (!path || !path[0] || !output || capacity < 3U || !length_out)
		return -1;
	fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return -1;
	while (total < capacity - 2U) {
		ssize_t got = read(fd, output + total, capacity - 2U - total);
		if (got < 0 && errno == EINTR)
			continue;
		if (got < 0) {
			(void)close(fd);
			secure_zero(output, total);
			return -1;
		}
		if (got == 0)
			break;
		total += (size_t)got;
	}
	{
		uint8_t extra;
		ssize_t tail = read(fd, &extra, 1);
		(void)close(fd);
		if (tail > 0 || total == 0) {
			secure_zero(output, total);
			return -1;
		}
	}
	output[total] = '\0';
	if (!is_key && chain_out && chain_length_out &&
	    qmodem_voip_extract_tls_chain(output, total, chain_out,
					  chain_capacity, chain_length_out) != 0) {
		secure_zero(output, total);
		return -1;
	}
	return qmodem_voip_normalize_tls_buffer(output, total, capacity, length_out, is_key);
}

static int probe_ipv4_bindable(const char *address, unsigned port)
{
	struct sockaddr_in sin;
	int fd;
	int reuse = 1;
	memset(&sin, 0, sizeof(sin));
	sin.sin_family = AF_INET;
	sin.sin_port = htons((uint16_t)port);
	if (inet_pton(AF_INET, address, &sin.sin_addr) != 1)
		return -1;
	fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (fd < 0)
		return -1;
	(void)setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
	if (bind(fd, (struct sockaddr *)&sin, sizeof(sin)) != 0) {
		int err = errno;
		(void)close(fd);
		errno = err;
		return -1;
	}
	(void)close(fd);
	return 0;
}
#endif

int qmodem_voip_browser_configure(struct qmodem_voip_browser_media *browser,
				  struct qmodem_voip_media_engine *engine,
				  const char *address, const char *certificate, const char *key)
{
	struct in_addr parsed;
	if (!browser || !engine || !address || inet_pton(AF_INET, address, &parsed) != 1 ||
	    parsed.s_addr == INADDR_ANY || (ntohl(parsed.s_addr) >> 24) == 127U ||
	    copy_string(browser->address, sizeof(browser->address), address) ||
	    copy_optional_string(browser->certificate, sizeof(browser->certificate), certificate) ||
	    copy_optional_string(browser->key, sizeof(browser->key), key))
		return -1;
	if (!browser->media_port)
		browser->media_port = 9443U;
	strcpy(browser->socket_path, "/var/run/qmodem_voip/websocket.sock");
	browser->engine = engine;
	qmodem_voip_browser_tokens_init(&browser->tokens);
	return 0;
}

#ifndef QMODEM_VOIP_HOST_TEST
struct qmodem_voip_browser_downlink_filter {
	float dc_x1;
	float dc_y1;
	float env;
	float gain;
};

struct qmodem_voip_browser_connection {
	uint8_t uplink[QMODEM_VOIP_BROWSER_FRAME_SIZE];
	size_t uplink_length;
	uint8_t downlink[LWS_PRE + QMODEM_VOIP_BROWSER_FRAME_SIZE];
	/* A canonical frame is 20 ms at 8 kHz, while the browser wire format is
	 * deliberately 10 ms at 48 kHz. Keep residual PCM for streaming resampling. */
	int16_t downlink_pcm[QMODEM_VOIP_BROWSER_SAMPLES * 2U];
	struct qmodem_voip_browser_downlink_filter downlink_filter;
	struct qmodem_voip_resampler downlink_resampler;
	unsigned downlink_offset;
	unsigned downlink_samples;
	uint32_t downlink_sequence;
	uint32_t downlink_timestamp_ms;
	int downlink_seq_seeded;
};

/* Calibrated against RM520F-GL live 8 kHz downlink capture (QSIDET=0, QAUDMOD=2):
 * DC-blocking HPF (fc ~60 Hz, R=0.954) attenuates DC/50 Hz hum while keeping
 * 300-3400 Hz flat; gentle downward expander below -60 dBFS (32.77 LSB RMS,
 * ratio 2.5:1, capped at -16 dB attenuation, 8 ms attack / 120 ms release)
 * suppresses residual 50/150/200 Hz mains hum without clipping speech tails. */
static void downlink_filter_reset(struct qmodem_voip_browser_downlink_filter *filter)
{
	filter->dc_x1 = 0.0f;
	filter->dc_y1 = 0.0f;
	filter->env = 0.0f;
	filter->gain = 0.15848932f; /* 10^(-16/20) */
}

static void downlink_filter_process(struct qmodem_voip_browser_downlink_filter *filter,
				    int16_t *samples, size_t count)
{
	const float dc_r = 0.954f;
	const float thresh = 32.77f; /* -60 dBFS RMS */
	const float min_gain = 0.15848932f; /* -16 dB cap */
	const float attack_a = 0.01550384f; /* 1 - exp(-1 / (0.008 * 8000)) */
	const float release_a = 0.00104112f; /* 1 - exp(-1 / (0.120 * 8000)) */
	for (size_t i = 0; i < count; i++) {
		float x = (float)samples[i];
		float y = x - filter->dc_x1 + dc_r * filter->dc_y1;
		float p;
		float level;
		float target_gain;
		float ga;
		float out;
		if (y > -1e-12f && y < 1e-12f)
			y = 0.0f;
		filter->dc_x1 = x;
		filter->dc_y1 = y;
		p = y * y;
		filter->env += ((p > filter->env) ? attack_a : release_a) * (p - filter->env);
		if (filter->env < 1e-12f)
			filter->env = 0.0f;
		level = sqrtf(filter->env);
		if (level >= thresh) {
			target_gain = 1.0f;
		} else if (level <= 0.0f) {
			target_gain = min_gain;
		} else {
			/* 2.5:1 downward expansion => attenuation slope = (2.5 - 1) = 1.5 */
			target_gain = powf(level / thresh, 1.5f);
			if (target_gain < min_gain)
				target_gain = min_gain;
		}
		ga = (target_gain > filter->gain) ? attack_a : release_a;
		filter->gain += ga * (target_gain - filter->gain);
		out = y * filter->gain;
		if (out > 32767.0f)
			out = 32767.0f;
		if (out < -32768.0f)
			out = -32768.0f;
		samples[i] = (int16_t)(out >= 0.0f ? out + 0.5f : out - 0.5f);
	}
}

static int query_value(const char *query, const char *key, char *value, size_t size)
{
	const char *position;
	size_t key_length = strlen(key);
	if (!query || !key || !value || !size)
		return -1;
	position = query;
	while (position && *position) {
		const char *next = strchr(position, '&');
		size_t length = next ? (size_t)(next - position) : strlen(position);
		if (length > key_length + 1U && strncmp(position, key, key_length) == 0 &&
		    position[key_length] == '=' && length - key_length - 1U < size) {
			memcpy(value, position + key_length + 1U, length - key_length - 1U);
			value[length - key_length - 1U] = '\0';
			return 0;
		}
		position = next ? next + 1 : NULL;
	}
	return -1;
}

static int protocol_token(const char *protocols, char token[23])
{
	static const char prefix[] = "qmodem-voip-token.";
	const char *position = protocols;
	if (!protocols || !token)
		return -1;
	while (*position) {
		const char *end = strchr(position, ',');
		size_t length = end ? (size_t)(end - position) : strlen(position);
		while (length && (*position == ' ' || *position == '\t')) {
			position++;
			length--;
		}
		while (length && (position[length - 1U] == ' ' || position[length - 1U] == '\t'))
			length--;
		if (length == sizeof(prefix) - 1U + QMODEM_VOIP_BROWSER_TOKEN_TEXT &&
		    !strncmp(position, prefix, sizeof(prefix) - 1U)) {
			memcpy(token, position + sizeof(prefix) - 1U, QMODEM_VOIP_BROWSER_TOKEN_TEXT);
			token[QMODEM_VOIP_BROWSER_TOKEN_TEXT] = '\0';
			return 0;
		}
		position = end ? end + 1 : position + length;
	}
	return -1;
}

static void write_le32(uint8_t *value, uint32_t number)
{
	value[0] = (uint8_t)number;
	value[1] = (uint8_t)(number >> 8);
	value[2] = (uint8_t)(number >> 16);
	value[3] = (uint8_t)(number >> 24);
}

static int browser_http_callback(struct lws *wsi, enum lws_callback_reasons reason,
				 void *user, void *input, size_t length)
{
	static const char page[] =
		"<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\">"
		"<title>QModem VoIP Media</title></head>"
		"<body style=\"font-family:sans-serif;max-width:34rem;margin:3rem auto;padding:0 1rem\">"
		"<h1>QModem VoIP Media TLS Ready</h1>"
		"<p>This certificate is now trusted by your browser for WebSocket voice audio. "
		"You may close this tab and return to LuCI.</p>"
		"</body></html>\n";
	(void)input;
	(void)length;
	if (reason == LWS_CALLBACK_WSI_DESTROY) {
		struct qmodem_voip_browser_media *browser =
			lws_context_user(lws_get_context(wsi));
		if (browser) {
			if (browser->pending_client == wsi)
				browser->pending_client = NULL;
			if (browser->client == wsi) {
				browser->client = NULL;
				browser->attached = 0;
				if (browser->engine)
					browser->engine->browser_media_ready = 0;
			}
		}
		return 0;
	}
#if defined(LWS_OPENSSL_SUPPORT)
	if (reason == LWS_CALLBACK_OPENSSL_LOAD_EXTRA_SERVER_VERIFY_CERTS) {
		struct qmodem_voip_browser_media *browser =
			lws_context_user(lws_get_context(wsi));
		SSL_CTX *ssl_ctx = (SSL_CTX *)user;
		if (browser && ssl_ctx && browser->chain_length > 0) {
			BIO *bio = BIO_new_mem_buf(browser->chain_data,
						   (int)browser->chain_length);
			if (!bio)
				return -1;
			ERR_clear_error();
			for (;;) {
				X509 *cert = PEM_read_bio_X509(bio, NULL, NULL, NULL);
				if (!cert) {
					unsigned long err = ERR_peek_last_error();
					if (ERR_GET_REASON(err) == PEM_R_NO_START_LINE) {
						ERR_clear_error();
						break;
					}
					BIO_free(bio);
					syslog(LOG_ERR, "browser media TLS chain parse failed");
					return -1;
				}
				if (SSL_CTX_add_extra_chain_cert(ssl_ctx, cert) != 1) {
					X509_free(cert);
					BIO_free(bio);
					syslog(LOG_ERR, "browser media TLS chain install failed");
					return -1;
				}
			}
			BIO_free(bio);
		}
		return 0;
	}
#else
	(void)user;
#endif
	if (reason == LWS_CALLBACK_HTTP) {
		unsigned char buf[LWS_PRE + 1024];
		unsigned char body[LWS_PRE + sizeof(page)];
		unsigned char *p = buf + LWS_PRE;
		unsigned char *end = buf + sizeof(buf) - 1;
		size_t page_len = sizeof(page) - 1U;
		if (lws_add_http_common_headers(wsi, HTTP_STATUS_OK,
				"text/html; charset=utf-8",
				(lws_filepos_t)page_len, &p, end))
			return -1;
		if (lws_finalize_write_http_header(wsi, buf + LWS_PRE, &p, end))
			return -1;
		memcpy(body + LWS_PRE, page, page_len);
		if (lws_write(wsi, body + LWS_PRE, page_len, LWS_WRITE_HTTP_FINAL) < 0)
			return -1;
		if (lws_http_transaction_completed(wsi))
			return -1;
		return 0;
	}
	return 0;
}

static int browser_callback(struct lws *wsi, enum lws_callback_reasons reason,
			    void *user, void *input, size_t length)
{
	struct qmodem_voip_browser_media *browser = lws_context_user(lws_get_context(wsi));
	struct qmodem_voip_browser_connection *connection = user;
	if (!browser)
		return -1;
	if (reason == LWS_CALLBACK_FILTER_PROTOCOL_CONNECTION) {
		char uri[512] = { 0 };
		char query[512] = { 0 };
		char origin[193] = { 0 };
		char protocols[128] = { 0 };
		char token[23] = { 0 };
		char requested_session[65] = { 0 };
		char peer_address[64] = { 0 };
		if (browser->client || browser->pending_client) {
			syslog(LOG_WARNING, "browser websocket rejected: client already attached");
			return -1;
		}
		if (lws_hdr_copy(wsi, origin, sizeof(origin), WSI_TOKEN_ORIGIN) <= 0) {
			syslog(LOG_WARNING, "browser websocket rejected: missing origin");
			return -1;
		}
		if ((lws_hdr_copy(wsi, uri, sizeof(uri), WSI_TOKEN_GET_URI) <= 0 &&
		     lws_hdr_copy(wsi, uri, sizeof(uri), WSI_TOKEN_HTTP_COLON_PATH) <= 0 &&
		     lws_hdr_copy(wsi, uri, sizeof(uri), WSI_TOKEN_CONNECT) <= 0) ||
		    strcmp(uri, "/qmodem-voip/media") != 0) {
			syslog(LOG_WARNING, "browser websocket rejected: invalid uri");
			return -1;
		}
		if (lws_hdr_copy(wsi, query, sizeof(query), WSI_TOKEN_HTTP_URI_ARGS) <= 0 ||
		    query_value(query, "session_id", requested_session, sizeof(requested_session))) {
			syslog(LOG_WARNING, "browser websocket rejected: invalid query");
			return -1;
		}
		if (lws_hdr_copy(wsi, protocols, sizeof(protocols), WSI_TOKEN_PROTOCOL) <= 0 ||
		    protocol_token(protocols, token)) {
			syslog(LOG_WARNING, "browser websocket rejected: missing token protocol");
			return -1;
		}
		/* Direct TLS terminates on this listener. Use the peer IP when
		 * available and fall back to a stable local label otherwise. */
		if (!lws_get_peer_simple(wsi, peer_address, sizeof(peer_address)) &&
		    copy_string(peer_address, sizeof(peer_address), "direct-tls"))
			return -1;
		if (qmodem_voip_browser_token_consume(&browser->tokens, token, requested_session,
			browser->call_revision, origin, peer_address, (uint64_t)time(NULL)) != 0) {
			syslog(LOG_WARNING, "browser websocket rejected: token validation failed at revision %llu",
				(unsigned long long)browser->call_revision);
			return -1;
		}
		syslog(LOG_INFO, "browser websocket authenticated at revision %llu",
			(unsigned long long)browser->call_revision);
		(void)copy_string(browser->origin, sizeof(browser->origin), origin);
		browser->pending_client = wsi;
		return 0;
	}
	if (reason == LWS_CALLBACK_ESTABLISHED) {
		if (browser->client || browser->pending_client != wsi ||
		    qmodem_voip_browser_media_attach(browser,
			browser->call_revision) != 0) {
			if (browser->pending_client == wsi)
				browser->pending_client = NULL;
			syslog(LOG_WARNING, "browser websocket attach failed at revision %llu",
				(unsigned long long)browser->call_revision);
			return -1;
		}
		browser->pending_client = NULL;
		browser->client = wsi;
		browser->expected_sequence = 0;
		browser->last_timestamp_ms = 0;
		browser->sequence_seen = 0;
		browser->uplink_count = 0;
		browser->downlink_pending = 0;
		qmodem_voip_resampler_reset(&browser->uplink_resampler);
		secure_zero(browser->uplink, sizeof(browser->uplink));
		if (connection) {
			downlink_filter_reset(&connection->downlink_filter);
			qmodem_voip_resampler_reset(&connection->downlink_resampler);
			connection->downlink_offset = 0;
			connection->downlink_samples = 0;
			connection->downlink_seq_seeded = 0;
		}
		if (browser->engine)
			(void)qmodem_voip_media_queue_trim(
				&browser->engine->modem_to_canonical, 2U, 0);
		syslog(LOG_INFO, "browser websocket established at revision %llu",
			(unsigned long long)browser->call_revision);
		return 0;
	}
	if (reason == LWS_CALLBACK_RECEIVE) {
		int binary = lws_frame_is_binary(wsi);
		int final = lws_is_final_fragment(wsi);
		int remaining = lws_remaining_packet_payload(wsi);
		int first = lws_is_first_fragment(wsi);
		int parsed;

		if ((first && connection->uplink_length != 0) ||
		    (connection->uplink_length == 0 && !binary) ||
		    length > sizeof(connection->uplink) - connection->uplink_length) {
			syslog(LOG_WARNING,
				"browser websocket receive rejected: length=%zu buffered=%zu binary=%d first=%d final=%d remaining=%d revision=%llu",
				length, connection->uplink_length, binary, first, final, remaining,
				(unsigned long long)browser->call_revision);
			return -1;
		}
		memcpy(connection->uplink + connection->uplink_length, input, length);
		connection->uplink_length += length;
		if (!final || remaining != 0)
			return 0;
		parsed = qmodem_voip_browser_media_receive(browser, connection->uplink,
			connection->uplink_length);
		if (parsed != 0) {
			syslog(LOG_WARNING,
				"browser websocket frame rejected: length=%zu parsed=%d revision=%llu",
				connection->uplink_length, parsed,
				(unsigned long long)browser->call_revision);
			return -1;
		}
		secure_zero(connection->uplink, sizeof(connection->uplink));
		connection->uplink_length = 0;
		return 0;
	}
	if (reason == LWS_CALLBACK_SERVER_WRITEABLE) {
		struct qmodem_voip_media_frame frame;
		size_t sample_count = 0;
		int written;
		if (connection->downlink_offset > 0) {
			if (connection->downlink_samples > 0)
				memmove(connection->downlink_pcm,
					connection->downlink_pcm + connection->downlink_offset,
					connection->downlink_samples * sizeof(int16_t));
			connection->downlink_offset = 0;
		}
		while (connection->downlink_samples < QMODEM_VOIP_BROWSER_FRAME_SAMPLES) {
			if (browser->engine &&
			    qmodem_voip_media_queue_count(&browser->engine->modem_to_canonical) > 10U)
				(void)qmodem_voip_media_queue_trim(
					&browser->engine->modem_to_canonical, 4U, 1);
			if (qmodem_voip_media_queue_pop(&browser->engine->modem_to_canonical, &frame) != 0) {
				browser->downlink_empty++;
				browser->downlink_pending = 0;
				return 0;
			}
			downlink_filter_process(&connection->downlink_filter,
				frame.samples, QMODEM_VOIP_MEDIA_SAMPLES);
			if (qmodem_voip_resampler_process(&connection->downlink_resampler,
				frame.samples, QMODEM_VOIP_MEDIA_SAMPLES,
				QMODEM_VOIP_MEDIA_RATE,
				connection->downlink_pcm + connection->downlink_samples,
				(sizeof(connection->downlink_pcm) / sizeof(connection->downlink_pcm[0])) -
					connection->downlink_samples,
				QMODEM_VOIP_BROWSER_RATE, &sample_count) != 0) {
				browser->downlink_pending = 0;
				return 0;
			}
			if (!connection->downlink_seq_seeded) {
				connection->downlink_sequence = (uint32_t)(frame.sequence * 2ULL);
				connection->downlink_timestamp_ms = (uint32_t)frame.timestamp_ms;
				connection->downlink_seq_seeded = 1;
			}
			connection->downlink_samples += (unsigned)sample_count;
		}
		memset(connection->downlink, 0, sizeof(connection->downlink));
		write_le32(connection->downlink + LWS_PRE, QMODEM_VOIP_BROWSER_MAGIC);
		connection->downlink[LWS_PRE + 4] = QMODEM_VOIP_BROWSER_VERSION;
		connection->downlink[LWS_PRE + 5] = QMODEM_VOIP_BROWSER_FORMAT_S16LE;
		connection->downlink[LWS_PRE + 6] = 1;
		write_le32(connection->downlink + LWS_PRE + 8, QMODEM_VOIP_BROWSER_RATE);
		write_le32(connection->downlink + LWS_PRE + 12, connection->downlink_sequence);
		write_le32(connection->downlink + LWS_PRE + 16, connection->downlink_timestamp_ms);
		write_le32(connection->downlink + LWS_PRE + 20, QMODEM_VOIP_BROWSER_FRAME_SAMPLES);
		for (size_t i = 0; i < QMODEM_VOIP_BROWSER_FRAME_SAMPLES; i++) {
			int16_t sample = connection->downlink_pcm[connection->downlink_offset + i];
			connection->downlink[LWS_PRE + 24 + i * 2] = (uint8_t)sample;
			connection->downlink[LWS_PRE + 25 + i * 2] = (uint8_t)((uint16_t)sample >> 8);
		}
		errno = 0;
		written = lws_write(wsi, connection->downlink + LWS_PRE,
			QMODEM_VOIP_BROWSER_FRAME_SIZE, LWS_WRITE_BINARY);
		if (written != QMODEM_VOIP_BROWSER_FRAME_SIZE) {
			browser->downlink_write_errors++;
			browser->downlink_pending = 0;
			syslog(LOG_WARNING,
				"browser websocket write failed: written=%d expected=%u errno=%d revision=%llu",
				written, QMODEM_VOIP_BROWSER_FRAME_SIZE, errno,
				(unsigned long long)browser->call_revision);
			return -1;
		}
		browser->downlink_frames++;
		secure_zero(connection->downlink, sizeof(connection->downlink));
		connection->downlink_offset += QMODEM_VOIP_BROWSER_FRAME_SAMPLES;
		connection->downlink_samples -= QMODEM_VOIP_BROWSER_FRAME_SAMPLES;
		connection->downlink_sequence++;
		connection->downlink_timestamp_ms += 10U;
		browser->downlink_pending =
			connection->downlink_samples >= QMODEM_VOIP_BROWSER_FRAME_SAMPLES ? 1 : 0;
		if (!connection->downlink_samples) {
			connection->downlink_offset = 0;
			secure_zero(connection->downlink_pcm, sizeof(connection->downlink_pcm));
		}
		return 0;
	}
	if (reason == LWS_CALLBACK_CLOSED || reason == LWS_CALLBACK_WSI_DESTROY) {
		if (browser->pending_client == wsi)
			browser->pending_client = NULL;
		if (browser->client == wsi) {
			syslog(LOG_INFO, "browser websocket closed at revision %llu",
				(unsigned long long)browser->call_revision);
			browser->client = NULL;
			browser->attached = 0;
			browser->expected_sequence = 0;
			browser->last_timestamp_ms = 0;
			browser->sequence_seen = 0;
			browser->uplink_count = 0;
			browser->downlink_pending = 0;
			qmodem_voip_resampler_reset(&browser->uplink_resampler);
			secure_zero(browser->uplink, sizeof(browser->uplink));
			if (browser->engine)
				browser->engine->browser_media_ready = 0;
		}
		if (connection) {
			qmodem_voip_resampler_close(&connection->downlink_resampler);
			secure_zero(connection, sizeof(*connection));
		}
	}
	return 0;
}

static const struct lws_protocols browser_protocols[] = {
	{ "http", browser_http_callback, 0, 0, 0, NULL, 0 },
	{ "qmodem-voip", browser_callback, sizeof(struct qmodem_voip_browser_connection),
		QMODEM_VOIP_BROWSER_FRAME_SIZE, 0, NULL, 0 },
	LWS_PROTOCOL_LIST_TERM
};
#endif

int qmodem_voip_browser_media_start(struct qmodem_voip_browser_media *browser)
{
	if (!browser || !browser->engine || !atomic_load(&browser->engine->ready) || browser->ready)
		return -1;
#ifdef QMODEM_VOIP_HOST_TEST
	return -1;
#else
	{
		struct lws_context_creation_info info;
		clear_tls_cache(browser);
		if (load_tls_file(browser->certificate, browser->certificate_data,
				  sizeof(browser->certificate_data),
				  &browser->certificate_length,
				  browser->chain_data, sizeof(browser->chain_data),
				  &browser->chain_length, 0) != 0) {
			clear_tls_cache(browser);
			syslog(LOG_ERR, "browser media TLS certificate unavailable: %s",
			       browser->certificate[0] ? browser->certificate : "(unset)");
			return -1;
		}
		if (load_tls_file(browser->key, browser->key_data,
				  sizeof(browser->key_data),
				  &browser->key_length, NULL, 0, NULL, 1) != 0) {
			clear_tls_cache(browser);
			syslog(LOG_ERR, "browser media TLS private key unavailable: %s",
			       browser->key[0] ? browser->key : "(unset)");
			return -1;
		}
		if (probe_ipv4_bindable(browser->address,
					browser->media_port ? browser->media_port : 9443U) != 0) {
			clear_tls_cache(browser);
			syslog(LOG_ERR, "browser media listener %s:%u unavailable: %s",
			       browser->address,
			       browser->media_port ? browser->media_port : 9443U,
			       strerror(errno));
			return -1;
		}
		memset(&info, 0, sizeof(info));
		/* Serve WSS directly using the router's TLS cert/key in memory so
		 * browser audio does not depend on a non-standard uhttpd proxy patch.
		 * Pin ALPN to http/1.1 to avoid RFC 8441 H2 extended CONNECT upgrades. */
		info.options = LWS_SERVER_OPTION_DO_SSL_GLOBAL_INIT;
		info.alpn = "http/1.1";
		info.port = (int)(browser->media_port ? browser->media_port : 9443U);
		info.iface = browser->address;
		info.ssl_cert_filepath = NULL;
		info.ssl_private_key_filepath = NULL;
		info.server_ssl_cert_mem = browser->certificate_data;
		info.server_ssl_cert_mem_len = (unsigned int)browser->certificate_length;
		info.server_ssl_private_key_mem = browser->key_data;
		info.server_ssl_private_key_mem_len = (unsigned int)browser->key_length;
		info.protocols = browser_protocols;
		info.user = browser;
		browser->context = lws_create_context(&info);
	}
	if (!browser->context) {
		clear_tls_cache(browser);
		return -1;
	}
	browser->call_revision = 0;
	browser->ready = 1;
	return 0;
#endif
}

void qmodem_voip_browser_media_reset_call(struct qmodem_voip_browser_media *browser)
{
	if (!browser)
		return;
#ifndef QMODEM_VOIP_HOST_TEST
	if (browser->client) {
		lws_wsi_close(browser->client, LWS_TO_KILL_ASYNC);
		if (browser->context)
			(void)lws_service_tsi(browser->context, -1, 0);
	}
	if (browser->pending_client) {
		lws_wsi_close(browser->pending_client, LWS_TO_KILL_ASYNC);
		if (browser->context)
			(void)lws_service_tsi(browser->context, -1, 0);
	}
#else
	browser->client = NULL;
	browser->pending_client = NULL;
#endif
	browser->client = NULL;
	browser->pending_client = NULL;
	browser->attached = 0;
	browser->call_revision = 0;
	browser->expected_sequence = 0;
	browser->last_timestamp_ms = 0;
	browser->sequence_seen = 0;
	browser->uplink_count = 0;
	browser->downlink_pending = 0;
	browser->uplink_gated = 0;
	qmodem_voip_resampler_reset(&browser->uplink_resampler);
	secure_zero(browser->uplink, sizeof(browser->uplink));
	qmodem_voip_browser_tokens_clear(&browser->tokens);
	if (browser->engine) {
		if (browser->engine->attachment == QMODEM_VOIP_MEDIA_ATTACH_BROWSER)
			qmodem_voip_media_detach(browser->engine);
		qmodem_voip_media_queue_clear(&browser->engine->modem_to_canonical);
		qmodem_voip_media_queue_clear(&browser->engine->canonical_to_modem);
		browser->engine->browser_media_ready = 0;
	}
}

void qmodem_voip_browser_media_stop(struct qmodem_voip_browser_media *browser)
{
	if (!browser)
		return;
	qmodem_voip_browser_media_reset_call(browser);
#ifndef QMODEM_VOIP_HOST_TEST
	if (browser->context)
		lws_context_destroy(browser->context);
	clear_tls_cache(browser);
#else
	secure_zero(browser->certificate_data, sizeof(browser->certificate_data));
	secure_zero(browser->chain_data, sizeof(browser->chain_data));
	secure_zero(browser->key_data, sizeof(browser->key_data));
	browser->certificate_length = 0;
	browser->chain_length = 0;
	browser->key_length = 0;
#endif
	browser->context = NULL;
	browser->ready = 0;
	qmodem_voip_resampler_close(&browser->uplink_resampler);
}

void qmodem_voip_browser_media_release(struct qmodem_voip_browser_media *browser)
{
	if (!browser)
		return;
	qmodem_voip_browser_media_stop(browser);
	qmodem_voip_resampler_close(&browser->uplink_resampler);
	secure_zero(browser->certificate_data, sizeof(browser->certificate_data));
	secure_zero(browser->chain_data, sizeof(browser->chain_data));
	secure_zero(browser->key_data, sizeof(browser->key_data));
	browser->certificate_length = 0;
	browser->chain_length = 0;
	browser->key_length = 0;
}

int qmodem_voip_browser_media_receive(struct qmodem_voip_browser_media *browser,
				      const uint8_t *data, size_t length)
{
	struct qmodem_voip_browser_frame frame;
	int16_t converted[QMODEM_VOIP_MEDIA_SAMPLES];
	size_t converted_samples = 0;
	const size_t uplink_capacity = sizeof(browser->uplink) / sizeof(browser->uplink[0]);
	unsigned peak = 0;
	if (!browser || !browser->ready || !browser->attached ||
	    qmodem_voip_browser_frame_parse(data, length, &frame) != 0 ||
	    (browser->sequence_seen && frame.sequence != browser->expected_sequence) ||
	    (browser->last_timestamp_ms && frame.timestamp_ms < browser->last_timestamp_ms) ||
	    qmodem_voip_resampler_process(&browser->uplink_resampler,
		frame.samples, QMODEM_VOIP_BROWSER_FRAME_SAMPLES,
		QMODEM_VOIP_BROWSER_RATE, converted,
		sizeof(converted) / sizeof(converted[0]),
		QMODEM_VOIP_MEDIA_RATE, &converted_samples) != 0 ||
	    converted_samples > sizeof(converted) / sizeof(converted[0]))
		return -1;
	for (size_t i = 0; i < QMODEM_VOIP_BROWSER_FRAME_SAMPLES; i++) {
		unsigned magnitude = frame.samples[i] == INT16_MIN ? 32768U :
			(unsigned)(frame.samples[i] < 0 ? -frame.samples[i] : frame.samples[i]);
		if (magnitude > peak)
			peak = magnitude;
	}
	browser->uplink_frames++;
	if (peak > 32U)
		browser->uplink_non_silent_frames++;
	browser->uplink_peak = peak;
	browser->expected_sequence = frame.sequence + 1U;
	browser->last_timestamp_ms = frame.timestamp_ms;
	browser->sequence_seen = 1;
	if (browser->uplink_count + converted_samples > uplink_capacity) {
		browser->dropped++;
		return -1;
	}
	if (converted_samples) {
		memcpy(browser->uplink + browser->uplink_count, converted,
			converted_samples * sizeof(int16_t));
		browser->uplink_count += (unsigned)converted_samples;
	}
	while (browser->uplink_count >= QMODEM_VOIP_MEDIA_SAMPLES) {
		size_t rem = browser->uplink_count - QMODEM_VOIP_MEDIA_SAMPLES;
		if (!browser->uplink_gated &&
		    qmodem_voip_media_queue_push(&browser->engine->canonical_to_modem,
			browser->uplink, QMODEM_VOIP_MEDIA_SAMPLES, frame.timestamp_ms) != 0) {
			browser->dropped++;
			if (rem)
				memmove(browser->uplink,
					browser->uplink + QMODEM_VOIP_MEDIA_SAMPLES,
					rem * sizeof(int16_t));
			secure_zero(browser->uplink + rem,
				(uplink_capacity - rem) * sizeof(int16_t));
			browser->uplink_count = (unsigned)rem;
			return -1;
		}
		if (rem)
			memmove(browser->uplink,
				browser->uplink + QMODEM_VOIP_MEDIA_SAMPLES,
				rem * sizeof(int16_t));
		secure_zero(browser->uplink + rem,
			(uplink_capacity - rem) * sizeof(int16_t));
		browser->uplink_count = (unsigned)rem;
	}
	return 0;
}

int qmodem_voip_browser_media_attach(struct qmodem_voip_browser_media *browser,
				     uint64_t call_revision)
{
	if (!browser || !browser->ready || !browser->engine || !atomic_load(&browser->engine->ready) ||
	    browser->attached || browser->call_revision != call_revision ||
	    qmodem_voip_media_attach(browser->engine, QMODEM_VOIP_MEDIA_ATTACH_BROWSER,
		call_revision) != 0)
		return -1;
	browser->attached = 1;
	browser->engine->browser_media_ready = 1;
	return 0;
}

int qmodem_voip_browser_media_service(struct qmodem_voip_browser_media *browser)
{
	if (!browser || !browser->ready || !browser->context)
		return -1;
#ifdef QMODEM_VOIP_HOST_TEST
	return -1;
#else
	int result;
	if (browser->client &&
	    (browser->downlink_pending ||
	     (browser->engine &&
	      qmodem_voip_media_queue_count(&browser->engine->modem_to_canonical) > 0U)))
		lws_callback_on_writable(browser->client);
	/* libwebsockets 3.2+ ignores non-negative timeouts and may sleep until
	 * network activity.  A negative timeout keeps this uloop-driven service
	 * pass nonblocking while still polling and dispatching ready descriptors. */
	result = lws_service_tsi(browser->context, -1, 0);
	if (result < 0)
		syslog(LOG_WARNING, "browser websocket service failed: result=%d revision=%llu",
			result, (unsigned long long)browser->call_revision);
	return result < 0 ? -1 : 0;
#endif
}

const char *qmodem_voip_browser_media_url(const struct qmodem_voip_browser_media *browser,
					   char *buffer, size_t size)
{
	unsigned port;
	if (!browser || !browser->ready || !buffer || !size)
		return NULL;
	port = browser->media_port ? browser->media_port : 9443U;
	if (snprintf(buffer, size, "wss://%s:%u/qmodem-voip/media",
		     browser->address, port) >= (int)size)
		return NULL;
	return buffer;
}
