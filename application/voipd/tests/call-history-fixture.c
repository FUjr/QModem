#include "../src/call_history.h"

#include <assert.h>
#include <json-c/json.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

static void write_raw(const char *path, const char *text)
{
	FILE *f = fopen(path, "w");
	assert(f != NULL);
	assert(fputs(text, f) >= 0);
	assert(fclose(f) == 0);
}

int main(int argc, char **argv)
{
	struct qmodem_voip_completed_call call = { 0 };
	struct qmodem_voip_call_history_match match = { 0 };
	struct json_object *history;
	struct json_object *entry;
	struct json_object *value;
	struct stat st;
	char id1[64] = { 0 };
	char id2[64] = { 0 };
	char nested_path[256];
	char legacy_path[256];
	char corrupt_path[256];
	char missing_path[256];
	size_t remaining = 99;
	size_t cleared = 99;

	assert(argc == 2);
	(void)snprintf(nested_path, sizeof(nested_path), "%s.nested/sub/dir/history.json", argv[1]);
	(void)snprintf(legacy_path, sizeof(legacy_path), "%s.legacy.json", argv[1]);
	(void)snprintf(corrupt_path, sizeof(corrupt_path), "%s.corrupt.json", argv[1]);
	(void)snprintf(missing_path, sizeof(missing_path), "%s.missing.json", argv[1]);

	/* 1. Missing file delete returns 0 without creating file */
	match.id = "does-not-exist";
	assert(qmodem_voip_call_history_delete(missing_path, &match, &remaining) == 0);
	assert(remaining == 0);
	assert(stat(missing_path, &st) != 0);

	/* 2. Invalid selector returns -2 */
	memset(&match, 0, sizeof(match));
	assert(qmodem_voip_call_history_delete(argv[1], &match, &remaining) == -2);

	/* 3. Two identical calls in the same second get distinct unique ids */
	call.started_at = 1798521028;
	call.ended_at = 1798521028;
	call.origin = QMODEM_VOIP_ENDPOINT_CELLULAR;
	call.caller_id_withheld = 1;
	call.number[0] = '\0';
	assert(qmodem_voip_call_history_append(argv[1], &call) == 0);
	assert(qmodem_voip_call_history_append(argv[1], &call) == 0);

	history = qmodem_voip_call_history_load(argv[1]);
	assert(history != NULL);
	assert(json_object_array_length(history) == 2);
	entry = json_object_array_get_idx(history, 0);
	assert(json_object_object_get_ex(entry, "id", &value));
	(void)snprintf(id1, sizeof(id1), "%s", json_object_get_string(value));
	assert(json_object_object_get_ex(entry, "missed", &value));
	assert(json_object_get_boolean(value));
	entry = json_object_array_get_idx(history, 1);
	assert(json_object_object_get_ex(entry, "id", &value));
	(void)snprintf(id2, sizeof(id2), "%s", json_object_get_string(value));
	assert(id1[0] != '\0' && id2[0] != '\0' && strcmp(id1, id2) != 0);
	json_object_put(history);

	/* 4. Unmatched id must NOT fall back to matching composite fields */
	memset(&match, 0, sizeof(match));
	match.id = "1798521028-deadbeefdeadbeef";
	match.has_started_at = 1;
	match.started_at = 1798521028;
	match.has_ended_at = 1;
	match.ended_at = 1798521028;
	match.direction = "incoming";
	match.has_remote_number = 1;
	match.remote_number = "";
	assert(qmodem_voip_call_history_delete(argv[1], &match, &remaining) == 0);
	assert(remaining == 2);

	/* 5. Delete strictly by id removes only that exact duplicate */
	memset(&match, 0, sizeof(match));
	match.id = id1;
	assert(qmodem_voip_call_history_delete(argv[1], &match, &remaining) == 1);
	assert(remaining == 1);
	assert(stat(argv[1], &st) == 0 && (st.st_mode & 0777) == 0600);
	history = qmodem_voip_call_history_load(argv[1]);
	assert(json_object_array_length(history) == 1);
	entry = json_object_array_get_idx(history, 0);
	assert(json_object_object_get_ex(entry, "id", &value));
	assert(strcmp(json_object_get_string(value), id2) == 0);
	json_object_put(history);

	/* Repeating same id returns not_found (0) */
	assert(qmodem_voip_call_history_delete(argv[1], &match, &remaining) == 0);
	assert(remaining == 1);

	/* 6. Post-Y2038 int64 timestamp append & composite check */
	memset(&call, 0, sizeof(call));
	call.started_at = (time_t)2200000000LL;
	call.ended_at = (time_t)2200000020LL;
	call.duration_seconds = 12;
	call.origin = QMODEM_VOIP_ENDPOINT_BROWSER;
	call.was_active = 1;
	strcpy(call.number, "15500001234");
	assert(qmodem_voip_call_history_append(argv[1], &call) == 0);
	history = qmodem_voip_call_history_load(argv[1]);
	assert(json_object_array_length(history) == 2);
	entry = json_object_array_get_idx(history, 0);
	assert(json_object_object_get_ex(entry, "result", &value));
	assert(strcmp(json_object_get_string(value), "completed") == 0);
	json_object_put(history);

	/* 7. Legacy entries without id: composite delete removes first duplicate only */
	write_raw(legacy_path,
		"[{\"started_at\":2200000000,\"ended_at\":2200000000,\"duration_seconds\":0,\"direction\":\"incoming\",\"result\":\"missed\",\"missed\":true,\"caller_id_withheld\":true,\"number_present\":false,\"remote_number\":\"\"},"
		"{\"started_at\":2200000000,\"ended_at\":2200000000,\"duration_seconds\":0,\"direction\":\"incoming\",\"result\":\"missed\",\"missed\":true,\"caller_id_withheld\":true,\"number_present\":false,\"remote_number\":\"\"}]\n");
	memset(&match, 0, sizeof(match));
	match.has_started_at = 1;
	match.started_at = 2200000000LL;
	match.has_ended_at = 1;
	match.ended_at = 2200000000LL;
	match.direction = "incoming";
	match.has_remote_number = 1;
	match.remote_number = "";
	match.has_duration_seconds = 1;
	match.duration_seconds = 0;
	match.result = "missed";
	match.has_caller_id_withheld = 1;
	match.caller_id_withheld = 1;
	assert(qmodem_voip_call_history_delete(legacy_path, &match, &remaining) == 1);
	assert(remaining == 1);
	assert(qmodem_voip_call_history_delete(legacy_path, &match, &remaining) == 1);
	assert(remaining == 0);
	assert(qmodem_voip_call_history_delete(legacy_path, &match, &remaining) == 0);

	/* 8. Corrupt JSON fails delete (-1) without overwriting, but clear recovers */
	write_raw(corrupt_path, "{broken-json");
	memset(&match, 0, sizeof(match));
	match.id = "any";
	assert(qmodem_voip_call_history_delete(corrupt_path, &match, &remaining) == -1);
	assert(qmodem_voip_call_history_clear(corrupt_path, &cleared) == 0);
	assert(cleared == 0);
	history = qmodem_voip_call_history_load(corrupt_path);
	assert(history != NULL && json_object_array_length(history) == 0);
	json_object_put(history);

	/* 9. Clear populated file reports deleted count and writes 0600 [] */
	assert(qmodem_voip_call_history_clear(argv[1], &cleared) == 0);
	assert(cleared == 2);
	assert(stat(argv[1], &st) == 0 && (st.st_mode & 0777) == 0600);
	history = qmodem_voip_call_history_load(argv[1]);
	assert(history != NULL && json_object_array_length(history) == 0);
	json_object_put(history);

	/* 10. Clear on missing nested parent directory creates dir (0700) and succeeds */
	assert(qmodem_voip_call_history_clear(nested_path, &cleared) == 0);
	assert(cleared == 0);
	assert(stat(nested_path, &st) == 0 && (st.st_mode & 0777) == 0600);
	return 0;
}
