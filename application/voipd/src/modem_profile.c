#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif

#include "modem_profile.h"

#include <ctype.h>
#include <dirent.h>
#include <fnmatch.h>
#include <regex.h>
#include <json-c/json.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>

static void copy_string(char *target, const char *value, size_t size)
{
	if (!target || !size || !value || !value[0])
		return;
	(void)snprintf(target, size, "%s", value);
}

static unsigned json_unsigned(struct json_object *object)
{
	if (!object)
		return 0;
	if (json_object_get_type(object) == json_type_int)
		return (unsigned)json_object_get_int64(object);
	if (json_object_get_type(object) == json_type_boolean)
		return json_object_get_boolean(object) ? 1U : 0U;
	if (json_object_get_type(object) == json_type_string)
		return (unsigned)strtoul(json_object_get_string(object), NULL, 10);
	return 0;
}

static int json_flag(struct json_object *object)
{
	if (!object)
		return 0;
	if (json_object_get_type(object) == json_type_boolean)
		return json_object_get_boolean(object) ? 1 : 0;
	if (json_object_get_type(object) == json_type_int)
		return json_object_get_int64(object) != 0;
	if (json_object_get_type(object) == json_type_string) {
		const char *text = json_object_get_string(object);
		return text && (!strcmp(text, "1") || !strcasecmp(text, "true"));
	}
	return 0;
}

static int is_valid_method(const char *method)
{
	return method && (!strcmp(method, "uac") || !strcmp(method, "serial_pcm") ||
		!strcmp(method, "pcm_socket") || !strcmp(method, "alsa_card"));
}

static unsigned parse_iface_number(const char *text)
{
	char *end = NULL;
	unsigned long value;
	if (!text || !text[0])
		return 0;
	value = strtoul(text, &end, 16);
	if (end == text || value > 0xffUL)
		return 0;
	return (unsigned)value;
}

void qmodem_voip_profile_default(struct qmodem_voip_modem_profile *profile)
{
	memset(profile, 0, sizeof(*profile));
	copy_string(profile->support_tier, "experimental", sizeof(profile->support_tier));
	copy_string(profile->selection_state, "not_ready", sizeof(profile->selection_state));
	profile->sample_rate = 8000U;
	profile->frame_ms = 20U;
	profile->frame_samples = profile->sample_rate * profile->frame_ms / 1000U;
	profile->frame_bytes = profile->frame_samples * (unsigned)sizeof(int16_t);
}

int qmodem_voip_profile_firmware_verified(
	const struct qmodem_voip_modem_profile *profile, const char *firmware)
{
	size_t i;

	if (!profile || !firmware || !firmware[0])
		return 0;
	if (profile->verified_firmware_regex_count > 0) {
		for (i = 0; i < profile->verified_firmware_regex_count; i++) {
			regex_t re;
			int ok;
			if (!profile->verified_firmware_regex[i][0])
				continue;
			if (regcomp(&re, profile->verified_firmware_regex[i], REG_EXTENDED | REG_NOSUB) != 0)
				continue;
			ok = (regexec(&re, firmware, 0, NULL, 0) == 0);
			regfree(&re);
			if (ok)
				return 1;
		}
		return 0;
	}
	if (profile->firmware[0] && !strcmp(profile->firmware, firmware))
		return 1;
	return 0;
}

const struct qmodem_voip_backend_spec *qmodem_voip_profile_find_backend(
	const struct qmodem_voip_modem_profile *profile, const char *type)
{
	size_t i;
	if (!profile || !type || !type[0])
		return NULL;
	for (i = 0; i < profile->backend_count; i++) {
		if (!strcmp(profile->backends[i].type, type))
			return &profile->backends[i];
	}
	return NULL;
}

static void apply_backend_to_profile(struct qmodem_voip_modem_profile *profile,
				     const struct qmodem_voip_backend_spec *spec)
{
	if (!spec)
		return;
	copy_string(profile->method, spec->type, sizeof(profile->method));
	if (spec->interface_number[0]) {
		copy_string(profile->interface_number_str, spec->interface_number,
			sizeof(profile->interface_number_str));
		profile->interface_number = parse_iface_number(spec->interface_number);
	}
	if (spec->tty_prefix[0])
		copy_string(profile->tty_prefix, spec->tty_prefix,
			sizeof(profile->tty_prefix));
	if (spec->alsa_capture_device[0])
		copy_string(profile->alsa_capture_device, spec->alsa_capture_device,
			sizeof(profile->alsa_capture_device));
	if (spec->alsa_playback_device[0])
		copy_string(profile->alsa_playback_device, spec->alsa_playback_device,
			sizeof(profile->alsa_playback_device));
	if (spec->socket_path[0])
		copy_string(profile->socket_path, spec->socket_path,
			sizeof(profile->socket_path));
	if (spec->sample_rate)
		profile->sample_rate = spec->sample_rate;
	if (spec->frame_ms)
		profile->frame_ms = spec->frame_ms;
	if (spec->transfer_bytes)
		profile->transfer_bytes = spec->transfer_bytes;
	if (spec->transfer_interval_ms)
		profile->transfer_interval_ms = spec->transfer_interval_ms;
	profile->frame_samples = profile->sample_rate * profile->frame_ms / 1000U;
	profile->frame_bytes = profile->frame_samples * (unsigned)sizeof(int16_t);
}

static void apply_journal_selection(struct qmodem_voip_modem_profile *profile)
{
	const char *journal = getenv("QMODEM_VOIP_JOURNAL");
	char text[256];
	char selected_method[24] = { 0 };
	char journal_policy[24] = { 0 };
	char journal_reason[48] = { 0 };
	char journal_phase[24] = { 0 };
	char journal_tier[16] = { 0 };
	char journal_cap[64] = { 0 };
	char journal_play[64] = { 0 };
	char journal_driver[32] = { 0 };
	char journal_profile_id[64] = { 0 };
	char journal_firmware[128] = { 0 };
	int has_nv_fields = 0;
	FILE *file;

	if (!journal)
		journal = "/var/lib/qmodem_voip/modem-safety.journal";
	file = fopen(journal, "r");
	if (!file)
		return;
	while (fgets(text, sizeof(text), file)) {
		char *value = strchr(text, '=');
		if (!value)
			continue;
		*value++ = '\0';
		value[strcspn(value, "\r\n")] = '\0';
		if (!strcmp(text, "driver"))
			copy_string(journal_driver, value, sizeof(journal_driver));
		else if (!strcmp(text, "profile_id"))
			copy_string(journal_profile_id, value, sizeof(journal_profile_id));
		else if (!strcmp(text, "firmware"))
			copy_string(journal_firmware, value, sizeof(journal_firmware));
		else if (!strcmp(text, "usbcfg") || !strcmp(text, "qdai") ||
			 !strcmp(text, "qpcmv") || !strcmp(text, "baseline_usbcfg") ||
			 !strcmp(text, "baseline_qdai") || !strcmp(text, "baseline_qpcmv") ||
			 (!strcmp(text, "nv_mutated") && !strcmp(value, "1")))
			has_nv_fields = 1;
		else if (!strcmp(text, "media_method") && is_valid_method(value))
			copy_string(selected_method, value, sizeof(selected_method));
		else if (!strcmp(text, "audio_policy") &&
			 (!strcmp(value, "auto") || is_valid_method(value)))
			copy_string(journal_policy, value, sizeof(journal_policy));
		else if (!strcmp(text, "fallback_reason"))
			copy_string(journal_reason, value, sizeof(journal_reason));
		else if (!strcmp(text, "phase"))
			copy_string(journal_phase, value, sizeof(journal_phase));
		else if (!strcmp(text, "support_tier") &&
			 (!strcmp(value, "verified") || !strcmp(value, "experimental")))
			copy_string(journal_tier, value, sizeof(journal_tier));
		else if (!strcmp(text, "alsa_capture_device"))
			copy_string(journal_cap, value, sizeof(journal_cap));
		else if (!strcmp(text, "alsa_playback_device"))
			copy_string(journal_play, value, sizeof(journal_play));
	}
	fclose(file);
	if (journal_profile_id[0] && strcmp(journal_profile_id, profile->id) != 0)
		return;
	if (journal_driver[0] && strcmp(journal_driver, profile->driver) != 0)
		return;
	if (has_nv_fields && !profile->nv_mutate_allowed)
		return;
	if (selected_method[0]) {
		const struct qmodem_voip_backend_spec *spec =
			qmodem_voip_profile_find_backend(profile, selected_method);
		if (!spec)
			return;
		apply_backend_to_profile(profile, spec);
	}
	if (journal_policy[0])
		copy_string(profile->audio_policy, journal_policy, sizeof(profile->audio_policy));
	if (journal_reason[0])
		copy_string(profile->fallback_reason, journal_reason, sizeof(profile->fallback_reason));
	if (journal_phase[0])
		copy_string(profile->selection_state, journal_phase, sizeof(profile->selection_state));
	if (journal_tier[0])
		copy_string(profile->support_tier, journal_tier, sizeof(profile->support_tier));
	if (journal_cap[0])
		copy_string(profile->alsa_capture_device, journal_cap, sizeof(profile->alsa_capture_device));
	if (journal_play[0])
		copy_string(profile->alsa_playback_device, journal_play, sizeof(profile->alsa_playback_device));
	if (journal_firmware[0])
		copy_string(profile->firmware, journal_firmware, sizeof(profile->firmware));
}

static void apply_env_overrides(struct qmodem_voip_modem_profile *profile)
{
	const char *alsa_dev = getenv("QMODEM_VOIP_ALSA_DEVICE");
	const char *policy_env = getenv("QMODEM_VOIP_AUDIO_POLICY");
	if (alsa_dev && alsa_dev[0] && !profile->alsa_capture_device[0]) {
		copy_string(profile->alsa_capture_device, alsa_dev,
			sizeof(profile->alsa_capture_device));
		copy_string(profile->alsa_playback_device, alsa_dev,
			sizeof(profile->alsa_playback_device));
	}
	if (policy_env && strcmp(profile->selection_state, "enabled") != 0) {
		if (!strcmp(policy_env, "auto") ||
		    ((!strcmp(policy_env, "uac") || !strcmp(policy_env, "serial_pcm")) &&
		     qmodem_voip_profile_find_backend(profile, policy_env) != NULL))
			copy_string(profile->audio_policy, policy_env,
				sizeof(profile->audio_policy));
	}
}

static int parse_json_file(const char *path, struct json_object **out)
{
	struct stat status;
	FILE *file;
	char *text;
	long length;
	struct json_object *root;

	if (!path || stat(path, &status) != 0 || !S_ISREG(status.st_mode) ||
	    status.st_size <= 0 || status.st_size > 65536)
		return -1;
	length = (long)status.st_size;
	file = fopen(path, "r");
	if (!file)
		return -1;
	text = malloc((size_t)length + 1U);
	if (!text) {
		fclose(file);
		return -1;
	}
	if (fread(text, 1, (size_t)length, file) != (size_t)length) {
		free(text);
		fclose(file);
		return -1;
	}
	fclose(file);
	text[length] = '\0';
	root = json_tokener_parse(text);
	free(text);
	if (!root || json_object_get_type(root) != json_type_object) {
		if (root)
			json_object_put(root);
		return -1;
	}
	*out = root;
	return 0;
}

static int apply_legacy_capabilities(struct qmodem_voip_modem_profile *profile,
				     struct json_object *entry,
				     struct json_object *audio)
{
	struct json_object *property;
	unsigned has_uac = 0;
	unsigned has_serial = 0;

	if (json_object_object_get_ex(entry, "firmware", &property))
		copy_string(profile->firmware, json_object_get_string(property),
			sizeof(profile->firmware));
	if (json_object_object_get_ex(entry, "idle_clcc_poll", &property) &&
	    json_flag(property)) {
		profile->idle_clcc_poll = 1U;
		profile->capability_flags |= QMODEM_VOIP_CAP_IDLE_CLCC_POLL;
	}
	if (json_object_object_get_ex(audio, "uac", &property) && json_flag(property))
		has_uac = 1U;
	if (json_object_object_get_ex(audio, "policy", &property))
		copy_string(profile->audio_policy, json_object_get_string(property),
			sizeof(profile->audio_policy));
	if (json_object_object_get_ex(audio, "interface_number", &property) &&
	    json_object_object_get_ex(audio, "transfer_bytes", &property))
		has_serial = 1U;

	if (profile->method[0] && is_valid_method(profile->method)) {
		struct qmodem_voip_backend_spec *spec =
			&profile->backends[profile->backend_count++];
		memset(spec, 0, sizeof(*spec));
		copy_string(spec->type, profile->method, sizeof(spec->type));
		copy_string(spec->interface_number, profile->interface_number_str,
			sizeof(spec->interface_number));
		copy_string(spec->socket_path, profile->socket_path,
			sizeof(spec->socket_path));
		spec->sample_rate = profile->sample_rate;
		spec->channels = 1U;
		spec->frame_ms = profile->frame_ms;
		spec->transfer_bytes = profile->transfer_bytes;
		spec->transfer_interval_ms = profile->transfer_interval_ms;
		spec->allow_fallback = (has_uac && has_serial) ? 1U : 0U;
	}
	if (has_uac && has_serial && strcmp(profile->method, "serial_pcm") != 0 &&
	    profile->backend_count < QMODEM_VOIP_MAX_BACKENDS) {
		struct qmodem_voip_backend_spec *spec =
			&profile->backends[profile->backend_count++];
		memset(spec, 0, sizeof(*spec));
		copy_string(spec->type, "serial_pcm", sizeof(spec->type));
		copy_string(spec->interface_number, profile->interface_number_str,
			sizeof(spec->interface_number));
		copy_string(spec->tty_prefix, "ttyUSB", sizeof(spec->tty_prefix));
		spec->sample_rate = profile->sample_rate;
		spec->channels = 1U;
		spec->frame_ms = profile->frame_ms;
		spec->transfer_bytes = profile->transfer_bytes;
		spec->transfer_interval_ms = profile->transfer_interval_ms;
		profile->capability_flags |= QMODEM_VOIP_CAP_MULTI_BACKEND |
			QMODEM_VOIP_CAP_AUTO_FALLBACK |
			QMODEM_VOIP_CAP_REPROBE |
			QMODEM_VOIP_CAP_IDLE_DISABLE;
		profile->nv_mutate_allowed = 1U;
		copy_string(profile->support_tier, "verified",
			sizeof(profile->support_tier));
	} else if (!strcmp(profile->method, "pcm_socket")) {
		copy_string(profile->support_tier, "verified",
			sizeof(profile->support_tier));
		profile->nv_mutate_allowed = 0U;
	}
	if (profile->capability_flags & QMODEM_VOIP_CAP_AUTO_FALLBACK) {
		if (!profile->audio_policy[0])
			copy_string(profile->audio_policy, "auto",
				sizeof(profile->audio_policy));
		apply_journal_selection(profile);
	}
	return 0;
}

static int load_profile_internal(struct qmodem_voip_modem_profile *profile,
				 const char *path, const char *model,
				 const char *usb_id, int depth, int *score_out);

static int load_legacy_v1(struct qmodem_voip_modem_profile *profile,
			  struct json_object *root, const char *path,
			  const char *model, const char *usb_id, int depth,
			  int *score_out)
{
	struct json_object *modems;
	size_t count;

	if (!model || !model[0])
		return -1;
	if (!json_object_object_get_ex(root, "modems", &modems) ||
	    json_object_get_type(modems) != json_type_array)
		return -1;
	count = json_object_array_length(modems);
	for (size_t i = 0; i < count; i++) {
		struct json_object *entry = json_object_array_get_idx(modems, i);
		struct json_object *audio;
		struct json_object *entry_model;
		struct json_object *usb_object;
		struct json_object *property;
		const char *entry_model_text;
		const char *entry_usb_id_text = NULL;

		if (!entry || json_object_get_type(entry) != json_type_object)
			continue;
		if (!json_object_object_get_ex(entry, "model", &entry_model))
			continue;
		entry_model_text = json_object_get_string(entry_model);
		if (json_object_object_get_ex(entry, "usb_id", &usb_object) &&
		    json_object_get_type(usb_object) == json_type_string)
			entry_usb_id_text = json_object_get_string(usb_object);
		if (model && entry_model_text && strcmp(entry_model_text, model) != 0)
			continue;
		if (entry_usb_id_text && usb_id && strcasecmp(entry_usb_id_text, usb_id) != 0)
			continue;
		if (json_object_object_get_ex(entry, "capability_file", &property)) {
			const char *shared = getenv("QMODEM_VOIP_SUPPORTS");
			if (depth >= 1)
				return -1;
			if (!shared)
				shared = json_object_get_string(property);
			if (!shared || !strcmp(shared, path))
				return -1;
			return load_profile_internal(profile, shared,
				entry_model_text, usb_id, depth + 1, score_out);
		}
		if (!json_object_object_get_ex(entry, "audio", &audio) ||
		    json_object_get_type(audio) != json_type_object)
			return -1;
		qmodem_voip_profile_default(profile);
		if (entry_model_text)
			copy_string(profile->model, entry_model_text, sizeof(profile->model));
		if (entry_usb_id_text)
			copy_string(profile->usb_id, entry_usb_id_text, sizeof(profile->usb_id));
		copy_string(profile->method, "serial_pcm", sizeof(profile->method));
		if (json_object_object_get_ex(audio, "method", &property))
			copy_string(profile->method, json_object_get_string(property),
				sizeof(profile->method));
		if (json_object_object_get_ex(audio, "socket_path", &property))
			copy_string(profile->socket_path, json_object_get_string(property),
				sizeof(profile->socket_path));
		if (json_object_object_get_ex(audio, "interface_number", &property)) {
			if (json_object_get_type(property) == json_type_string) {
				const char *iface = json_object_get_string(property);
				copy_string(profile->interface_number_str, iface,
					sizeof(profile->interface_number_str));
				profile->interface_number = parse_iface_number(iface);
			} else {
				profile->interface_number = json_unsigned(property);
				(void)snprintf(profile->interface_number_str,
					sizeof(profile->interface_number_str),
					"%02x", profile->interface_number);
			}
		}
		if (json_object_object_get_ex(audio, "sample_rate", &property))
			profile->sample_rate = json_unsigned(property);
		if (json_object_object_get_ex(audio, "frame_ms", &property))
			profile->frame_ms = json_unsigned(property);
		if (json_object_object_get_ex(audio, "transfer_bytes", &property))
			profile->transfer_bytes = json_unsigned(property);
		if (json_object_object_get_ex(audio, "transfer_interval_ms", &property))
			profile->transfer_interval_ms = json_unsigned(property);
		profile->frame_samples = profile->sample_rate * profile->frame_ms / 1000U;
		profile->frame_bytes = profile->frame_samples * (unsigned)sizeof(int16_t);
		if (!strcmp(profile->method, "pcm_socket")) {
			if (profile->socket_path[0] != '/' || profile->sample_rate != 8000U ||
			    profile->frame_ms != 20U)
				return -1;
		} else if (!profile->interface_number || !profile->sample_rate ||
			   !profile->frame_samples || !profile->frame_bytes ||
			   !profile->transfer_bytes || !profile->transfer_interval_ms) {
			return -1;
		}
		(void)apply_legacy_capabilities(profile, entry, audio);
		apply_env_overrides(profile);
		if (score_out)
			*score_out = 50;
		return 0;
	}
	return -1;
}

static unsigned parse_capabilities_array(struct json_object *array)
{
	unsigned flags = 0;
	size_t i, count;
	if (!array || json_object_get_type(array) != json_type_array)
		return 0;
	count = json_object_array_length(array);
	for (i = 0; i < count; i++) {
		const char *name = json_object_get_string(
			json_object_array_get_idx(array, i));
		if (!name)
			continue;
		if (!strcmp(name, "multi_backend"))
			flags |= QMODEM_VOIP_CAP_MULTI_BACKEND;
		else if (!strcmp(name, "auto_fallback"))
			flags |= QMODEM_VOIP_CAP_AUTO_FALLBACK;
		else if (!strcmp(name, "reprobe"))
			flags |= QMODEM_VOIP_CAP_REPROBE;
		else if (!strcmp(name, "idle_disable_guard"))
			flags |= QMODEM_VOIP_CAP_IDLE_DISABLE;
		else if (!strcmp(name, "idle_clcc_poll"))
			flags |= QMODEM_VOIP_CAP_IDLE_CLCC_POLL;
	}
	return flags;
}

static int bus_allowed(struct json_object *match, const char *bus)
{
	struct json_object *buses;
	size_t i, count;
	if (!bus || !bus[0])
		return 1;
	if (!json_object_object_get_ex(match, "buses", &buses) ||
	    json_object_get_type(buses) != json_type_array)
		return 1;
	count = json_object_array_length(buses);
	for (i = 0; i < count; i++) {
		const char *item = json_object_get_string(
			json_object_array_get_idx(buses, i));
		if (item && !strcasecmp(item, bus))
			return 1;
	}
	return 0;
}

static const char *g_active_sysfs_dir = NULL;
static const char *g_active_sysfs_slot = NULL;

static int slot_has_uac_sound(const char *sysfs, const char *slot)
{
	DIR *dir;
	struct dirent *entry;
	char slot_path[256];
	size_t slot_len;

	if (!sysfs || !sysfs[0] || !slot || !slot[0])
		return 0;
	(void)snprintf(slot_path, sizeof(slot_path), "%s/%s", sysfs, slot);
	slot_len = strlen(slot);
	dir = opendir(slot_path);
	if (!dir)
		return 0;
	while ((entry = readdir(dir))) {
		char sound_path[768];
		DIR *sdir;
		struct dirent *sentry;
		int plen;
		if (strncmp(entry->d_name, slot, slot_len) != 0 ||
		    entry->d_name[slot_len] != ':')
			continue;
		plen = snprintf(sound_path, sizeof(sound_path), "%s/%s/sound",
				slot_path, entry->d_name);
		if (plen < 0 || (size_t)plen >= sizeof(sound_path))
			continue;
		sdir = opendir(sound_path);
		if (!sdir)
			continue;
		while ((sentry = readdir(sdir))) {
			if (!strncmp(sentry->d_name, "card", 4)) {
				closedir(sdir);
				closedir(dir);
				return 1;
			}
		}
		closedir(sdir);
	}
	closedir(dir);
	return 0;
}

static int journal_matches_track_a(const char *profile_id, const char *driver)
{
	char line[256];
	char j_id[64] = { 0 };
	char j_drv[32] = { 0 };
	int nv_mutated = 0;
	int phase_enabled = 0;
	FILE *file;

	if (!profile_id || !driver)
		return 0;
	const char *jp = getenv("QMODEM_VOIP_JOURNAL");
	if (!jp)
		jp = "/var/lib/qmodem_voip/modem-safety.journal";
	file = fopen(jp, "r");
	if (!file)
		return 0;
	while (fgets(line, sizeof(line), file)) {
		char *eq = strchr(line, '=');
		char *val;
		size_t n;
		if (!eq)
			continue;
		*eq = '\0';
		val = eq + 1;
		n = strlen(val);
		while (n > 0 && (val[n - 1] == '\r' || val[n - 1] == '\n'))
			val[--n] = '\0';
		if (!strcmp(line, "usbcfg") || !strcmp(line, "qdai") ||
		    !strcmp(line, "qpcmv") || !strcmp(line, "baseline_usbcfg") ||
		    !strcmp(line, "baseline_qdai") || !strcmp(line, "baseline_qpcmv") ||
		    (!strcmp(line, "nv_mutated") && !strcmp(val, "1")))
			nv_mutated = 1;
		else if (!strcmp(line, "phase") && !strcmp(val, "enabled"))
			phase_enabled = 1;
		else if (!strcmp(line, "profile_id"))
			copy_string(j_id, val, sizeof(j_id));
		else if (!strcmp(line, "driver"))
			copy_string(j_drv, val, sizeof(j_drv));
	}
	fclose(file);
	return phase_enabled && !nv_mutated && j_id[0] && j_drv[0] &&
	       !strcmp(j_id, profile_id) && !strcmp(j_drv, driver);
}

static int external_socket_exists(struct json_object *root)
{
	struct json_object *backends = NULL;
	struct stat st;
	size_t i, count;

	if (!json_object_object_get_ex(root, "backends", &backends) ||
	    json_object_get_type(backends) != json_type_array)
		return 0;
	count = json_object_array_length(backends);
	for (i = 0; i < count; i++) {
		struct json_object *item = json_object_array_get_idx(backends, i);
		struct json_object *sp = NULL;
		const char *path = NULL;
		if (json_object_get_type(item) == json_type_object &&
		    json_object_object_get_ex(item, "socket_path", &sp)) {
			path = json_object_get_string(sp);
			if (path && path[0] && stat(path, &st) == 0 && S_ISSOCK(st.st_mode))
				return 1;
		}
	}
	return 0;
}

/* Return match score (>0) for schema=2 profile, or -1 if no match. */
static int score_v2_profile(struct json_object *root, const char *model,
			    const char *usb_id, const char *bus,
			    int allow_experimental)
{
	struct json_object *match = NULL;
	struct json_object *array = NULL;
	struct json_object *prop = NULL;
	int model_exact = 0, model_glob = 0, usb_exact = 0;
	int has_model_rule = 0, has_usb_rule = 0;
	int match_any = 0;
	int nv_mutate = 0;
	int is_verified = 0;

	if (json_object_object_get_ex(root, "nv_mutate_allowed", &prop) && json_flag(prop))
		nv_mutate = 1;
	if (json_object_object_get_ex(root, "support_tier", &prop)) {
		const char *tier = json_object_get_string(prop);
		if (tier && !strcasecmp(tier, "verified"))
			is_verified = 1;
	}
	if (json_object_object_get_ex(root, "match_any", &prop) && json_flag(prop))
		match_any = 1;
	if (json_object_object_get_ex(root, "match", &match) &&
	    json_object_get_type(match) == json_type_object) {
		if (!bus_allowed(match, bus))
			return -1;
		if (json_object_object_get_ex(match, "models", &array) &&
		    json_object_get_type(array) == json_type_array) {
			size_t i, count = json_object_array_length(array);
			has_model_rule = count > 0;
			for (i = 0; i < count && model && model[0]; i++) {
				const char *pat = json_object_get_string(
					json_object_array_get_idx(array, i));
				if (!pat)
					continue;
				if (!strcasecmp(pat, model))
					model_exact = 1;
				else if (!fnmatch(pat, model, FNM_CASEFOLD))
					model_glob = 1;
			}
		}
		if (json_object_object_get_ex(match, "usb_ids", &array) &&
		    json_object_get_type(array) == json_type_array) {
			size_t i, count = json_object_array_length(array);
			has_usb_rule = count > 0;
			for (i = 0; i < count && usb_id && usb_id[0]; i++) {
				const char *pat = json_object_get_string(
					json_object_array_get_idx(array, i));
				if (pat && !strcasecmp(pat, usb_id))
					usb_exact = 1;
			}
		}
	}
	if (model_exact && usb_exact)
		return 50;
	if (model_exact && (!has_usb_rule || !usb_id || !usb_id[0]))
		return 40;
	if (model_glob && usb_exact)
		return 30;
	if (usb_exact && !has_model_rule && !nv_mutate && !is_verified)
		return 25;
	if (model_glob && (!has_usb_rule || !usb_id || !usb_id[0]))
		return 15;
	if (match_any && allow_experimental) {
		struct json_object *drv_obj = NULL;
		struct json_object *id_obj = NULL;
		const char *drv = json_object_object_get_ex(root, "driver", &drv_obj)
			? json_object_get_string(drv_obj) : NULL;
		const char *pid = json_object_object_get_ex(root, "id", &id_obj)
			? json_object_get_string(id_obj) : NULL;
		if (pid && drv && journal_matches_track_a(pid, drv))
			return 10;
		if (drv && !strcmp(drv, "alsa_card")) {
			const char *alsa_dev = getenv("QMODEM_VOIP_ALSA_DEVICE");
			return (alsa_dev && alsa_dev[0]) ? 9 : -1;
		}
		if (drv && !strcmp(drv, "generic_serial_pcm")) {
			const char *pcm = getenv("QMODEM_VOIP_PCM_PORT");
			if (pcm && pcm[0])
				return 8;
			if (g_active_sysfs_dir)
				return -1;
			return 4;
		}
		if (drv && !strcmp(drv, "generic_uac")) {
			if (g_active_sysfs_dir)
				return slot_has_uac_sound(g_active_sysfs_dir, g_active_sysfs_slot) ? 7 : -1;
			return 5;
		}
		if (drv && !strcmp(drv, "external_pcm"))
			return external_socket_exists(root) ? 6 : -1;
		return 5;
	}
	return -1;
}

static int apply_v2_profile(struct qmodem_voip_modem_profile *profile,
			    struct json_object *root, const char *model,
			    const char *usb_id)
{
	struct json_object *prop = NULL;
	struct json_object *backends = NULL;
	struct json_object *match = NULL;
	size_t i, count;

	qmodem_voip_profile_default(profile);
	if (json_object_object_get_ex(root, "id", &prop))
		copy_string(profile->id, json_object_get_string(prop), sizeof(profile->id));
	if (json_object_object_get_ex(root, "vendor", &prop))
		copy_string(profile->vendor, json_object_get_string(prop), sizeof(profile->vendor));
	if (json_object_object_get_ex(root, "driver", &prop))
		copy_string(profile->driver, json_object_get_string(prop), sizeof(profile->driver));
	if (json_object_object_get_ex(root, "support_tier", &prop))
		copy_string(profile->support_tier, json_object_get_string(prop),
			sizeof(profile->support_tier));
	if (json_object_object_get_ex(root, "nv_mutate_allowed", &prop))
		profile->nv_mutate_allowed = json_flag(prop) ? 1U : 0U;
	if (json_object_object_get_ex(root, "capabilities", &prop))
		profile->capability_flags |= parse_capabilities_array(prop);
	if (profile->capability_flags & QMODEM_VOIP_CAP_IDLE_CLCC_POLL)
		profile->idle_clcc_poll = 1U;
	if (json_object_object_get_ex(root, "default_policy", &prop))
		copy_string(profile->audio_policy, json_object_get_string(prop),
			sizeof(profile->audio_policy));
	if (json_object_object_get_ex(root, "match", &match) &&
	    json_object_get_type(match) == json_type_object) {
		struct json_object *arr = NULL;
		if (json_object_object_get_ex(match, "models", &arr) &&
		    json_object_get_type(arr) == json_type_array &&
		    json_object_array_length(arr) == 1)
			copy_string(profile->model,
				json_object_get_string(json_object_array_get_idx(arr, 0)),
				sizeof(profile->model));
		if (json_object_object_get_ex(match, "usb_ids", &arr) &&
		    json_object_get_type(arr) == json_type_array &&
		    json_object_array_length(arr) == 1)
			copy_string(profile->usb_id,
				json_object_get_string(json_object_array_get_idx(arr, 0)),
				sizeof(profile->usb_id));
		if (json_object_object_get_ex(match, "buses", &arr) &&
		    json_object_get_type(arr) == json_type_array &&
		    json_object_array_length(arr) >= 1)
			copy_string(profile->bus,
				json_object_get_string(json_object_array_get_idx(arr, 0)),
				sizeof(profile->bus));
		if (json_object_object_get_ex(match, "verified_firmware", &arr) &&
		    json_object_get_type(arr) == json_type_string)
			copy_string(profile->firmware, json_object_get_string(arr),
				sizeof(profile->firmware));
		if (json_object_object_get_ex(match, "verified_firmware_regex", &arr) &&
		    json_object_get_type(arr) == json_type_array) {
			size_t ri, rc = json_object_array_length(arr);
			profile->verified_firmware_regex_count = 0;
			for (ri = 0; ri < rc && profile->verified_firmware_regex_count < 4; ri++) {
				struct json_object *re_obj = json_object_array_get_idx(arr, ri);
				const char *re_str = re_obj ? json_object_get_string(re_obj) : NULL;
				if (re_str && re_str[0]) {
					copy_string(profile->verified_firmware_regex[profile->verified_firmware_regex_count],
						    re_str, sizeof(profile->verified_firmware_regex[0]));
					profile->verified_firmware_regex_count++;
				}
			}
		}
	}
	if (!profile->firmware[0] && json_object_object_get_ex(root, "firmware", &prop) &&
	    json_object_get_type(prop) == json_type_string)
		copy_string(profile->firmware, json_object_get_string(prop), sizeof(profile->firmware));
	if (model && model[0])
		copy_string(profile->model, model, sizeof(profile->model));
	if (usb_id && usb_id[0])
		copy_string(profile->usb_id, usb_id, sizeof(profile->usb_id));
	if (!json_object_object_get_ex(root, "backends", &backends) ||
	    json_object_get_type(backends) != json_type_array)
		return -1;
	count = json_object_array_length(backends);
	if (!count)
		return -1;
	for (i = 0; i < count && profile->backend_count < QMODEM_VOIP_MAX_BACKENDS; i++) {
		struct json_object *item = json_object_array_get_idx(backends, i);
		struct qmodem_voip_backend_spec *spec;
		const char *type;
		if (!item || json_object_get_type(item) != json_type_object)
			continue;
		if (!json_object_object_get_ex(item, "type", &prop))
			continue;
		type = json_object_get_string(prop);
		if (!is_valid_method(type))
			continue;
		spec = &profile->backends[profile->backend_count++];
		memset(spec, 0, sizeof(*spec));
		copy_string(spec->type, type, sizeof(spec->type));
		if (json_object_object_get_ex(item, "interface_number", &prop))
			copy_string(spec->interface_number, json_object_get_string(prop),
				sizeof(spec->interface_number));
		if (json_object_object_get_ex(item, "tty_prefix", &prop))
			copy_string(spec->tty_prefix, json_object_get_string(prop),
				sizeof(spec->tty_prefix));
		if (json_object_object_get_ex(item, "alsa_capture_device", &prop))
			copy_string(spec->alsa_capture_device, json_object_get_string(prop),
				sizeof(spec->alsa_capture_device));
		if (json_object_object_get_ex(item, "alsa_playback_device", &prop))
			copy_string(spec->alsa_playback_device, json_object_get_string(prop),
				sizeof(spec->alsa_playback_device));
		if (json_object_object_get_ex(item, "socket_path", &prop))
			copy_string(spec->socket_path, json_object_get_string(prop),
				sizeof(spec->socket_path));
		if (json_object_object_get_ex(item, "sample_rate", &prop))
			spec->sample_rate = json_unsigned(prop);
		else
			spec->sample_rate = 8000U;
		if (json_object_object_get_ex(item, "channels", &prop)) {
			if (json_object_get_type(prop) == json_type_array &&
			    json_object_array_length(prop) > 0)
				spec->channels = json_unsigned(
					json_object_array_get_idx(prop, 0));
			else
				spec->channels = json_unsigned(prop);
		} else {
			spec->channels = 1U;
		}
		if (json_object_object_get_ex(item, "frame_ms", &prop))
			spec->frame_ms = json_unsigned(prop);
		else
			spec->frame_ms = 20U;
		if (json_object_object_get_ex(item, "transfer_bytes", &prop))
			spec->transfer_bytes = json_unsigned(prop);
		if (json_object_object_get_ex(item, "transfer_interval_ms", &prop))
			spec->transfer_interval_ms = json_unsigned(prop);
		if (json_object_object_get_ex(item, "fallback_on_error", &prop))
			spec->allow_fallback = json_flag(prop) ? 1U : 0U;
	}
	if (!profile->backend_count)
		return -1;
	if (profile->backend_count > 1U)
		profile->capability_flags |= QMODEM_VOIP_CAP_MULTI_BACKEND;
	apply_backend_to_profile(profile, &profile->backends[0]);
	if (json_object_object_get_ex(root, "firmware", &prop))
		copy_string(profile->firmware, json_object_get_string(prop),
			sizeof(profile->firmware));
	if (!strcmp(profile->method, "pcm_socket") &&
	    (profile->socket_path[0] != '/' || profile->sample_rate != 8000U ||
	     profile->frame_ms != 20U))
		return -1;
	apply_journal_selection(profile);
	apply_env_overrides(profile);
	return 0;
}

static int load_profiles_dir(struct qmodem_voip_modem_profile *profile,
			     const char *dir_path, const char *model,
			     const char *usb_id, int *score_out)
{
	struct dirent **entries = NULL;
	int count, i;
	int best_score = -1;
	struct json_object *best_root = NULL;
	const char *bus = getenv("QMODEM_VOIP_BUS");
	const char *allow_exp_env = getenv("QMODEM_VOIP_ALLOW_EXPERIMENTAL");
	int allow_experimental = allow_exp_env && !strcmp(allow_exp_env, "1");

	count = scandir(dir_path, &entries, NULL, alphasort);
	if (count < 0)
		return -1;
	for (i = 0; i < count; i++) {
		const char *name = entries[i]->d_name;
		size_t len = strlen(name);
		char full_path[512];
		struct json_object *root = NULL;
		struct json_object *schema = NULL;
		int score;

		if (len < 6 || strcmp(name + len - 5, ".json") != 0)
			continue;
		if (snprintf(full_path, sizeof(full_path), "%s/%s", dir_path, name) >=
		    (int)sizeof(full_path))
			continue;
		if (parse_json_file(full_path, &root) != 0)
			continue;
		if (!json_object_object_get_ex(root, "schema", &schema) ||
		    json_unsigned(schema) != 2U) {
			json_object_put(root);
			continue;
		}
		score = score_v2_profile(root, model, usb_id, bus, allow_experimental);
		if (score > best_score) {
			if (best_root)
				json_object_put(best_root);
			best_root = root;
			best_score = score;
		} else {
			json_object_put(root);
		}
	}
	for (i = 0; i < count; i++)
		free(entries[i]);
	free(entries);
	if (!best_root)
		return -1;
	i = apply_v2_profile(profile, best_root, model, usb_id);
	json_object_put(best_root);
	if (i == 0 && score_out)
		*score_out = best_score;
	return i;
}

static int load_profile_internal(struct qmodem_voip_modem_profile *profile,
				 const char *path, const char *model,
				 const char *usb_id, int depth, int *score_out)
{
	struct stat status;
	struct json_object *root = NULL;
	struct json_object *schema = NULL;
	int rc;

	if (!profile || !path || depth > 1)
		return -1;
	if (stat(path, &status) != 0)
		return -1;
	if (S_ISDIR(status.st_mode))
		return load_profiles_dir(profile, path, model, usb_id, score_out);
	if (parse_json_file(path, &root) != 0)
		return -1;
	if (json_object_object_get_ex(root, "schema", &schema) &&
	    json_unsigned(schema) == 2U) {
		const char *bus = getenv("QMODEM_VOIP_BUS");
		const char *allow_exp_env = getenv("QMODEM_VOIP_ALLOW_EXPERIMENTAL");
		int allow_experimental = allow_exp_env && !strcmp(allow_exp_env, "1");
		int score = score_v2_profile(root, model, usb_id, bus, allow_experimental);
		if (score < 0)
			rc = -1;
		else {
			rc = apply_v2_profile(profile, root, model, usb_id);
			if (rc == 0 && score_out)
				*score_out = score;
		}
	} else {
		rc = load_legacy_v1(profile, root, path, model, usb_id, depth, score_out);
	}
	json_object_put(root);
	return rc;
}

int qmodem_voip_profile_load(struct qmodem_voip_modem_profile *profile,
			     const char *path, const char *model, const char *usb_id)
{
	return load_profile_internal(profile, path, model, usb_id, 0, NULL);
}

static int journal_slot(char *slot, size_t size)
{
	const char *journal = getenv("QMODEM_VOIP_JOURNAL");
	char text[128];
	FILE *file;
	int found = 0;

	if (!journal)
		journal = "/var/lib/qmodem_voip/modem-safety.journal";
	file = fopen(journal, "r");
	if (!file)
		return -1;
	while (fgets(text, sizeof(text), file)) {
		if (strncmp(text, "slot=", 5) != 0)
			continue;
		text[5 + strcspn(text + 5, "\r\n")] = '\0';
		if (text[5] && strlen(text + 5) < size &&
		    strspn(text + 5, "0123456789.-") == strlen(text + 5)) {
			(void)snprintf(slot, size, "%s", text + 5);
			found = 1;
		}
	}
	fclose(file);
	return found ? 0 : -1;
}

static int sysfs_hex(const char *root, const char *slot, const char *name,
		     char *value, size_t size)
{
	char path[256];
	FILE *file;

	(void)snprintf(path, sizeof(path), "%s/%s/%s", root, slot, name);
	file = fopen(path, "r");
	if (!file)
		return -1;
	if (!fgets(value, (int)size, file)) {
		fclose(file);
		return -1;
	}
	fclose(file);
	value[strcspn(value, "\r\n")] = '\0';
	return value[0] && strspn(value, "0123456789abcdefABCDEF") == strlen(value) ? 0 : -1;
}

static int sysfs_text(const char *root, const char *slot, const char *name,
		      char *value, size_t size)
{
	char path[256];
	size_t len;
	FILE *file;

	(void)snprintf(path, sizeof(path), "%s/%s/%s", root, slot, name);
	file = fopen(path, "r");
	if (!file)
		return -1;
	if (!fgets(value, (int)size, file)) {
		fclose(file);
		return -1;
	}
	fclose(file);
	value[strcspn(value, "\r\n")] = '\0';
	len = strlen(value);
	while (len > 0 && isspace((unsigned char)value[len - 1]))
		value[--len] = '\0';
	return value[0] ? 0 : -1;
}

static int is_usb_slot_id(const char *slot)
{
	return slot && slot[0] && strlen(slot) < 64 &&
	       strspn(slot, "0123456789.-") == strlen(slot);
}

static int slot_matches_modem_id(const char *slot, const char *modem_id)
{
	size_t i;
	if (!slot || !slot[0] || !modem_id || !modem_id[0])
		return 0;
	for (i = 0; slot[i] && modem_id[i]; i++) {
		char a = (slot[i] == '-' || slot[i] == '.') ? '_' : slot[i];
		char b = (modem_id[i] == '-' || modem_id[i] == '.') ? '_' : modem_id[i];
		if (a != b)
			return 0;
	}
	return slot[i] == '\0' && modem_id[i] == '\0';
}

static int slot_owns_at_port(const char *sysfs, const char *slot,
			     const char *at_port)
{
	const char *base;
	char slot_path[256];
	DIR *dir;
	struct dirent *entry;
	size_t slot_len;

	if (!sysfs || !sysfs[0] || !slot || !slot[0] || !at_port || !at_port[0])
		return 0;
	base = strncmp(at_port, "/dev/", 5) == 0 ? at_port + 5 : at_port;
	if (!base[0] || strchr(base, '/') != NULL)
		return 0;
	if (snprintf(slot_path, sizeof(slot_path), "%s/%s", sysfs, slot) >=
	    (int)sizeof(slot_path))
		return 0;
	slot_len = strlen(slot);
	dir = opendir(slot_path);
	if (!dir)
		return 0;
	while ((entry = readdir(dir))) {
		char tty_path[768];
		struct stat st;
		if (strncmp(entry->d_name, slot, slot_len) != 0 ||
		    entry->d_name[slot_len] != ':')
			continue;
		if (snprintf(tty_path, sizeof(tty_path), "%s/%s/tty/%s",
			     slot_path, entry->d_name, base) < (int)sizeof(tty_path) &&
		    stat(tty_path, &st) == 0) {
			closedir(dir);
			return 1;
		}
		if (snprintf(tty_path, sizeof(tty_path), "%s/%s/%s",
			     slot_path, entry->d_name, base) < (int)sizeof(tty_path) &&
		    stat(tty_path, &st) == 0) {
			closedir(dir);
			return 1;
		}
	}
	closedir(dir);
	return 0;
}

static int load_for_slot(struct qmodem_voip_modem_profile *profile, const char *path,
			 const char *sysfs, const char *slot, int *score_out)
{
	char vendor[8];
	char product[8];
	char dev_class[8];
	char usb_id[32];
	char model_buf[64];
	const char *model_env = getenv("QMODEM_VOIP_MODEM_MODEL");
	const char *model = NULL;
	int rc;

	if (sysfs_hex(sysfs, slot, "idVendor", vendor, sizeof(vendor)) != 0 ||
	    sysfs_hex(sysfs, slot, "idProduct", product, sizeof(product)) != 0)
		return -1;
	if (!strcmp(vendor, "1d6b"))
		return -1;
	if (sysfs_hex(sysfs, slot, "bDeviceClass", dev_class, sizeof(dev_class)) == 0 &&
	    !strcmp(dev_class, "09"))
		return -1;
	(void)snprintf(usb_id, sizeof(usb_id), "%s:%s", vendor, product);
	if (model_env && model_env[0]) {
		model = model_env;
	} else if (sysfs_text(sysfs, slot, "product", model_buf, sizeof(model_buf)) == 0) {
		model = model_buf;
	}
	qmodem_voip_profile_default(profile);
	g_active_sysfs_dir = sysfs;
	g_active_sysfs_slot = slot;
	rc = load_profile_internal(profile, path, model, usb_id, 0, score_out);
	g_active_sysfs_dir = NULL;
	g_active_sysfs_slot = NULL;
	return rc;
}

void qmodem_voip_profile_select(struct qmodem_voip_modem_profile *profile,
				const char *path)
{
	struct qmodem_voip_modem_profile candidate;
	struct qmodem_voip_modem_profile best;
	int best_rank = -1;
	int slot_seen = 0;
	int scoped = 0;
	const char *profiles_dir = getenv("QMODEM_VOIP_PROFILES_DIR");
	const char *sysfs = getenv("QMODEM_VOIP_SYSFS_ROOT");
	const char *model_env = getenv("QMODEM_VOIP_MODEM_MODEL");
	const char *bus_env = getenv("QMODEM_VOIP_BUS");
	const char *usb_slot_env = getenv("QMODEM_VOIP_USB_SLOT");
	const char *at_port_env = getenv("QMODEM_VOIP_AT_PORT");
	const char *modem_id_env = getenv("QMODEM_VOIP_MODEM_ID");
	struct stat st;
	struct dirent *entry;
	DIR *devices;
	char slot[64];

	if (!profile)
		return;
	if (!profiles_dir && path && strcmp(path, QMODEM_VOIP_PROFILE_PATH) == 0 &&
	    stat(QMODEM_VOIP_PROFILES_DIR, &st) == 0 && S_ISDIR(st.st_mode))
		profiles_dir = QMODEM_VOIP_PROFILES_DIR;
	if (profiles_dir && stat(profiles_dir, &st) == 0 && S_ISDIR(st.st_mode))
		path = profiles_dir;
	if (bus_env && !strcasecmp(bus_env, "pcie")) {
		qmodem_voip_profile_default(&candidate);
		if (qmodem_voip_profile_load(&candidate, path, model_env, NULL) == 0) {
			*profile = candidate;
			return;
		}
		apply_journal_selection(&candidate);
		apply_env_overrides(&candidate);
		*profile = candidate;
		return;
	}
	if (!sysfs)
		sysfs = "/sys/bus/usb/devices";
	if (journal_slot(slot, sizeof(slot)) == 0 && is_usb_slot_id(slot)) {
		int score = -1;
		scoped = 1;
		slot_seen = 1;
		if (load_for_slot(&candidate, path, sysfs, slot, &score) == 0) {
			*profile = candidate;
			return;
		}
		qmodem_voip_profile_default(&candidate);
		apply_journal_selection(&candidate);
		apply_env_overrides(&candidate);
		*profile = candidate;
		return;
	}
	if (usb_slot_env && usb_slot_env[0]) {
		scoped = 1;
		if (is_usb_slot_id(usb_slot_env)) {
			int score = -1;
			slot_seen = 1;
			if (load_for_slot(&candidate, path, sysfs, usb_slot_env, &score) == 0) {
				*profile = candidate;
				return;
			}
		}
		qmodem_voip_profile_default(&candidate);
		apply_journal_selection(&candidate);
		apply_env_overrides(&candidate);
		*profile = candidate;
		return;
	}
	if ((at_port_env && at_port_env[0]) || (modem_id_env && modem_id_env[0]))
		scoped = 1;
	qmodem_voip_profile_default(&best);
	devices = opendir(sysfs);
	while (devices && (entry = readdir(devices))) {
		int score = -1;
		int rank;
		if (!is_usb_slot_id(entry->d_name))
			continue;
		if (at_port_env && at_port_env[0]) {
			if (!slot_owns_at_port(sysfs, entry->d_name, at_port_env))
				continue;
		} else if (modem_id_env && modem_id_env[0]) {
			if (!slot_matches_modem_id(entry->d_name, modem_id_env))
				continue;
		}
		slot_seen = 1;
		if (load_for_slot(&candidate, path, sysfs, entry->d_name, &score) == 0) {
			rank = score + (!strcmp(candidate.support_tier, "verified") ? 100 : 0);
			if (candidate.id[0] && candidate.driver[0] &&
			    journal_matches_track_a(candidate.id, candidate.driver))
				rank = 200;
			if (rank > best_rank) {
				best = candidate;
				best_rank = rank;
			}
		}
	}
	if (devices)
		closedir(devices);
	if (best_rank >= 0) {
		*profile = best;
		return;
	}
	qmodem_voip_profile_default(&candidate);
	if (!slot_seen && !scoped && model_env && model_env[0] &&
	    qmodem_voip_profile_load(&candidate, path, model_env, NULL) == 0) {
		*profile = candidate;
		return;
	}
	apply_journal_selection(&candidate);
	apply_env_overrides(&candidate);
	*profile = candidate;
}
