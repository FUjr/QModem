#ifndef QMODEM_VOIP_CALL_HISTORY_H
#define QMODEM_VOIP_CALL_HISTORY_H

#include "call_state.h"

#include <json-c/json.h>
#include <stddef.h>
#include <stdint.h>

#define QMODEM_VOIP_CALL_HISTORY_PATH "/var/lib/qmodem_voip/call-history.json"
#define QMODEM_VOIP_CALL_HISTORY_LIMIT 100U

struct qmodem_voip_call_history_match {
	const char *id;            /* Primary unique key when non-NULL && id[0] */
	int has_started_at;
	int64_t started_at;
	int has_ended_at;
	int64_t ended_at;
	const char *direction;     /* "incoming" | "outgoing" */
	int has_remote_number;
	const char *remote_number; /* "" valid for withheld/unknown */
	int has_duration_seconds;
	int64_t duration_seconds;
	const char *result;        /* optional: "completed"|"missed"|"failed" */
	int has_caller_id_withheld;
	int caller_id_withheld;
};

int qmodem_voip_call_history_append(const char *path,
				    const struct qmodem_voip_completed_call *call);
struct json_object *qmodem_voip_call_history_load(const char *path);
int qmodem_voip_call_history_delete(const char *path,
				    const struct qmodem_voip_call_history_match *match,
				    size_t *remaining_out);
int qmodem_voip_call_history_clear(const char *path, size_t *cleared_out);

#endif
