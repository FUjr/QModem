#define _POSIX_C_SOURCE 200809L

#include "call_history.h"

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

static struct json_object *empty_history(void)
{
	return json_object_new_array();
}

static int ensure_parent_dir(const char *path)
{
	char copy[256];
	char *separator;
	char *cursor;

	if (strlen(path) >= sizeof(copy))
		return -1;
	(void)snprintf(copy, sizeof(copy), "%s", path);
	separator = strrchr(copy, '/');
	if (!separator || separator == copy)
		return 0;
	*separator = '\0';
	for (cursor = copy + 1; *cursor; cursor++) {
		if (*cursor == '/') {
			*cursor = '\0';
			if (mkdir(copy, 0700) != 0 && errno != EEXIST)
				return -1;
			*cursor = '/';
		}
	}
	if (mkdir(copy, 0700) != 0 && errno != EEXIST)
		return -1;
	return 0;
}

static int valid_direction(const char *direction)
{
	return direction &&
		(strcmp(direction, "incoming") == 0 ||
		 strcmp(direction, "outgoing") == 0);
}

static int valid_result(const char *result)
{
	return !result || !result[0] ||
		strcmp(result, "completed") == 0 ||
		strcmp(result, "missed") == 0 ||
		strcmp(result, "failed") == 0;
}

static int id_exists(struct json_object *history, const char *candidate)
{
	size_t count;
	size_t i;

	if (!history)
		return 0;
	count = json_object_array_length(history);
	for (i = 0; i < count; i++) {
		struct json_object *item = json_object_array_get_idx(history, i);
		struct json_object *value = NULL;
		if (item && json_object_is_type(item, json_type_object) &&
		    json_object_object_get_ex(item, "id", &value) &&
		    json_object_is_type(value, json_type_string) &&
		    strcmp(json_object_get_string(value), candidate) == 0)
			return 1;
	}
	return 0;
}

static void generate_entry_id(uint64_t started_at, struct json_object *existing,
			      char out[48])
{
	static uint64_t fallback_counter = 0;
	unsigned attempt;

	for (attempt = 0; attempt < 8U; attempt++) {
		uint64_t entropy = 0;
		int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
		int got_rand = 0;
		if (fd >= 0) {
			ssize_t n = read(fd, &entropy, sizeof(entropy));
			(void)close(fd);
			if (n == (ssize_t)sizeof(entropy))
				got_rand = 1;
		}
		if (!got_rand) {
			struct timespec ts = { 0 };
			(void)clock_gettime(CLOCK_MONOTONIC, &ts);
			fallback_counter++;
			entropy = ((uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec) ^
				((uint64_t)getpid() << 32) ^
				(fallback_counter * 0x9e3779b97f4a7c15ULL);
		}
		(void)snprintf(out, 48, "%" PRIu64 "-%016" PRIx64, started_at, entropy);
		if (!id_exists(existing, out))
			return;
	}
	fallback_counter++;
	(void)snprintf(out, 48, "%" PRIu64 "-%016" PRIx64, started_at,
		((uint64_t)getpid() << 32) ^ fallback_counter);
}

struct json_object *qmodem_voip_call_history_load(const char *path)
{
	struct stat st;
	struct json_object *history;

	if (!path || !path[0])
		return NULL;
	if (stat(path, &st) != 0) {
		if (errno == ENOENT)
			return empty_history();
		return NULL;
	}
	history = json_object_from_file(path);
	if (!history)
		return NULL;
	if (!json_object_is_type(history, json_type_array)) {
		json_object_put(history);
		return NULL;
	}
	return history;
}

static int write_all(int descriptor, const char *value, size_t length)
{
	while (length) {
		ssize_t written = write(descriptor, value, length);
		if (written < 0 && errno == EINTR)
			continue;
		if (written <= 0)
			return -1;
		value += written;
		length -= (size_t)written;
	}
	return 0;
}

static int write_history(const char *path, struct json_object *history)
{
	const char *serialized;
	char temporary[256];
	char directory[256];
	char *separator;
	int descriptor;
	int directory_descriptor;
	int result = -1;

	if (!path || !history || strlen(path) + 12U >= sizeof(temporary))
		return -1;
	if (ensure_parent_dir(path) != 0)
		return -1;
	(void)snprintf(temporary, sizeof(temporary), "%s.XXXXXX", path);
	descriptor = mkstemp(temporary);
	if (descriptor < 0)
		return -1;
	serialized = json_object_to_json_string_ext(history,
		JSON_C_TO_STRING_PLAIN);
	if (!serialized ||
	    fchmod(descriptor, S_IRUSR | S_IWUSR) != 0 ||
	    write_all(descriptor, serialized, strlen(serialized)) != 0 ||
	    write_all(descriptor, "\n", 1) != 0 || fsync(descriptor) != 0) {
		(void)close(descriptor);
		(void)unlink(temporary);
		return -1;
	}
	if (close(descriptor) != 0) {
		(void)unlink(temporary);
		return -1;
	}
	if (rename(temporary, path) != 0) {
		(void)unlink(temporary);
		return -1;
	}

	(void)snprintf(directory, sizeof(directory), "%s", path);
	separator = strrchr(directory, '/');
	if (separator) {
		if (separator == directory)
			separator[1] = '\0';
		else
			*separator = '\0';
		directory_descriptor = open(directory, O_RDONLY);
		if (directory_descriptor >= 0) {
			(void)fsync(directory_descriptor);
			(void)close(directory_descriptor);
		}
	}
	result = 0;
	return result;
}

static int entry_matches(struct json_object *item,
			 const struct qmodem_voip_call_history_match *match)
{
	struct json_object *value = NULL;
	const char *remote;

	if (!item || !json_object_is_type(item, json_type_object))
		return 0;
	if (match->id && match->id[0]) {
		return json_object_object_get_ex(item, "id", &value) &&
			json_object_is_type(value, json_type_string) &&
			strcmp(json_object_get_string(value), match->id) == 0;
	}
	if (!json_object_object_get_ex(item, "started_at", &value) ||
	    !json_object_is_type(value, json_type_int) ||
	    json_object_get_int64(value) != match->started_at)
		return 0;
	if (!json_object_object_get_ex(item, "ended_at", &value) ||
	    !json_object_is_type(value, json_type_int) ||
	    json_object_get_int64(value) != match->ended_at)
		return 0;
	if (!json_object_object_get_ex(item, "direction", &value) ||
	    !json_object_is_type(value, json_type_string) ||
	    strcmp(json_object_get_string(value), match->direction) != 0)
		return 0;
	remote = "";
	if (json_object_object_get_ex(item, "remote_number", &value)) {
		if (!json_object_is_type(value, json_type_string))
			return 0;
		remote = json_object_get_string(value);
	}
	if (strcmp(remote, match->remote_number) != 0)
		return 0;
	if (match->has_duration_seconds) {
		if (!json_object_object_get_ex(item, "duration_seconds", &value) ||
		    !json_object_is_type(value, json_type_int) ||
		    json_object_get_int64(value) != match->duration_seconds)
			return 0;
	}
	if (match->result && match->result[0]) {
		if (!json_object_object_get_ex(item, "result", &value) ||
		    !json_object_is_type(value, json_type_string) ||
		    strcmp(json_object_get_string(value), match->result) != 0)
			return 0;
	}
	if (match->has_caller_id_withheld) {
		if (!json_object_object_get_ex(item, "caller_id_withheld", &value) ||
		    !json_object_is_type(value, json_type_boolean) ||
		    (json_object_get_boolean(value) ? 1 : 0) != (match->caller_id_withheld ? 1 : 0))
			return 0;
	}
	return 1;
}

int qmodem_voip_call_history_append(const char *path,
				    const struct qmodem_voip_completed_call *call)
{
	struct json_object *old_history;
	struct json_object *new_history;
	struct json_object *entry;
	char entry_id[48];
	size_t count;
	size_t i;
	int incoming;
	int result = -1;

	if (!path || !call || !call->started_at)
		return -1;
	old_history = qmodem_voip_call_history_load(path);
	if (!old_history)
		return -1;
	new_history = empty_history();
	entry = json_object_new_object();
	if (!new_history || !entry)
		goto out;
	generate_entry_id((uint64_t)call->started_at, old_history, entry_id);
	incoming = call->origin == QMODEM_VOIP_ENDPOINT_CELLULAR;
	json_object_object_add(entry, "id", json_object_new_string(entry_id));
	json_object_object_add(entry, "started_at",
		json_object_new_int64((int64_t)call->started_at));
	json_object_object_add(entry, "ended_at",
		json_object_new_int64((int64_t)call->ended_at));
	json_object_object_add(entry, "duration_seconds",
		json_object_new_int64((int64_t)call->duration_seconds));
	json_object_object_add(entry, "direction",
		json_object_new_string(incoming ? "incoming" : "outgoing"));
	json_object_object_add(entry, "result", json_object_new_string(
		incoming && !call->was_active ? "missed" :
		(call->was_active ? "completed" : "failed")));
	json_object_object_add(entry, "missed",
		json_object_new_boolean(incoming && !call->was_active));
	json_object_object_add(entry, "caller_id_withheld",
		json_object_new_boolean(call->caller_id_withheld));
	json_object_object_add(entry, "number_present",
		json_object_new_boolean(call->number[0] != '\0'));
	json_object_object_add(entry, "remote_number",
		json_object_new_string(call->caller_id_withheld ? "" : call->number));
	json_object_array_add(new_history, entry);
	entry = NULL;
	count = json_object_array_length(old_history);
	if (count >= QMODEM_VOIP_CALL_HISTORY_LIMIT)
		count = QMODEM_VOIP_CALL_HISTORY_LIMIT - 1U;
	for (i = 0; i < count; i++) {
		struct json_object *item = json_object_array_get_idx(old_history, i);
		if (item)
			json_object_array_add(new_history, json_object_get(item));
	}
	result = write_history(path, new_history);
out:
	if (entry)
		json_object_put(entry);
	if (new_history)
		json_object_put(new_history);
	json_object_put(old_history);
	return result;
}

int qmodem_voip_call_history_delete(const char *path,
				    const struct qmodem_voip_call_history_match *match,
				    size_t *remaining_out)
{
	struct stat st;
	struct json_object *old_history;
	struct json_object *new_history;
	size_t count;
	size_t i;
	int removed = 0;
	int result = -1;

	if (!path || !path[0] || !match)
		return -2;
	if (!(match->id && match->id[0])) {
		if (!match->has_started_at || match->started_at < 0 ||
		    !match->has_ended_at || match->ended_at < 0 ||
		    !valid_direction(match->direction) ||
		    !match->has_remote_number || !match->remote_number)
			return -2;
		if (match->has_duration_seconds && match->duration_seconds < 0)
			return -2;
		if (!valid_result(match->result))
			return -2;
	}
	if (stat(path, &st) != 0) {
		if (errno == ENOENT) {
			if (remaining_out)
				*remaining_out = 0;
			return 0;
		}
		return -1;
	}
	old_history = qmodem_voip_call_history_load(path);
	if (!old_history)
		return -1;
	new_history = empty_history();
	if (!new_history) {
		json_object_put(old_history);
		return -1;
	}
	count = json_object_array_length(old_history);
	for (i = 0; i < count; i++) {
		struct json_object *item = json_object_array_get_idx(old_history, i);
		if (!removed && entry_matches(item, match)) {
			removed = 1;
			continue;
		}
		if (item)
			json_object_array_add(new_history, json_object_get(item));
	}
	if (!removed) {
		if (remaining_out)
			*remaining_out = count;
		result = 0;
		goto out;
	}
	if (write_history(path, new_history) == 0) {
		if (remaining_out)
			*remaining_out = json_object_array_length(new_history);
		result = 1;
	}
out:
	json_object_put(new_history);
	json_object_put(old_history);
	return result;
}

int qmodem_voip_call_history_clear(const char *path, size_t *cleared_out)
{
	struct json_object *old_history;
	struct json_object *empty;
	size_t count = 0;
	int result;

	if (!path || !path[0])
		return -1;
	old_history = qmodem_voip_call_history_load(path);
	if (old_history) {
		count = json_object_array_length(old_history);
		json_object_put(old_history);
	}
	empty = empty_history();
	if (!empty)
		return -1;
	result = write_history(path, empty);
	json_object_put(empty);
	if (result == 0 && cleared_out)
		*cleared_out = count;
	return result;
}
