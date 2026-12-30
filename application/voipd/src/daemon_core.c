#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include "daemon_core.h"
#include "call_history.h"
#include "media_serial.h"

#include <errno.h>
#include <fcntl.h>
#include <libubox/blobmsg_json.h>
#include <libubox/uloop.h>
#include <libubus.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <syslog.h>
#include <sys/file.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define AT_ADAPTER "/usr/lib/qmodem_voip/at_daemon_adapter.sh"
#define SAFETY_HELPER "/usr/sbin/qmodem_voip_modem_safety"
#define SAFETY_JOURNAL "/var/lib/qmodem_voip/modem-safety.journal"
#define UCI_PROGRAM "/sbin/uci"
#define QMODEM_VOIP_ACTIVATION_ATTEMPTS 18
#define QMODEM_VOIP_ACTIVATION_RETRY_MS 10000

struct qmodem_voip_context qmodem_voip_ctxt;

enum {
	PARAM_ENDPOINT,
	PARAM_NUMBER,
	PARAM_ORIGIN,
	PARAM_USERNAME,
	PARAM_DIGIT,
	PARAM_MAX
};

static const struct blobmsg_policy action_policy[PARAM_MAX] = {
	[PARAM_ENDPOINT] = { .name = "endpoint", .type = BLOBMSG_TYPE_STRING },
	[PARAM_NUMBER] = { .name = "number", .type = BLOBMSG_TYPE_STRING },
	[PARAM_ORIGIN] = { .name = "origin", .type = BLOBMSG_TYPE_STRING },
	[PARAM_USERNAME] = { .name = "username", .type = BLOBMSG_TYPE_STRING },
	[PARAM_DIGIT] = { .name = "digit", .type = BLOBMSG_TYPE_STRING }
};

const struct blobmsg_policy qmodem_voip_media_token_policy[QMODEM_VOIP_MEDIA_TOKEN_MAX] = {
	[QMODEM_VOIP_MEDIA_SESSION_ID] = { .name = "session_id", .type = BLOBMSG_TYPE_STRING },
	[QMODEM_VOIP_MEDIA_CALL_REVISION] = { .name = "call_revision", .type = BLOBMSG_TYPE_UNSPEC },
	[QMODEM_VOIP_MEDIA_HTTPS_ORIGIN] = { .name = "https_origin", .type = BLOBMSG_TYPE_STRING }
};

const struct blobmsg_policy qmodem_voip_socket_session_policy[QMODEM_VOIP_SOCKET_SESSION_PARAM_MAX] = {
	[QMODEM_VOIP_SOCKET_SESSION_CALL_REVISION] = { .name = "call_revision",
		.type = BLOBMSG_TYPE_UNSPEC }
};

const struct blobmsg_policy qmodem_voip_rtp_policy[QMODEM_VOIP_RTP_PARAM_MAX] = {
	[QMODEM_VOIP_RTP_PARAM_ADDRESS] = { .name = "address", .type = BLOBMSG_TYPE_STRING },
	[QMODEM_VOIP_RTP_PARAM_PORT] = { .name = "port", .type = BLOBMSG_TYPE_INT32 },
	[QMODEM_VOIP_RTP_PARAM_PAYLOAD_TYPE] = { .name = "payload_type", .type = BLOBMSG_TYPE_INT32 },
	[QMODEM_VOIP_RTP_PARAM_SESSION_ID] = { .name = "session_id", .type = BLOBMSG_TYPE_UNSPEC }
};

static int wait_program_status(pid_t child)
{
	int status;
	while (waitpid(child, &status, 0) < 0) {
		if (errno != EINTR)
			return -1;
	}
	return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

static int wait_program(pid_t child)
{
	return wait_program_status(child) == 0 ? 0 : -1;
}

static int resolve_at_port(char port[QMODEM_VOIP_AT_PORT_SIZE])
{
	int pipe_fd[2];
	pid_t child;
	size_t total = 0;
	ssize_t length;
	int wait_rc;
	if (pipe2(pipe_fd, O_CLOEXEC) != 0)
		return -1;
	child = fork();
	if (child < 0) {
		close(pipe_fd[0]);
		close(pipe_fd[1]);
		return -1;
	}
	if (child == 0) {
		close(pipe_fd[0]);
		if (dup2(pipe_fd[1], STDOUT_FILENO) < 0)
			_exit(127);
		if (pipe_fd[1] > STDOUT_FILENO)
			close(pipe_fd[1]);
		execl(AT_ADAPTER, AT_ADAPTER, "endpoint", (char *)NULL);
		_exit(127);
	}
	close(pipe_fd[1]);
	while (total < QMODEM_VOIP_AT_PORT_SIZE - 1U) {
		length = read(pipe_fd[0], port + total,
			      QMODEM_VOIP_AT_PORT_SIZE - 1U - total);
		if (length < 0 && errno == EINTR)
			continue;
		if (length <= 0)
			break;
		total += (size_t)length;
	}
	close(pipe_fd[0]);
	wait_rc = wait_program(child);
	if (wait_rc != 0 || total == 0)
		return -1;
	port[total] = '\0';
	while (total > 0 && (port[total - 1] == '\n' || port[total - 1] == '\r'))
		port[--total] = '\0';
	return total > 0 ? 0 : -1;
}

static int refresh_live_at_port(struct qmodem_voip_context *app,
				char out_port[QMODEM_VOIP_AT_PORT_SIZE])
{
	char port[QMODEM_VOIP_AT_PORT_SIZE];
	if (resolve_at_port(port) != 0)
		return -1;
	if (app) {
		(void)snprintf(app->media.at_port, sizeof(app->media.at_port), "%s", port);
		if (!app->media.serial.thread_started)
			(void)setenv("QMODEM_VOIP_AT_PORT", port, 1);
	}
	if (out_port)
		(void)snprintf(out_port, QMODEM_VOIP_AT_PORT_SIZE, "%s", port);
	return 0;
}

static int run_at(const char *command)
{
	char port[QMODEM_VOIP_AT_PORT_SIZE];
	pid_t child;
	if (refresh_live_at_port(&qmodem_voip_ctxt, port) != 0 ||
	    qmodem_voip_call_select_at_port(&qmodem_voip_ctxt.call, port) < 0)
		return -1;
	child = fork();
	if (child < 0)
		return -1;
	if (child == 0) {
		execl(AT_ADAPTER, AT_ADAPTER, "at", command, (char *)NULL);
		_exit(127);
	}
	return wait_program_status(child);
}

static int run_safety(const char *action, int quiet)
{
	pid_t child = fork();
	if (child < 0)
		return -1;
	if (child == 0) {
		if (quiet) {
			int null_fd = open("/dev/null", O_WRONLY);
			if (null_fd < 0 || dup2(null_fd, STDOUT_FILENO) < 0 ||
			    dup2(null_fd, STDERR_FILENO) < 0)
				_exit(127);
			if (null_fd > STDERR_FILENO)
				close(null_fd);
		}
		execl(SAFETY_HELPER, SAFETY_HELPER, action, (char *)NULL);
		_exit(127);
	}
	return wait_program(child);
}

static void serial_arm_process_done(struct uloop_process *process, int status)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	(void)process;
	if (app->serial_arm_process_generation != app->serial_active_generation ||
	    app->call.state != QMODEM_VOIP_ACTIVE)
		return;
	/* QPCMV must be armed before ATD/ATA. Reopening the tty after the
	 * call becomes active tears down the modem's live RX stream; keep the
	 * existing fd and let the pre-call recovery own stream setup. */
	if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) {
		app->call.state = QMODEM_VOIP_FAULT;
		qmodem_voip_call_touch(&app->call);
		qmodem_voip_publish_event(&app->call, "fault", app);
	} else {
		/* The timer retries only while attempts is in [1, 3]. */
		app->serial_active_arm_attempts = 4;
	}
}

static int start_serial_arm(struct qmodem_voip_context *app)
{
	pid_t child;
	if (app->serial_arm_process.pending)
		return 0;
	child = fork();
	if (child < 0)
		return -1;
	if (child == 0) {
		int null_fd = open("/dev/null", O_WRONLY);
		if (null_fd < 0 || dup2(null_fd, STDOUT_FILENO) < 0 ||
		    dup2(null_fd, STDERR_FILENO) < 0)
			_exit(127);
		if (null_fd > STDERR_FILENO)
			close(null_fd);
		execl(SAFETY_HELPER, SAFETY_HELPER, "arm", (char *)NULL);
		_exit(127);
	}
	app->serial_arm_process.cb = serial_arm_process_done;
	app->serial_arm_process.pid = child;
	app->serial_arm_process_generation = app->serial_active_generation;
	if (uloop_process_add(&app->serial_arm_process) != 0)
		return -1;
	app->serial_active_arm_attempts++;
	return 0;
}

static int journal_enabled(void)
{
	char line[128];
	FILE *file = fopen(qmodem_voip_ctxt.journal_path[0] ? qmodem_voip_ctxt.journal_path : SAFETY_JOURNAL, "r");
	if (!file)
		return 0;
	while (fgets(line, sizeof(line), file))
		if (strcmp(line, "phase=enabled\n") == 0 || strcmp(line, "phase=enabled\r\n") == 0) {
			fclose(file);
			return 1;
		}
	fclose(file);
	return 0;
}

static int commit_application_config(void)
{
	pid_t child = fork();
	if (child < 0)
		return -1;
	if (child == 0) {
		char *const arguments[] = { "uci", "commit", "qmodem_voip", NULL };
		execv(UCI_PROGRAM, arguments);
		_exit(127);
	}
	return wait_program(child);
}

static int set_application_enabled(int enabled)
{
	pid_t child = fork();
	if (child < 0)
		return -1;
	if (child == 0) {
		char option[160];
		snprintf(option,sizeof(option),"qmodem_voip.%s.enabled=%d",qmodem_voip_ctxt.group[0] ? qmodem_voip_ctxt.group : "main",enabled);
		char *const arguments[] = { "uci", "set", option, NULL };
		execv(UCI_PROGRAM, arguments);
		_exit(127);
	}
	if (wait_program(child) != 0)
		return -1;
	return commit_application_config();
}

static void extract_at_error_detail(const char *response, char *out, size_t out_size)
{
	const char *p = response;
	if (!out || out_size == 0)
		return;
	out[0] = '\0';
	if (!p || !p[0])
		return;
	while (*p) {
		const char *line = p;
		const char *eol = strpbrk(p, "\r\n");
		size_t len = eol ? (size_t)(eol - line) : strlen(line);
		while (len > 0 && (*line == ' ' || *line == '\t')) {
			line++;
			len--;
		}
		while (len > 0 && (line[len - 1] == ' ' || line[len - 1] == '\t'))
			len--;
		if (len >= 11 &&
		    (strncmp(line, "+CME ERROR:", 11) == 0 ||
		     strncmp(line, "+CMS ERROR:", 11) == 0)) {
			if (len >= out_size)
				len = out_size - 1U;
			memcpy(out, line, len);
			out[len] = '\0';
			return;
		}
		if (!eol)
			break;
		p = eol + 1;
	}
}

static void sync_at_data(struct ubus_request *request, int type,
			 struct blob_attr *message)
{
	struct qmodem_voip_sync_at_result *res = request->priv;
	static const struct blobmsg_policy policy[] = {
		{ .name = "status", .type = BLOBMSG_TYPE_STRING },
		{ .name = "end_flag_matched", .type = BLOBMSG_TYPE_STRING },
		{ .name = "response", .type = BLOBMSG_TYPE_STRING }
	};
	struct blob_attr *values[ARRAY_SIZE(policy)] = { 0 };
	const char *status;
	const char *end_flag;
	const char *response;
	(void)type;
	if (!message || !res)
		return;
	blobmsg_parse(policy, ARRAY_SIZE(policy), values, blob_data(message),
		      blob_len(message));
	status = values[0] ? blobmsg_get_string(values[0]) : NULL;
	end_flag = values[1] ? blobmsg_get_string(values[1]) : NULL;
	response = values[2] ? blobmsg_get_string(values[2]) : NULL;
	res->transport_ok = qmodem_voip_at_direct_reply_ok(status);
	res->terminal_ok = qmodem_voip_at_direct_terminal_ok(status, end_flag);
	if (end_flag && end_flag[0])
		(void)snprintf(res->end_flag, sizeof(res->end_flag), "%s", end_flag);
	if (res->transport_ok && !res->terminal_ok)
		extract_at_error_detail(response, res->detail, sizeof(res->detail));
}

static int run_at_direct_sync(struct qmodem_voip_context *context, const char *command)
{
	struct blob_buf buffer = { 0 };
	struct qmodem_voip_sync_at_result res;
	int rc;
	memset(&res, 0, sizeof(res));
	if (!context || !context->ubus ||
	    !qmodem_voip_at_direct_ready(&context->idle_at, context->call.at_port))
		return -1;
	blob_buf_init(&buffer, 0);
	blobmsg_add_string(&buffer, "at_port", context->idle_at.port);
	blobmsg_add_string(&buffer, "at_cmd", command);
	rc = ubus_invoke(context->ubus, context->idle_at.object, "sendat",
			 buffer.head, sync_at_data, &res, 5000);
	blob_buf_free(&buffer);
	if (rc == 0 && res.transport_ok && res.terminal_ok)
		return 0;
	if (rc == 0 && res.transport_ok && !res.terminal_ok) {
		const char *msg = res.detail[0] ? res.detail :
			(res.end_flag[0] ? res.end_flag : "ERROR");
		context->command_rejected = 1;
		(void)snprintf(context->last_at_error, sizeof(context->last_at_error),
			       "%s", msg);
		return -2;
	}
	qmodem_voip_at_direct_reset(&context->idle_at);
	return -1;
}

static void abort_async_at(struct qmodem_voip_context *app, int reset_cache)
{
	if (!app)
		return;
	if (app->idle_at.pending && app->ubus)
		ubus_abort_request(app->ubus, &app->idle_at_request);
	if (reset_cache)
		qmodem_voip_at_direct_reset(&app->idle_at);
	else
		qmodem_voip_at_direct_cancel(&app->idle_at);
}

struct dtmf_cmd_capture {
	char cmd[16];
	int set;
};

static void capture_dtmf_cmd(const char *command, void *opaque)
{
	struct dtmf_cmd_capture *cap = opaque;
	if (!cap || !command)
		return;
	(void)snprintf(cap->cmd, sizeof(cap->cmd), "%s", command);
	cap->set = 1;
}

static void dtmf_at_data(struct ubus_request *request, int type,
			 struct blob_attr *message)
{
	struct qmodem_voip_context *app = request->priv;
	struct ubus_request proxy;
	if (!app)
		return;
	memset(&proxy, 0, sizeof(proxy));
	proxy.priv = &app->dtmf_result;
	sync_at_data(&proxy, type, message);
}

void qmodem_voip_cancel_pending_dtmf(struct qmodem_voip_context *app,
				     int status, const char *error,
				     const char *message)
{
	if (!app || !app->dtmf_pending)
		return;
	app->dtmf_pending = 0;
	uloop_timeout_cancel(&app->dtmf_timeout);
	app->dtmf_at_request.data_cb = NULL;
	app->dtmf_at_request.complete_cb = NULL;
	app->dtmf_at_request.priv = NULL;
	if (app->ubus) {
		ubus_abort_request(app->ubus, &app->dtmf_at_request);
		(void)qmodem_voip_reply_status(app->ubus, &app->dtmf_ubus_req,
					       status, error, message);
		ubus_complete_deferred_request(app->ubus, &app->dtmf_ubus_req,
					       status);
	}
}

static void dtmf_timeout_cb(struct uloop_timeout *timeout)
{
	struct qmodem_voip_context *app =
		container_of(timeout, struct qmodem_voip_context, dtmf_timeout);
	if (!app->dtmf_pending)
		return;
	if (!app->idle_at.pending)
		qmodem_voip_at_direct_reset(&app->idle_at);
	qmodem_voip_cancel_pending_dtmf(app, UBUS_STATUS_UNKNOWN_ERROR,
					"at_failed", "DTMF command timed out");
}

static void dtmf_at_complete(struct ubus_request *request, int ret)
{
	struct qmodem_voip_context *app = request->priv;
	const char *msg;
	if (!app || !app->dtmf_pending)
		return;
	app->dtmf_pending = 0;
	uloop_timeout_cancel(&app->dtmf_timeout);
	app->dtmf_at_request.data_cb = NULL;
	app->dtmf_at_request.complete_cb = NULL;
	app->dtmf_at_request.priv = NULL;
	if (ret == 0 && app->dtmf_result.transport_ok && app->dtmf_result.terminal_ok) {
		(void)qmodem_voip_reply_ok_snapshot(app->ubus, &app->dtmf_ubus_req);
		ubus_complete_deferred_request(app->ubus, &app->dtmf_ubus_req,
					       UBUS_STATUS_OK);
		return;
	}
	if ((ret != 0 || !app->dtmf_result.transport_ok) && !app->idle_at.pending)
		qmodem_voip_at_direct_reset(&app->idle_at);
	msg = app->dtmf_result.detail[0] ? app->dtmf_result.detail :
		(app->dtmf_result.end_flag[0] ? app->dtmf_result.end_flag :
		 (app->dtmf_result.transport_ok ? "DTMF command rejected" :
		  "DTMF command failed"));
	(void)qmodem_voip_reply_status(app->ubus, &app->dtmf_ubus_req,
				       UBUS_STATUS_UNKNOWN_ERROR, "at_failed", msg);
	ubus_complete_deferred_request(app->ubus, &app->dtmf_ubus_req,
				       UBUS_STATUS_UNKNOWN_ERROR);
}

static int qscan_lock_active(const char *modem_id)
{
	char path[128];
	int fd;
	int held = 0;
	if (!modem_id || !modem_id[0])
		return 0;
	if (snprintf(path, sizeof(path), "/tmp/qmodem_qscan_%s.lock", modem_id) >=
	    (int)sizeof(path))
		return 0;
	fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		return 0;
	if (flock(fd, LOCK_SH | LOCK_NB) != 0)
		held = (errno == EWOULDBLOCK || errno == EAGAIN);
	else
		(void)flock(fd, LOCK_UN);
	(void)close(fd);
	return held;
}

void qmodem_voip_issue_at(const char *command, void *opaque)
{
	struct qmodem_voip_context *context = opaque;
	uint32_t object;
	int rc;
	if (context && context->idle_at.pending) {
		abort_async_at(context, 0);
		if (context->call.state != QMODEM_VOIP_RECOVERING) {
			context->call.reconcile_pending = 0;
			context->call.reconcile_command_id = 0;
			context->call.idle_poll = 0;
		}
	}
	rc = run_at_direct_sync(context, command);
	if (rc == 0)
		return;
	if (rc == -2) {
		context->command_failed = 1;
		context->command_rejected = 1;
		return;
	}
	rc = run_at(command);
	if (rc == 0) {
		if (context && context->ubus && !context->idle_at.pending &&
		    ubus_lookup_id(context->ubus, "at-daemon", &object) == 0)
			qmodem_voip_at_direct_learn(&context->idle_at,
						    context->call.at_port, object);
		return;
	}
	if (rc == 2) {
		context->command_failed = 1;
		context->command_rejected = 1;
		if (!context->last_at_error[0])
			(void)snprintf(context->last_at_error,
				       sizeof(context->last_at_error),
				       "%s", "modem rejected AT command");
	} else {
		context->command_failed = 1;
	}
}

static void idle_at_data(struct ubus_request *request, int type,
			 struct blob_attr *message)
{
	static const struct blobmsg_policy policy[] = {
		{ .name = "status", .type = BLOBMSG_TYPE_STRING }
	};
	struct blob_attr *values[ARRAY_SIZE(policy)] = { 0 };
	struct qmodem_voip_context *app = request->priv;
	(void)type;
	if (!message)
		return;
	blobmsg_parse(policy, ARRAY_SIZE(policy), values, blob_data(message),
		      blob_len(message));
	app->idle_at_reply_ok = qmodem_voip_at_direct_reply_ok(
		values[0] ? blobmsg_get_string(values[0]) : NULL);
}

static void idle_at_failed(struct qmodem_voip_context *app, int transport_error)
{
	if (transport_error)
		qmodem_voip_at_direct_done(&app->idle_at, 0);
	else
		qmodem_voip_at_direct_cancel(&app->idle_at);
	if (app->call.state != QMODEM_VOIP_RECOVERING) {
		app->call.idle_poll = 0;
		app->call.reconcile_pending = 0;
		app->call.reconcile_command_id = 0;
	}
}

static void idle_at_complete(struct ubus_request *request, int result)
{
	struct qmodem_voip_context *app = request->priv;
	if (result == 0 && app->idle_at_reply_ok)
		qmodem_voip_at_direct_done(&app->idle_at, 1);
	else
		idle_at_failed(app, result != 0);
}

static void qmodem_voip_issue_idle_at(const char *command, void *opaque)
{
	struct qmodem_voip_context *context = opaque;
	static struct blob_buf buffer;
	uint32_t object;
	if (context->idle_at.pending)
		abort_async_at(context, 0);
	if (!qmodem_voip_at_direct_ready(&context->idle_at, context->call.at_port)) {
		if (run_at(command) != 0) {
			context->command_failed = 1;
			return;
		}
		if (context->ubus &&
		    ubus_lookup_id(context->ubus, "at-daemon", &object) == 0)
			qmodem_voip_at_direct_learn(&context->idle_at,
						    context->call.at_port, object);
		return;
	}
	blob_buf_init(&buffer, 0);
	blobmsg_add_string(&buffer, "at_port", context->idle_at.port);
	blobmsg_add_string(&buffer, "at_cmd", command);
	context->idle_at_reply_ok = 0;
	if (ubus_invoke_async(context->ubus, context->idle_at.object, "sendat",
			      buffer.head, &context->idle_at_request) != 0) {
		qmodem_voip_at_direct_done(&context->idle_at, 0);
		context->command_failed = 1;
		return;
	}
	context->idle_at_request.data_cb = idle_at_data;
	context->idle_at_request.complete_cb = idle_at_complete;
	context->idle_at_request.priv = context;
	qmodem_voip_at_direct_begin(&context->idle_at);
	ubus_complete_request_async(context->ubus, &context->idle_at_request);
}

void qmodem_voip_cancel_serial_prepare(void)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	if (app->media.backend != QMODEM_VOIP_MEDIA_BACKEND_SERIAL)
		return;
	if (atomic_load(&app->media.serial.reopen_pending) &&
	    qmodem_voip_serial_reopen(&app->media) != 0) {
		atomic_store(&app->media.ready, 0);
		return;
	}
	qmodem_voip_serial_set_attached(&app->media, 0);
}

void qmodem_voip_add_redacted_status(struct blob_buf *buffer,
					const struct qmodem_voip_call *call)
{
	blobmsg_add_string(buffer, "modem_id", qmodem_voip_ctxt.modem_id);
	blobmsg_add_string(buffer, "group", qmodem_voip_ctxt.group);
	blobmsg_add_string(buffer, "state", qmodem_voip_state_name(call->state));
	blobmsg_add_string(buffer, "origin",
			   qmodem_voip_endpoint_name(call->origin));
	blobmsg_add_string(buffer, "endpoint",
			   qmodem_voip_endpoint_name(call->endpoint));
	blobmsg_add_u8(buffer, "number_present", call->number[0] != '\0');
	blobmsg_add_u8(buffer, "caller_id_withheld", call->caller_id_withheld);
	blobmsg_add_string(buffer, "remote_number",
		call->caller_id_withheld ? "" : call->number);
	blobmsg_add_u64(buffer, "call_duration_seconds",
		qmodem_voip_call_duration_seconds(call));
	blobmsg_add_u8(buffer, "enabled", call->enabled);
	blobmsg_add_u64(buffer, "revision", call->revision);
	blobmsg_add_u64(buffer, "restart_epoch", call->restart_epoch);
	blobmsg_add_u64(buffer, "sequence", call->sequence);
	blobmsg_add_u64(buffer, "drop_count", call->drop_count);
	blobmsg_add_u8(buffer, "reconcile_pending",
		call->state == QMODEM_VOIP_RECOVERING && call->reconcile_pending);
	blobmsg_add_string(buffer, "answer_owner",
			   qmodem_voip_endpoint_name(call->answer_owner));
}

int qmodem_voip_reply_status(struct ubus_context *ubus,
			     struct ubus_request_data *request, int status,
			     const char *error, const char *message)
{
	struct blob_buf buffer = { 0 };
	blob_buf_init(&buffer, 0);
	blobmsg_add_string(&buffer, "status", status == 0 ? "ok" : "error");
	if (error)
		blobmsg_add_string(&buffer, "error", error);
	if (message)
		blobmsg_add_string(&buffer, "message", message);
	(void)ubus_send_reply(ubus, request, buffer.head);
	blob_buf_free(&buffer);
	return status;
}

int qmodem_voip_reply_ok_snapshot(struct ubus_context *ubus,
				  struct ubus_request_data *request)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	struct blob_buf buffer = { 0 };
	blob_buf_init(&buffer, 0);
	blobmsg_add_string(&buffer, "status", "ok");
	qmodem_voip_add_redacted_status(&buffer, &app->call);
	qmodem_voip_media_status(&buffer);
	(void)ubus_send_reply(ubus, request, buffer.head);
	blob_buf_free(&buffer);
	return UBUS_STATUS_OK;
}

static int parse_endpoint(struct blob_attr **parameters,
			  enum qmodem_voip_endpoint *endpoint,
			  int index)
{
	if (!parameters[index] ||
	    qmodem_voip_endpoint_parse(blobmsg_get_string(parameters[index]),
					endpoint) != 0)
		return -1;
	return 0;
}

static int ensure_call_media_ready(struct qmodem_voip_context *app,
				   enum qmodem_voip_endpoint endpoint)
{
	if (app->media.backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL &&
	    (!atomic_load(&app->media.ready) || atomic_load(&app->media.serial_io_failed))) {
		(void)refresh_live_at_port(app, NULL);
		if (qmodem_voip_serial_reopen_now(&app->media) == 0) {
			app->serial_fault_pending = 0;
			app->serial_reopen_next_ms = 0;
			app->serial_reopen_attempts = 0;
		}
	}
	if (!atomic_load(&app->media.ready) ||
	    atomic_load(&app->media.alsa_io_failed) ||
	    atomic_load(&app->media.serial_io_failed))
		return -1;
	app->browser.next_start_retry_ms = 0;
	qmodem_voip_media_sync();
	if (endpoint == QMODEM_VOIP_ENDPOINT_BROWSER && !app->browser.ready)
		return -1;
	return 0;
}

static int action_call(struct ubus_context *ubus,
		       struct ubus_request_data *request,
		       struct blob_attr *message, const char *action)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	struct blob_attr *parameters[PARAM_MAX] = { 0 };
	enum qmodem_voip_endpoint endpoint;
	const char *number = NULL;
	int result;

	blobmsg_parse(action_policy, PARAM_MAX, parameters,
		      blob_data(message), blob_len(message));
	if (parse_endpoint(parameters, &endpoint, PARAM_ENDPOINT) != 0)
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_INVALID_ARGUMENT,
				    "invalid_endpoint", "endpoint is unsupported");
	if (!app->call.enabled)
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
				    "disabled", "qmodem voip is disabled");
	app->command_failed = 0;
	app->command_rejected = 0;
	app->last_at_error[0] = '\0';
	if (strcmp(action, "send_dtmf") == 0) {
		const char *digit;
		struct dtmf_cmd_capture cap = { 0 };
		struct blob_buf buffer = { 0 };
		uint32_t at_obj = 0;
		int rc;
		if (!parameters[PARAM_DIGIT] ||
		    strlen(blobmsg_get_string(parameters[PARAM_DIGIT])) != 1U)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_INVALID_ARGUMENT, "invalid_dtmf",
				"one DTMF digit is required");
		digit = blobmsg_get_string(parameters[PARAM_DIGIT]);
		result = qmodem_voip_send_dtmf(&app->call, endpoint, digit[0],
			capture_dtmf_cmd, &cap);
		if (result == -4)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_INVALID_ARGUMENT, "invalid_dtmf",
				"DTMF digit is unsupported");
		if (result == -3)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_PERMISSION_DENIED, "invalid_endpoint",
				"endpoint does not own this call");
		if (result == -2)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_NOT_SUPPORTED, "invalid_state",
				"DTMF requires an active call");
		if (result != 0 || !cap.set)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_INVALID_ARGUMENT, "invalid_endpoint",
				"endpoint is unsupported");
		if (app->dtmf_pending)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_NOT_SUPPORTED, "dtmf_busy",
				"previous DTMF tone is still pending");
		if (app->idle_at.pending)
			abort_async_at(app, 0);
		/* Unconditionally clear any in-flight CLCC reconcile state so
		 * AT+VTS's OK terminal event cannot be misread as an empty CLCC. */
		app->call.reconcile_pending = 0;
		app->call.reconcile_command_id = 0;
		app->call.reconcile_saw_data = 0;
		app->call.idle_poll = 0;
		if (!app->ubus || !app->call.at_port[0])
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_UNKNOWN_ERROR, "at_failed",
				"AT daemon unavailable");
		if (app->idle_at.object != 0 &&
		    strcmp(app->idle_at.port, app->call.at_port) == 0) {
			at_obj = app->idle_at.object;
		} else if (ubus_lookup_id(app->ubus, "at-daemon", &at_obj) == 0) {
			if (!app->idle_at.pending)
				qmodem_voip_at_direct_learn(&app->idle_at,
							    app->call.at_port,
							    at_obj);
		} else {
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_UNKNOWN_ERROR, "at_failed",
				"AT daemon unavailable");
		}
		blob_buf_init(&buffer, 0);
		blobmsg_add_string(&buffer, "at_port", app->call.at_port);
		blobmsg_add_string(&buffer, "at_cmd", cap.cmd);
		blobmsg_add_u32(&buffer, "timeout", 4);
		memset(&app->dtmf_result, 0, sizeof(app->dtmf_result));
		rc = ubus_invoke_async(app->ubus, at_obj, "sendat", buffer.head,
				       &app->dtmf_at_request);
		blob_buf_free(&buffer);
		if (rc != 0) {
			if (!app->idle_at.pending)
				qmodem_voip_at_direct_reset(&app->idle_at);
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_UNKNOWN_ERROR, "at_failed",
				"failed to send DTMF command");
		}
		app->dtmf_at_request.data_cb = dtmf_at_data;
		app->dtmf_at_request.complete_cb = dtmf_at_complete;
		app->dtmf_at_request.priv = app;
		app->dtmf_pending = 1;
		ubus_defer_request(ubus, request, &app->dtmf_ubus_req);
		ubus_complete_request_async(app->ubus, &app->dtmf_at_request);
		app->dtmf_timeout.cb = dtmf_timeout_cb;
		uloop_timeout_set(&app->dtmf_timeout, 5000);
		return UBUS_STATUS_OK;
	} else if (strcmp(action, "originate") == 0) {
		if (!parameters[PARAM_NUMBER])
			return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_INVALID_ARGUMENT,
					    "invalid_number", "number is required");
		if (app->call.state != QMODEM_VOIP_IDLE)
			return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
					    "busy", "another call or answer owner exists");
		if (!journal_enabled() || run_safety("recover", 1) != 0 ||
		    ensure_call_media_ready(app, endpoint) != 0)
			return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
				"media_not_ready", "modem PCM forwarding or media path is not ready");
		qmodem_voip_serial_prepare_call(&app->media);
		app->serial_active_arm_attempts = 0;
		number = blobmsg_get_string(parameters[PARAM_NUMBER]);
		result = qmodem_voip_originate(&app->call, endpoint, number,
					       qmodem_voip_issue_at, app);
		if (result != 0)
			qmodem_voip_cancel_serial_prepare();
	} else if (strcmp(action, "answer") == 0) {
		if (app->call.answer_owner != QMODEM_VOIP_ENDPOINT_NONE)
			return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
					    "busy", "another call or answer owner exists");
		if (app->call.state != QMODEM_VOIP_INCOMING_RINGING &&
		    app->call.state != QMODEM_VOIP_EARLY_MEDIA)
			return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_INVALID_ARGUMENT,
					    "invalid_state", "call is not in this state");
		if (!journal_enabled() || run_safety("recover", 1) != 0 ||
		    ensure_call_media_ready(app, endpoint) != 0)
			return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
				"media_not_ready", "modem PCM forwarding or media path is not ready");
		/* Incoming ringing can leave a partial serial frame queued before ATA.
		 * Match originate preparation so playback starts on a clean USB transfer
		 * boundary when the modem opens the bidirectional PCM stream. */
		qmodem_voip_serial_prepare_call(&app->media);
		result = qmodem_voip_answer(&app->call, endpoint, qmodem_voip_issue_at, app);
		if (result != 0)
			qmodem_voip_cancel_serial_prepare();
	} else if (strcmp(action, "reject") == 0) {
		qmodem_voip_cancel_pending_dtmf(app, UBUS_STATUS_NOT_SUPPORTED,
						"invalid_state",
						"call ended while sending DTMF");
		result = qmodem_voip_reject(&app->call, endpoint, qmodem_voip_issue_at, app);
	} else {
		qmodem_voip_cancel_pending_dtmf(app, UBUS_STATUS_NOT_SUPPORTED,
						"invalid_state",
						"call ended while sending DTMF");
		result = qmodem_voip_hangup(&app->call, endpoint, qmodem_voip_issue_at, app);
	}
	if (app->command_failed) {
		char err_msg[sizeof(app->last_at_error)];
		(void)snprintf(err_msg, sizeof(err_msg), "%s", app->last_at_error);
		if (strcmp(action, "send_dtmf") == 0)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_UNKNOWN_ERROR, "at_failed",
				err_msg[0] ? err_msg : (app->command_rejected ? "DTMF command rejected" : "DTMF command failed"));
		if (app->command_rejected) {
			if (strcmp(action, "originate") == 0 || strcmp(action, "answer") == 0) {
				qmodem_voip_cancel_serial_prepare();
				qmodem_voip_abort_call(&app->call);
				qmodem_voip_publish_event(&app->call, "release", app);
				return qmodem_voip_reply_status(ubus, request,
					UBUS_STATUS_UNKNOWN_ERROR, "call_rejected",
					err_msg[0] ? err_msg : "modem rejected call");
			}
			app->command_failed = 0;
			app->command_rejected = 0;
			app->last_at_error[0] = '\0';
			(void)qmodem_voip_start_recovery(&app->call, qmodem_voip_issue_at, app);
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_UNKNOWN_ERROR, "at_failed",
				err_msg[0] ? err_msg : "modem rejected AT command");
		}
		qmodem_voip_cancel_serial_prepare();
		app->call.state = QMODEM_VOIP_FAULT;
		qmodem_voip_call_touch(&app->call);
		qmodem_voip_publish_event(&app->call, "fault", app);
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_UNKNOWN_ERROR,
				    "at_failed", err_msg[0] ? err_msg : "AT command failed");
	}
	if (strcmp(action, "send_dtmf") == 0) {
		if (result == -4)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_INVALID_ARGUMENT, "invalid_dtmf",
				"DTMF digit is unsupported");
		if (result == -3)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_PERMISSION_DENIED, "invalid_endpoint",
				"endpoint does not own this call");
		if (result == -2)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_NOT_SUPPORTED, "invalid_state",
				"DTMF requires an active call");
		if (result != 0)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_INVALID_ARGUMENT, "invalid_endpoint",
				"endpoint is unsupported");
		return qmodem_voip_reply_ok_snapshot(ubus, request);
	}
	if (result == -3)
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
				    "busy", "another call or answer owner exists");
	if (result == -2)
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_INVALID_ARGUMENT,
				    "invalid_state", "call is not in this state");
	if (result != 0)
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_INVALID_ARGUMENT,
				    strcmp(action, "originate") == 0 ? "invalid_number" : "invalid_endpoint",
				    "call request rejected");
	qmodem_voip_publish_event(&app->call, action, app);
	return qmodem_voip_reply_ok_snapshot(ubus, request);
}

static int action_method(struct ubus_context *ubus,
			 struct ubus_object *object,
			 struct ubus_request_data *request,
			 const char *method, struct blob_attr *message)
{
	(void)object;
	return action_call(ubus, request, message, method);
}

static int status_method(struct ubus_context *ubus, struct ubus_object *object,
			 struct ubus_request_data *request, const char *method,
			 struct blob_attr *message)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	struct blob_buf buffer = { 0 };
	(void)object;
	(void)method;
	(void)message;
	qmodem_voip_media_sync();
	blob_buf_init(&buffer, 0);
	qmodem_voip_add_redacted_status(&buffer, &app->call);
	qmodem_voip_media_status(&buffer);
	(void)ubus_send_reply(ubus, request, buffer.head);
	blob_buf_free(&buffer);
	return UBUS_STATUS_OK;
}

static uint64_t monotonic_ms(void)
{
	struct timespec now;
	if (clock_gettime(CLOCK_MONOTONIC, &now) != 0)
		return 0;
	return (uint64_t)now.tv_sec * 1000ULL + (uint64_t)now.tv_nsec / 1000000ULL;
}

static void send_capabilities_reply(struct ubus_context *ubus,
				    struct ubus_request_data *request,
				    struct qmodem_voip_context *app,
				    int supported, const char *diagnostic)
{
	struct blob_buf buffer = { 0 };
	uint32_t sip_id = 0;
	int sip_available = app->ubus && ubus_lookup_id(app->ubus, "qmodem.sip", &sip_id) == 0;
	void *backends_arr;
	const char *reason = supported ? "probe_passed" : "hardware_probe_failed";
	const char *diag = diagnostic && diagnostic[0] ? diagnostic : "";
	size_t i;

	if (!supported && (strstr(diag, "no matching modem voice profile") != NULL ||
	    (app->media.profile.model[0] &&
	     (strstr(app->media.profile.model, "MT5700") != NULL ||
	      strstr(app->media.profile.model, "mt5700") != NULL)))) {
		reason = "no_usb_audio_profile";
		if (!diag[0])
			diag = "no USB audio / voice profile available for this modem";
	}

	blob_buf_init(&buffer, 0);
	blobmsg_add_string(&buffer, "status", "experimental");
	blobmsg_add_u8(&buffer, "supported", supported);
	blobmsg_add_string(&buffer, "support_state",
			   supported ? "supported" : "unsupported");
	blobmsg_add_string(&buffer, "reason", reason);
	if (diag[0])
		blobmsg_add_string(&buffer, "diagnostic", diag);
	blobmsg_add_u8(&buffer, "enabled", app->call.enabled);
	blobmsg_add_string(&buffer, "hardware", app->media.profile.model);
	blobmsg_add_string(&buffer, "vendor", app->media.profile.vendor);
	blobmsg_add_string(&buffer, "bus", app->media.profile.bus);
	blobmsg_add_string(&buffer, "modem_id", app->modem_id);
	blobmsg_add_string(&buffer, "support_tier", app->media.profile.support_tier);
	blobmsg_add_u8(&buffer, "can_reprobe",
		(app->media.profile.capability_flags & QMODEM_VOIP_CAP_REPROBE) != 0);
	blobmsg_add_u8(&buffer, "nv_mutate_allowed", app->media.profile.nv_mutate_allowed != 0);
	backends_arr = blobmsg_open_array(&buffer, "available_backends");
	if (app->media.profile.backend_count > 0) {
		for (i = 0; i < app->media.profile.backend_count; i++)
			blobmsg_add_string(&buffer, NULL, app->media.profile.backends[i].type);
	} else if (app->media.profile.method[0]) {
		blobmsg_add_string(&buffer, NULL, app->media.profile.method);
	}
	blobmsg_close_array(&buffer, backends_arr);
	blobmsg_add_string(&buffer, "external_sip", sip_available ? "supported" : "unavailable");
	qmodem_voip_media_status(&buffer);
	(void)ubus_send_reply(ubus, request, buffer.head);
	blob_buf_free(&buffer);
}

static void parse_probe_firmware(const char *stdout_buf, char *out, size_t out_size)
{
	const char *p = stdout_buf;
	size_t i = 0;
	if (!out || out_size == 0)
		return;
	out[0] = '\0';
	if (!p || !p[0])
		return;
	p = strstr(p, "firmware=");
	if (!p)
		return;
	p += 9;
	while (p[i] && p[i] != ' ' && p[i] != '\t' && p[i] != '\r' && p[i] != '\n' &&
	       i + 1U < out_size) {
		unsigned char c = (unsigned char)p[i];
		if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
		      (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-')) {
			out[0] = '\0';
			return;
		}
		out[i] = (char)c;
		i++;
	}
	out[i] = '\0';
}

static void cap_probe_timeout(struct uloop_timeout *timeout)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	size_t i;
	(void)timeout;
	app->cap_timed_out = 1;
	if (app->cap_proc.pending && app->cap_proc.pid > 1)
		(void)kill(-app->cap_proc.pid, SIGKILL);
	if (app->cap_stdout_fd >= 0) {
		(void)close(app->cap_stdout_fd);
		app->cap_stdout_fd = -1;
	}
	if (app->cap_stderr_fd >= 0) {
		(void)close(app->cap_stderr_fd);
		app->cap_stderr_fd = -1;
	}
	app->probe_firmware[0] = '\0';
	app->cap_cache_valid = 1;
	app->cap_cache_supported = 0;
	(void)snprintf(app->cap_cache_diagnostic, sizeof(app->cap_cache_diagnostic),
		       "%s", "probe_timeout");
	app->cap_cache_ts_ms = monotonic_ms();
	for (i = 0; i < ARRAY_SIZE(app->cap_waiters); i++) {
		if (!app->cap_waiters[i].active)
			continue;
		send_capabilities_reply(app->ubus, &app->cap_waiters[i].req, app,
					0, app->cap_cache_diagnostic);
		ubus_complete_deferred_request(app->ubus, &app->cap_waiters[i].req,
					       UBUS_STATUS_OK);
		app->cap_waiters[i].active = 0;
	}
}

static void cap_probe_done(struct uloop_process *process, int status)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	char out_buf[256] = { 0 };
	char buf[192] = { 0 };
	ssize_t n;
	size_t i;
	int supported = WIFEXITED(status) && WEXITSTATUS(status) == 0;
	(void)process;

	uloop_timeout_cancel(&app->cap_timeout);
	if (app->cap_timed_out) {
		app->cap_timed_out = 0;
		if (app->cap_stdout_fd >= 0) {
			(void)close(app->cap_stdout_fd);
			app->cap_stdout_fd = -1;
		}
		if (app->cap_stderr_fd >= 0) {
			(void)close(app->cap_stderr_fd);
			app->cap_stderr_fd = -1;
		}
		return;
	}
	if (app->cap_stdout_fd >= 0) {
		size_t total = 0;
		while (total < sizeof(out_buf) - 1U) {
			n = read(app->cap_stdout_fd, out_buf + total,
				 sizeof(out_buf) - 1U - total);
			if (n < 0 && errno == EINTR)
				continue;
			if (n <= 0)
				break;
			total += (size_t)n;
		}
		out_buf[total] = '\0';
		(void)close(app->cap_stdout_fd);
		app->cap_stdout_fd = -1;
	}
	if (app->cap_stderr_fd >= 0) {
		size_t total = 0;
		while (total < sizeof(buf) - 1U) {
			n = read(app->cap_stderr_fd, buf + total,
				 sizeof(buf) - 1U - total);
			if (n < 0 && errno == EINTR)
				continue;
			if (n <= 0)
				break;
			total += (size_t)n;
		}
		if (total > 0) {
			buf[total] = '\0';
			while (total > 0 && (buf[total - 1] == '\n' || buf[total - 1] == '\r'))
				buf[--total] = '\0';
		}
		(void)close(app->cap_stderr_fd);
		app->cap_stderr_fd = -1;
	}
	if (!atomic_load(&app->media.ready) && !app->call.enabled &&
	    app->media.backend == QMODEM_VOIP_MEDIA_BACKEND_NONE)
		qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
	if (supported)
		parse_probe_firmware(out_buf, app->probe_firmware, sizeof(app->probe_firmware));
	else
		app->probe_firmware[0] = '\0';
	app->cap_cache_valid = 1;
	app->cap_cache_supported = supported;
	(void)snprintf(app->cap_cache_diagnostic, sizeof(app->cap_cache_diagnostic), "%s", buf);
	app->cap_cache_ts_ms = monotonic_ms();

	for (i = 0; i < ARRAY_SIZE(app->cap_waiters); i++) {
		if (!app->cap_waiters[i].active)
			continue;
		send_capabilities_reply(app->ubus, &app->cap_waiters[i].req, app,
					supported, app->cap_cache_diagnostic);
		ubus_complete_deferred_request(app->ubus, &app->cap_waiters[i].req,
					       UBUS_STATUS_OK);
		app->cap_waiters[i].active = 0;
	}
}

static int capabilities_method(struct ubus_context *ubus,
			       struct ubus_object *object,
			       struct ubus_request_data *request,
			       const char *method, struct blob_attr *message)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	uint64_t now = monotonic_ms();
	size_t slot = ARRAY_SIZE(app->cap_waiters);
	size_t i;
	(void)object;
	(void)method;
	(void)message;

	qmodem_voip_media_sync();
	if (app->cap_proc.pending && app->cap_timed_out) {
		send_capabilities_reply(ubus, request, app, 0, "probe_timeout");
		return UBUS_STATUS_OK;
	}
	if (app->cap_cache_valid && now >= app->cap_cache_ts_ms &&
	    (now - app->cap_cache_ts_ms) < 20000ULL) {
		send_capabilities_reply(ubus, request, app, app->cap_cache_supported,
					app->cap_cache_diagnostic);
		return UBUS_STATUS_OK;
	}
	for (i = 0; i < ARRAY_SIZE(app->cap_waiters); i++) {
		if (!app->cap_waiters[i].active) {
			slot = i;
			break;
		}
	}
	if (slot == ARRAY_SIZE(app->cap_waiters)) {
		send_capabilities_reply(ubus, request, app,
					app->cap_cache_valid ? app->cap_cache_supported : 0,
					app->cap_cache_valid ? app->cap_cache_diagnostic : "probe_in_progress");
		return UBUS_STATUS_OK;
	}
	if (!app->cap_proc.pending) {
		int out_pipe[2];
		int err_pipe[2];
		pid_t child;
		if (pipe2(out_pipe, O_CLOEXEC) != 0) {
			send_capabilities_reply(ubus, request, app, 0, "probe_pipe_failed");
			return UBUS_STATUS_OK;
		}
		if (pipe2(err_pipe, O_CLOEXEC) != 0) {
			(void)close(out_pipe[0]);
			(void)close(out_pipe[1]);
			send_capabilities_reply(ubus, request, app, 0, "probe_pipe_failed");
			return UBUS_STATUS_OK;
		}
		(void)fcntl(out_pipe[0], F_SETFL, O_NONBLOCK);
		(void)fcntl(err_pipe[0], F_SETFL, O_NONBLOCK);
		child = fork();
		if (child < 0) {
			(void)close(out_pipe[0]);
			(void)close(out_pipe[1]);
			(void)close(err_pipe[0]);
			(void)close(err_pipe[1]);
			send_capabilities_reply(ubus, request, app, 0, "probe_fork_failed");
			return UBUS_STATUS_OK;
		}
		if (child == 0) {
			(void)setpgid(0, 0);
			(void)close(out_pipe[0]);
			(void)close(err_pipe[0]);
			(void)dup2(out_pipe[1], STDOUT_FILENO);
			if (out_pipe[1] > STDERR_FILENO)
				(void)close(out_pipe[1]);
			(void)dup2(err_pipe[1], STDERR_FILENO);
			if (err_pipe[1] > STDERR_FILENO)
				(void)close(err_pipe[1]);
			execl(SAFETY_HELPER, SAFETY_HELPER, "probe", (char *)NULL);
			_exit(127);
		}
		if (setpgid(child, child) < 0 && errno != EACCES && errno != ESRCH)
			syslog(LOG_DEBUG, "capabilities probe setpgid(%ld) failed: %s",
			       (long)child, strerror(errno));
		(void)close(out_pipe[1]);
		(void)close(err_pipe[1]);
		app->cap_stdout_fd = out_pipe[0];
		app->cap_stderr_fd = err_pipe[0];
		app->cap_timed_out = 0;
		app->cap_proc.cb = cap_probe_done;
		app->cap_proc.pid = child;
		if (uloop_process_add(&app->cap_proc) != 0) {
			(void)close(app->cap_stdout_fd);
			app->cap_stdout_fd = -1;
			(void)close(app->cap_stderr_fd);
			app->cap_stderr_fd = -1;
			if (child > 1)
				(void)kill(-child, SIGKILL);
			(void)wait_program(child);
			send_capabilities_reply(ubus, request, app, 0, "probe_loop_failed");
			return UBUS_STATUS_OK;
		}
		app->cap_timeout.cb = cap_probe_timeout;
		uloop_timeout_set(&app->cap_timeout, 15000);
	}
	ubus_defer_request(ubus, request, &app->cap_waiters[slot].req);
	app->cap_waiters[slot].active = 1;
	return UBUS_STATUS_OK;
}

enum qmodem_voip_activation_result {
	QMODEM_VOIP_ACTIVATION_FAILED = -1,
	QMODEM_VOIP_ACTIVATION_READY = 0,
	QMODEM_VOIP_ACTIVATION_RESTART = 1
};

static void release_runtime(struct qmodem_voip_context *app)
{
	app->native_media_fault_pending = 0;
	app->serial_fault_pending = 0;
	app->serial_reopen_next_ms = 0;
	app->serial_reopen_attempts = 0;
	app->at_recovery_pending = 0;
	app->at_recovery_attempts = 0;
	app->at_recovery_next_ms = 0;
	app->serial_active_generation++;
	app->serial_active_arm_attempts = 0;
	abort_async_at(app, 1);
	qmodem_voip_cancel_pending_dtmf(app, UBUS_STATUS_NOT_SUPPORTED,
					"invalid_state",
					"call ended while sending DTMF");
	uloop_timeout_cancel(&app->browser_timer);
	qmodem_voip_browser_media_stop(&app->browser);
	qmodem_voip_rtp_release(&app->rtp);
	qmodem_voip_media_socket_stop(&app->media_sock);
	qmodem_voip_media_release(&app->media);
}

static int activate_runtime(struct qmodem_voip_context *app)
{
	int result;

	result = run_safety("enable", 0);
	qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
	if (result != 0) return QMODEM_VOIP_ACTIVATION_FAILED;
	result = qmodem_voip_media_engine_start(&app->media);
	if (result == -2 &&
	    (app->media.profile.capability_flags & QMODEM_VOIP_CAP_AUTO_FALLBACK) &&
	    !strcmp(app->media.profile.audio_policy, "auto") &&
	    !strcmp(app->media.profile.method, "uac") && run_safety("fallback", 0) == 0) {
		qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
		result = qmodem_voip_media_engine_start(&app->media);
	}
	if (result != 0) {
		/* Keep failure state and budgets for profiles that allow fallback or
		 * NV transactions; automatic disable would erase recovery state. */
		if (!(app->media.profile.capability_flags & QMODEM_VOIP_CAP_AUTO_FALLBACK)) {
			(void)run_safety("disable", 0);
			qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
		} else {
			(void)run_safety("fail", 0);
			qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
		}
		return QMODEM_VOIP_ACTIVATION_FAILED;
	}
	qmodem_voip_call_set_enabled(&app->call, 1);
	app->command_failed = 0;
	app->command_rejected = 0;
	app->last_at_error[0] = '\0';
	result = qmodem_voip_start_recovery(&app->call,
		qmodem_voip_issue_at, app);
	if (result != 0 || app->command_failed) {
		release_runtime(app);
		(void)run_safety("disable", 0);
		qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
		qmodem_voip_call_set_enabled(&app->call, 0);
		return QMODEM_VOIP_ACTIVATION_FAILED;
	}
	uloop_timeout_set(&app->browser_timer, 20);
	qmodem_voip_publish_event(&app->call, "enabled", app);
	return QMODEM_VOIP_ACTIVATION_READY;
}

int qmodem_voip_native_media_fault(void)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	int result;
	int alsa_failed = atomic_load(&app->media.alsa_io_failed);
	int serial_failed = atomic_load(&app->media.serial_io_failed);
	if (app->media.backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL &&
	    (serial_failed || app->serial_fault_pending)) {
		static const uint64_t backoffs_ms[] = { 2000ULL, 5000ULL, 10000ULL, 30000ULL };
		uint64_t now_ms = monotonic_ms();
		if (!app->serial_fault_pending) {
			app->serial_fault_pending = 1;
			app->serial_reopen_attempts = 0;
			app->serial_reopen_next_ms = 0;
			app->cap_cache_valid = 0;
			app->cap_cache_ts_ms = 0;
			abort_async_at(app, 1);
			if (app->call.state != QMODEM_VOIP_IDLE) {
				qmodem_voip_cancel_pending_dtmf(app, UBUS_STATUS_NOT_SUPPORTED,
								"invalid_state",
								"call ended while sending DTMF");
				qmodem_voip_issue_at("AT+CHUP", app);
				app->call.state = QMODEM_VOIP_FAULT;
				qmodem_voip_call_touch(&app->call);
				qmodem_voip_publish_event(&app->call, "media_fault", app);
				app->at_recovery_pending = 1;
				app->at_recovery_attempts = 0;
				app->at_recovery_next_ms = now_ms + 2000ULL;
				(void)qmodem_voip_start_recovery(&app->call, qmodem_voip_issue_at, app);
			}
		}
		if (app->call.state != QMODEM_VOIP_IDLE)
			return 1;
		if (app->serial_reopen_next_ms && now_ms < app->serial_reopen_next_ms)
			return 1;
		(void)refresh_live_at_port(app, NULL);
		app->cap_cache_valid = 0;
		app->cap_cache_ts_ms = 0;
		result = qmodem_voip_serial_reopen_now(&app->media);
		if (result != 0) {
			unsigned idx = (unsigned)app->serial_reopen_attempts;
			if (idx >= ARRAY_SIZE(backoffs_ms))
				idx = (unsigned)ARRAY_SIZE(backoffs_ms) - 1U;
			app->serial_reopen_next_ms = now_ms + backoffs_ms[idx];
			if (app->serial_reopen_attempts < (int)ARRAY_SIZE(backoffs_ms))
				app->serial_reopen_attempts++;
			return 1;
		}
		app->serial_fault_pending = 0;
		app->serial_reopen_attempts = 0;
		app->serial_reopen_next_ms = 0;
		app->at_recovery_pending = 0;
		app->at_recovery_attempts = 0;
		app->at_recovery_next_ms = 0;
		app->command_failed = 0;
		app->command_rejected = 0;
		app->last_at_error[0] = '\0';
		abort_async_at(app, 1);
		(void)qmodem_voip_start_recovery(&app->call, qmodem_voip_issue_at, app);
		qmodem_voip_publish_event(&app->call, "media_recovered", app);
		uloop_timeout_set(&app->browser_timer, 20);
		return 1;
	}
	if ((!alsa_failed && !serial_failed) ||
	    !(app->media.profile.capability_flags & QMODEM_VOIP_CAP_AUTO_FALLBACK))
		return 0;
	if (!app->native_media_fault_pending) {
		app->native_media_fault_pending = 1;
		abort_async_at(app, 1);
		if (app->call.state != QMODEM_VOIP_IDLE) {
			/* Publish FAULT first so SIP terminates its dialog, then reconcile
			 * the cellular call. USB/audio changes require confirmed idle. */
			qmodem_voip_cancel_pending_dtmf(app, UBUS_STATUS_NOT_SUPPORTED,
							"invalid_state",
							"call ended while sending DTMF");
			qmodem_voip_issue_at("AT+CHUP", app);
			app->call.state = QMODEM_VOIP_FAULT;
			qmodem_voip_call_touch(&app->call);
			qmodem_voip_publish_event(&app->call, "media_fault", app);
			app->at_recovery_pending = 1;
			app->at_recovery_attempts = 0;
			app->at_recovery_next_ms = monotonic_ms() + 2000ULL;
			(void)qmodem_voip_start_recovery(&app->call, qmodem_voip_issue_at, app);
		}
	}
	if (app->call.state != QMODEM_VOIP_IDLE) return 1;
	release_runtime(app);
	result = run_safety("fallback", 0);
	qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
	if (!result) result = qmodem_voip_media_engine_start(&app->media);
	if (!result) {
		/* USB composition changes may renumber AT ports. Reconcile through
		 * run_at(), which selects the newly discovered port and event epoch. */
		app->command_failed = 0;
		app->command_rejected = 0;
		app->last_at_error[0] = '\0';
		abort_async_at(app, 1);
		result = qmodem_voip_start_recovery(&app->call, qmodem_voip_issue_at, app);
		if (app->command_failed) result = -1;
	}
	app->native_media_fault_pending = 0;
	app->cap_cache_valid = 0;
	app->cap_cache_ts_ms = 0;
	if (result != 0) {
		release_runtime(app);
		(void)run_safety("fail", 0);
		qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
		qmodem_voip_call_set_enabled(&app->call, 0);
		app->call.state = QMODEM_VOIP_FAULT;
		app->start_enabled = 0;
		qmodem_voip_publish_event(&app->call, "media_fault", app);
	} else {
		qmodem_voip_publish_event(&app->call, "media_recovered", app);
		uloop_timeout_set(&app->browser_timer, 20);
	}
	return 1;
}

static void schedule_modem_reenumeration(struct qmodem_voip_context *app)
{
	qmodem_voip_call_set_enabled(&app->call, 1);
	app->call.state = QMODEM_VOIP_RECOVERING;
	qmodem_voip_call_touch(&app->call);
	uloop_timeout_set(&app->restart_timer, 500);
}

void qmodem_voip_activation_timer(struct uloop_timeout *timeout)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	int result;
	(void)timeout;

	if (!app->start_enabled || app->call.enabled)
		return;
	result = activate_runtime(app);
	if (result == QMODEM_VOIP_ACTIVATION_RESTART) {
		schedule_modem_reenumeration(app);
		return;
	}
	if (result == QMODEM_VOIP_ACTIVATION_FAILED &&
	    ++app->activation_attempts < QMODEM_VOIP_ACTIVATION_ATTEMPTS) {
		syslog(LOG_NOTICE,
			"persisted qmodem voip enable failed; retrying in %d s",
			QMODEM_VOIP_ACTIVATION_RETRY_MS / 1000);
		uloop_timeout_set(&app->activation_timer,
			QMODEM_VOIP_ACTIVATION_RETRY_MS);
		return;
	}
	if (result == QMODEM_VOIP_ACTIVATION_FAILED) {
		app->start_enabled = 0;
		(void)set_application_enabled(0);
		syslog(LOG_ERR,
			"persisted qmodem voip enable failed; application disabled");
	}
}

void qmodem_voip_restart_timer(struct uloop_timeout *timeout)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	(void)timeout;
	app->stop = 1;
	uloop_end();
}

static int enable_method(struct ubus_context *ubus, struct ubus_object *object,
			 struct ubus_request_data *request, const char *method,
			 struct blob_attr *message)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	int result;
	(void)object;
	(void)method;
	(void)message;
	app->command_failed = 0;
	app->command_rejected = 0;
	app->last_at_error[0] = '\0';
	app->cap_cache_valid = 0;
	app->cap_cache_ts_ms = 0;
	if (app->call.enabled)
		return qmodem_voip_reply_ok_snapshot(ubus, request);
	if (set_application_enabled(1) != 0)
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_UNKNOWN_ERROR,
				    "config_failed", "application enable could not be persisted");
	app->start_enabled = 1;
	result = activate_runtime(app);
	if (result == QMODEM_VOIP_ACTIVATION_RESTART) {
		schedule_modem_reenumeration(app);
		return qmodem_voip_reply_ok_snapshot(ubus, request);
	}
	if (result == QMODEM_VOIP_ACTIVATION_FAILED) {
		app->start_enabled = 0;
		(void)set_application_enabled(0);
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
				    "unsupported", "unsupported or unsafe modem media path");
	}
	return qmodem_voip_reply_ok_snapshot(ubus, request);
}

static int reprobe_audio_method(struct ubus_context *ubus, struct ubus_object *object,
		struct ubus_request_data *request, const char *method, struct blob_attr *message)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	(void)object; (void)method; (void)message;
	if (!(app->media.profile.capability_flags & QMODEM_VOIP_CAP_REPROBE) ||
	    (app->call.state != QMODEM_VOIP_IDLE && app->call.state != QMODEM_VOIP_DISABLED &&
	     app->call.state != QMODEM_VOIP_FAULT))
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
			"busy", "audio probe requires an idle modem with reprobe support");
	if (set_application_enabled(1) != 0)
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_UNKNOWN_ERROR,
			"config_failed", "application enable could not be persisted");
	release_runtime(app);
	app->cap_cache_valid = 0;
	app->cap_cache_ts_ms = 0;
	qmodem_voip_call_set_enabled(&app->call, 0);
	if (run_safety("reprobe", 0) != 0 || activate_runtime(app) != QMODEM_VOIP_ACTIVATION_READY) {
		app->start_enabled = 0;
		(void)set_application_enabled(0);
		qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
			"media_not_ready", "native audio probe failed");
	}
	app->start_enabled = 1;
	return qmodem_voip_reply_ok_snapshot(ubus, request);
}

static int disable_method(struct ubus_context *ubus, struct ubus_object *object,
			  struct ubus_request_data *request, const char *method,
			  struct blob_attr *message)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	int was_start_enabled = app->start_enabled;
	const char *jpath = app->journal_path[0] ? app->journal_path : SAFETY_JOURNAL;
	int has_journal = (access(jpath, F_OK) == 0);
	(void)object;
	(void)method;
	(void)message;
	if ((app->media.profile.capability_flags & QMODEM_VOIP_CAP_IDLE_DISABLE) &&
	    app->call.state != QMODEM_VOIP_IDLE && app->call.state != QMODEM_VOIP_DISABLED &&
	    app->call.state != QMODEM_VOIP_FAULT)
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_NOT_SUPPORTED,
			"busy", "audio changes require an idle modem");
	app->command_failed = 0;
	app->command_rejected = 0;
	app->last_at_error[0] = '\0';
	if (set_application_enabled(0) != 0)
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_UNKNOWN_ERROR,
				    "config_failed", "application disable could not be persisted");
	app->start_enabled = 0;
	uloop_timeout_cancel(&app->activation_timer);
	uloop_timeout_cancel(&app->restart_timer);
	abort_async_at(app, 1);
	if ((app->call.enabled || has_journal) && run_safety("disable", 0) != 0) {
		if (was_start_enabled) {
			app->start_enabled = 1;
			(void)set_application_enabled(1);
		}
		qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
		return qmodem_voip_reply_status(ubus, request, UBUS_STATUS_UNKNOWN_ERROR,
				    "restore_failed", "modem restore failed");
	}
	qmodem_voip_call_set_enabled(&app->call, 0);
	release_runtime(app);
	app->cap_cache_valid = 0;
	app->cap_cache_ts_ms = 0;
	qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
	qmodem_voip_publish_event(&app->call, "disabled", app);
	return qmodem_voip_reply_ok_snapshot(ubus, request);
}

static void session_access_result(struct ubus_request *request, int type,
				  struct blob_attr *message)
{
	int *allowed = request->priv;
	static const struct blobmsg_policy policy[] = {
		{ .name = "access", .type = BLOBMSG_TYPE_BOOL }
	};
	struct blob_attr *attributes[ARRAY_SIZE(policy)] = { 0 };
	(void)type;
	if (!allowed || !message)
		return;
	blobmsg_parse(policy, ARRAY_SIZE(policy), attributes, blob_data(message), blob_len(message));
	if (attributes[0] && blobmsg_get_bool(attributes[0]))
		*allowed = 1;
}

int qmodem_voip_session_is_authorized(const char *session_id)
{
	struct ubus_context *authorization_ubus;
	struct blob_buf buffer = { 0 };
	uint32_t object;
	int allowed = 0;
	if (!session_id)
		return 0;
	authorization_ubus = ubus_connect(NULL);
	if (!authorization_ubus ||
	    ubus_lookup_id(authorization_ubus, "session", &object) != 0) {
		if (authorization_ubus)
			ubus_free(authorization_ubus);
		return 0;
	}
	blob_buf_init(&buffer, 0);
	blobmsg_add_string(&buffer, "ubus_rpc_session", session_id);
	blobmsg_add_string(&buffer, "scope", "ubus");
	blobmsg_add_string(&buffer, "object", "qmodem_voip");
	blobmsg_add_string(&buffer, "function", "issue_media_token");
	if (ubus_invoke(authorization_ubus, object, "access", buffer.head, session_access_result,
		&allowed, 1000) != 0)
		allowed = 0;
	blob_buf_free(&buffer);
	ubus_free(authorization_ubus);
	return allowed;
}

static const char *history_file_path(void)
{
	return qmodem_voip_ctxt.history_path[0]
		? qmodem_voip_ctxt.history_path
		: QMODEM_VOIP_CALL_HISTORY_PATH;
}

enum {
	DEL_HIST_ID,
	DEL_HIST_STARTED_AT,
	DEL_HIST_ENDED_AT,
	DEL_HIST_DIRECTION,
	DEL_HIST_REMOTE_NUMBER,
	DEL_HIST_DURATION_SECONDS,
	DEL_HIST_RESULT,
	DEL_HIST_CALLER_ID_WITHHELD,
	DEL_HIST_MAX
};

static const struct blobmsg_policy delete_history_policy[DEL_HIST_MAX] = {
	[DEL_HIST_ID] = { .name = "id", .type = BLOBMSG_TYPE_STRING },
	[DEL_HIST_STARTED_AT] = { .name = "started_at", .type = BLOBMSG_TYPE_UNSPEC },
	[DEL_HIST_ENDED_AT] = { .name = "ended_at", .type = BLOBMSG_TYPE_UNSPEC },
	[DEL_HIST_DIRECTION] = { .name = "direction", .type = BLOBMSG_TYPE_STRING },
	[DEL_HIST_REMOTE_NUMBER] = { .name = "remote_number", .type = BLOBMSG_TYPE_STRING },
	[DEL_HIST_DURATION_SECONDS] = { .name = "duration_seconds", .type = BLOBMSG_TYPE_UNSPEC },
	[DEL_HIST_RESULT] = { .name = "result", .type = BLOBMSG_TYPE_STRING },
	[DEL_HIST_CALLER_ID_WITHHELD] = { .name = "caller_id_withheld", .type = BLOBMSG_TYPE_BOOL }
};

static int parse_nonneg_i64(struct blob_attr *attr, int64_t *out)
{
	int type;
	int64_t value;

	if (!attr || !out)
		return -1;
	type = blobmsg_type(attr);
	if (type == BLOBMSG_TYPE_INT32)
		value = (int64_t)(int32_t)blobmsg_get_u32(attr);
	else if (type == BLOBMSG_TYPE_INT64)
		value = (int64_t)blobmsg_get_u64(attr);
	else
		return -1;
	if (value < 0)
		return -1;
	*out = value;
	return 0;
}

static int call_history_method(struct ubus_context *ubus,
	struct ubus_object *object, struct ubus_request_data *request,
	const char *method, struct blob_attr *message)
{
	struct json_object *history;
	struct json_object *reply;
	struct blob_buf buffer = { 0 };
	(void)object;
	(void)method;
	(void)message;
	history = qmodem_voip_call_history_load(history_file_path());
	if (!history)
		return qmodem_voip_reply_status(ubus, request,
			UBUS_STATUS_UNKNOWN_ERROR, "history_unavailable",
			"call history could not be read");
	reply = json_object_new_object();
	if (!reply) {
		json_object_put(history);
		return UBUS_STATUS_UNKNOWN_ERROR;
	}
	json_object_object_add(reply, "calls", history);
	blob_buf_init(&buffer, 0);
	if (!blobmsg_add_json_from_string(&buffer,
		json_object_to_json_string_ext(reply, JSON_C_TO_STRING_PLAIN))) {
		blob_buf_free(&buffer);
		json_object_put(reply);
		return UBUS_STATUS_UNKNOWN_ERROR;
	}
	(void)ubus_send_reply(ubus, request, buffer.head);
	blob_buf_free(&buffer);
	json_object_put(reply);
	return UBUS_STATUS_OK;
}

static int delete_call_history_method(struct ubus_context *ubus,
	struct ubus_object *object, struct ubus_request_data *request,
	const char *method, struct blob_attr *message)
{
	struct blob_attr *params[DEL_HIST_MAX] = { 0 };
	struct qmodem_voip_call_history_match match = { 0 };
	struct blob_buf buffer = { 0 };
	size_t remaining = 0;
	int rc;
	(void)object;
	(void)method;

	if (message)
		blobmsg_parse(delete_history_policy, DEL_HIST_MAX, params,
			blob_data(message), blob_len(message));
	if (params[DEL_HIST_ID])
		match.id = blobmsg_get_string(params[DEL_HIST_ID]);
	if (params[DEL_HIST_STARTED_AT]) {
		if (parse_nonneg_i64(params[DEL_HIST_STARTED_AT], &match.started_at) != 0)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_INVALID_ARGUMENT, "invalid_history_entry",
				"started_at must be a non-negative integer");
		match.has_started_at = 1;
	}
	if (params[DEL_HIST_ENDED_AT]) {
		if (parse_nonneg_i64(params[DEL_HIST_ENDED_AT], &match.ended_at) != 0)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_INVALID_ARGUMENT, "invalid_history_entry",
				"ended_at must be a non-negative integer");
		match.has_ended_at = 1;
	}
	if (params[DEL_HIST_DIRECTION])
		match.direction = blobmsg_get_string(params[DEL_HIST_DIRECTION]);
	if (params[DEL_HIST_REMOTE_NUMBER]) {
		match.remote_number = blobmsg_get_string(params[DEL_HIST_REMOTE_NUMBER]);
		match.has_remote_number = 1;
	}
	if (params[DEL_HIST_DURATION_SECONDS]) {
		if (parse_nonneg_i64(params[DEL_HIST_DURATION_SECONDS],
				     &match.duration_seconds) != 0)
			return qmodem_voip_reply_status(ubus, request,
				UBUS_STATUS_INVALID_ARGUMENT, "invalid_history_entry",
				"duration_seconds must be a non-negative integer");
		match.has_duration_seconds = 1;
	}
	if (params[DEL_HIST_RESULT])
		match.result = blobmsg_get_string(params[DEL_HIST_RESULT]);
	if (params[DEL_HIST_CALLER_ID_WITHHELD]) {
		match.caller_id_withheld = blobmsg_get_bool(params[DEL_HIST_CALLER_ID_WITHHELD]);
		match.has_caller_id_withheld = 1;
	}
	rc = qmodem_voip_call_history_delete(history_file_path(), &match, &remaining);
	if (rc == -2)
		return qmodem_voip_reply_status(ubus, request,
			UBUS_STATUS_INVALID_ARGUMENT, "invalid_history_entry",
			"call history identifier is invalid");
	if (rc == 0)
		return qmodem_voip_reply_status(ubus, request,
			UBUS_STATUS_NOT_FOUND, "not_found",
			"call history entry not found");
	if (rc < 0)
		return qmodem_voip_reply_status(ubus, request,
			UBUS_STATUS_UNKNOWN_ERROR, "history_unavailable",
			"call history could not be updated");
	blob_buf_init(&buffer, 0);
	blobmsg_add_string(&buffer, "status", "ok");
	blobmsg_add_u64(&buffer, "deleted", 1);
	blobmsg_add_u64(&buffer, "remaining", (uint64_t)remaining);
	(void)ubus_send_reply(ubus, request, buffer.head);
	blob_buf_free(&buffer);
	return UBUS_STATUS_OK;
}

static int clear_call_history_method(struct ubus_context *ubus,
	struct ubus_object *object, struct ubus_request_data *request,
	const char *method, struct blob_attr *message)
{
	struct blob_buf buffer = { 0 };
	size_t cleared = 0;
	(void)object;
	(void)method;
	(void)message;

	if (qmodem_voip_call_history_clear(history_file_path(), &cleared) != 0)
		return qmodem_voip_reply_status(ubus, request,
			UBUS_STATUS_UNKNOWN_ERROR, "history_unavailable",
			"call history could not be cleared");
	blob_buf_init(&buffer, 0);
	blobmsg_add_string(&buffer, "status", "ok");
	blobmsg_add_u64(&buffer, "deleted", (uint64_t)cleared);
	blobmsg_add_u64(&buffer, "remaining", 0);
	(void)ubus_send_reply(ubus, request, buffer.head);
	blob_buf_free(&buffer);
	return UBUS_STATUS_OK;
}

void qmodem_voip_publish_event(const struct qmodem_voip_call *call,
			       const char *event, void *opaque)
{
	struct qmodem_voip_context *app = opaque;
	struct qmodem_voip_completed_call completed;
	struct blob_buf buffer = { 0 };
	if (qmodem_voip_call_get_completed(&app->call, &completed)) {
		if (qmodem_voip_call_history_append(history_file_path(),
			&completed) == 0)
			qmodem_voip_call_ack_completed(&app->call);
		else
			syslog(LOG_ERR, "unable to persist completed call history");
	}
	if (call->state != QMODEM_VOIP_ACTIVE)
		qmodem_voip_cancel_pending_dtmf(app, UBUS_STATUS_NOT_SUPPORTED,
						"invalid_state",
						"call ended while sending DTMF");
	if (call->state == QMODEM_VOIP_ACTIVE &&
	    app->media.backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL &&
	    app->serial_active_arm_attempts == 0) {
		app->serial_active_generation++;
		app->serial_active_arm_attempts = 1;
	}
	if (app->media.backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL &&
	    (call->state == QMODEM_VOIP_EARLY_MEDIA ||
	     call->state == QMODEM_VOIP_ACTIVE))
		qmodem_voip_serial_set_attached(&app->media, 1);
	/* A normal call must not schedule a voice-server restart.  On this
	 * firmware the dependency restart can take over a minute; arming it from
	 * ringing/active/terminating therefore makes the next call fail with
	 * "modem voice service is recovering" even though the previous call ended
	 * cleanly.  Recovery is reserved for a media safety failure, which moves
	 * the call into FAULT and is followed by the normal idle transition. */
	if (call->state == QMODEM_VOIP_IDLE ||
	    call->state == QMODEM_VOIP_TERMINATING ||
	    call->state == QMODEM_VOIP_DISABLED ||
	    call->state == QMODEM_VOIP_FAULT) {
		app->serial_active_arm_attempts = 0;
		app->serial_active_generation++;
		if (app->rtp.active)
			qmodem_voip_rtp_release(&app->rtp);
		qmodem_voip_media_socket_release(&app->media_sock);
	}
	if ((call->state == QMODEM_VOIP_IDLE ||
	     call->state == QMODEM_VOIP_TERMINATING ||
	     call->state == QMODEM_VOIP_DISABLED ||
	     call->state == QMODEM_VOIP_FAULT) &&
	    app->media.backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL) {
		qmodem_voip_serial_set_attached(&app->media, 0);
		qmodem_voip_serial_reset_stream(&app->media);
	}
	qmodem_voip_media_sync();
	blob_buf_init(&buffer, 0);
	blobmsg_add_string(&buffer, "event", event);
	qmodem_voip_add_redacted_status(&buffer, call);
	(void)ubus_send_event(app->ubus, "qmodem_voip.call", buffer.head);
	blob_buf_free(&buffer);
}

int qmodem_voip_correlation_parse(const char *value)
{
	if (!value || strcmp(value, "response") == 0)
		return QMODEM_VOIP_CORR_RESPONSE;
	if (strcmp(value, "terminal") == 0)
		return QMODEM_VOIP_CORR_TERMINAL;
	if (strcmp(value, "ambiguous") == 0)
		return QMODEM_VOIP_CORR_AMBIGUOUS;
	return QMODEM_VOIP_CORR_IDLE;
}

void at_line_event(struct ubus_context *ubus,
		   struct ubus_event_handler *handler,
		   const char *type, struct blob_attr *message)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	static const struct blobmsg_policy policy[] = {
		{ .name = "port", .type = BLOBMSG_TYPE_STRING },
		{ .name = "restart_epoch", .type = BLOBMSG_TYPE_INT64 },
		{ .name = "sequence", .type = BLOBMSG_TYPE_INT64 },
		{ .name = "raw_line", .type = BLOBMSG_TYPE_STRING },
		{ .name = "correlation", .type = BLOBMSG_TYPE_STRING },
		{ .name = "command_id", .type = BLOBMSG_TYPE_INT64 },
		{ .name = "drop_count", .type = BLOBMSG_TYPE_INT64 }
	};
	struct blob_attr *values[ARRAY_SIZE(policy)] = { 0 };
	const char *correlation;
	uint64_t command_id = 0;
	(void)handler;
	(void)type;
	blobmsg_parse(policy, ARRAY_SIZE(policy), values, blob_data(message),
		      blob_len(message));
	if (!values[0] || !values[1] || !values[2] || !values[3])
		return;
	if (values[5])
		command_id = blobmsg_get_u64(values[5]);
	correlation = values[4] ? blobmsg_get_string(values[4]) : NULL;
	/* Sequence numbers cover every line on the selected port, including
	 * echoes and unsolicited lines. Filtering those here invents gaps and
	 * can reconcile an answered call back to idle. The call reducer filters
	 * other ports and deduplicates the matching URC notification. */
	app->command_failed = 0;
	app->command_rejected = 0;
	app->last_at_error[0] = '\0';
	(void)qmodem_voip_line(&app->call, blobmsg_get_string(values[0]),
			       blobmsg_get_u64(values[1]), blobmsg_get_u64(values[2]),
			       blobmsg_get_string(values[3]),
			       qmodem_voip_correlation_parse(correlation), command_id,
			       values[6] ? blobmsg_get_u64(values[6]) : 0,
			       qmodem_voip_issue_at, qmodem_voip_publish_event, app);
	if (app->command_failed) {
		app->call.state = QMODEM_VOIP_FAULT;
		qmodem_voip_call_touch(&app->call);
		qmodem_voip_publish_event(&app->call, "fault", app);
	}
	(void)ubus;
}

void at_urc_event(struct ubus_context *ubus,
		  struct ubus_event_handler *handler,
		  const char *type, struct blob_attr *message)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	static const struct blobmsg_policy policy[] = {
		{ .name = "port", .type = BLOBMSG_TYPE_STRING },
		{ .name = "owner", .type = BLOBMSG_TYPE_STRING },
		{ .name = "raw_line", .type = BLOBMSG_TYPE_STRING },
		{ .name = "restart_epoch", .type = BLOBMSG_TYPE_INT64 },
		{ .name = "sequence", .type = BLOBMSG_TYPE_INT64 },
		{ .name = "drop_count", .type = BLOBMSG_TYPE_INT64 }
	};
	struct blob_attr *values[ARRAY_SIZE(policy)] = { 0 };
	(void)ubus;
	(void)handler;
	(void)type;
	blobmsg_parse(policy, ARRAY_SIZE(policy), values, blob_data(message),
		      blob_len(message));
	if (!values[0] || !values[1] || !values[2] || !values[3] || !values[4] ||
	    strcmp(blobmsg_get_string(values[1]), "qmodem.voip") != 0)
		return;
	app->command_failed = 0;
	app->command_rejected = 0;
	app->last_at_error[0] = '\0';
	(void)qmodem_voip_line(&app->call, blobmsg_get_string(values[0]),
			       blobmsg_get_u64(values[3]), blobmsg_get_u64(values[4]),
			       blobmsg_get_string(values[2]), QMODEM_VOIP_CORR_IDLE, 0,
			       values[5] ? blobmsg_get_u64(values[5]) : 0,
			       qmodem_voip_issue_at, qmodem_voip_publish_event, app);
	if (app->command_failed) {
		app->call.state = QMODEM_VOIP_FAULT;
		qmodem_voip_call_touch(&app->call);
		qmodem_voip_publish_event(&app->call, "fault", app);
	}
}

void qmodem_voip_call_timer(struct uloop_timeout *timeout)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	static unsigned active_poll_waits;
	static enum qmodem_voip_state active_poll_state;
	static unsigned idle_poll_waits;
	(void)timeout;
	if (app->call.state == QMODEM_VOIP_ACTIVE &&
	    app->media.backend == QMODEM_VOIP_MEDIA_BACKEND_SERIAL &&
	    app->serial_active_arm_attempts > 0 &&
	    app->serial_active_arm_attempts <= 3) {
		if (start_serial_arm(app) != 0) {
			app->call.state = QMODEM_VOIP_FAULT;
			qmodem_voip_call_touch(&app->call);
			qmodem_voip_publish_event(&app->call, "fault", app);
		}
	}
	if (app->serial_arm_process.pending) {
		uloop_timeout_set(&app->call_timer, 1000);
		return;
	}
	if (app->call.enabled &&
	    (app->call.state == QMODEM_VOIP_RECOVERING || app->at_recovery_pending)) {
		uint64_t now_ms = monotonic_ms();
		if (app->call.state == QMODEM_VOIP_IDLE) {
			app->at_recovery_pending = 0;
			app->at_recovery_attempts = 0;
			app->at_recovery_next_ms = 0;
		} else if (!app->at_recovery_next_ms || now_ms >= app->at_recovery_next_ms) {
			if (app->at_recovery_attempts >= 5U) {
				app->call.reconcile_pending = 0;
				app->call.reconcile_command_id = 0;
				app->at_recovery_pending = 0;
				app->at_recovery_attempts = 0;
				app->at_recovery_next_ms = 0;
				if (app->serial_fault_pending || app->native_media_fault_pending) {
					app->call.state = QMODEM_VOIP_IDLE;
					qmodem_voip_call_touch(&app->call);
				}
			} else {
				app->at_recovery_attempts++;
				app->at_recovery_next_ms = now_ms + 2000ULL;
				app->command_failed = 0;
				app->command_rejected = 0;
				app->last_at_error[0] = '\0';
				abort_async_at(app, 1);
				(void)qmodem_voip_start_recovery(&app->call, qmodem_voip_issue_at, app);
			}
		}
	}
	if (app->call.enabled &&
	    (app->call.state == QMODEM_VOIP_OUTGOING_SETUP ||
	     app->call.state == QMODEM_VOIP_INCOMING_RINGING ||
	     app->call.state == QMODEM_VOIP_EARLY_MEDIA ||
	     app->call.state == QMODEM_VOIP_ACTIVE ||
	     app->call.state == QMODEM_VOIP_TERMINATING)) {
		idle_poll_waits = 0;
		if (active_poll_state != app->call.state) {
			active_poll_state = app->call.state;
			active_poll_waits = 0;
		}
		if (!app->dtmf_pending) {
			if (app->call.reconcile_pending && ++active_poll_waits >= 5U) {
				if (app->idle_at.pending && app->ubus) {
					ubus_abort_request(app->ubus, &app->idle_at_request);
					qmodem_voip_at_direct_done(&app->idle_at, 0);
				}
				app->call.idle_poll = 0;
				app->call.reconcile_pending = 0;
				app->call.reconcile_command_id = 0;
				active_poll_waits = 0;
			}
			if (!app->call.reconcile_pending) {
				active_poll_waits = 0;
				app->command_failed = 0;
				app->command_rejected = 0;
				app->last_at_error[0] = '\0';
				(void)qmodem_voip_poll_active(&app->call, qmodem_voip_issue_idle_at, app);
				if (app->command_failed) {
					app->call.idle_poll = 0;
					app->call.reconcile_pending = 0;
					app->call.reconcile_command_id = 0;
				}
			}
		}
	} else if (app->call.enabled && app->call.state == QMODEM_VOIP_IDLE &&
		   app->media.profile.idle_clcc_poll) {
		active_poll_state = QMODEM_VOIP_IDLE;
		active_poll_waits = 0;
		if (app->call.reconcile_pending && ++idle_poll_waits >= 5U) {
			if (app->idle_at.pending && app->ubus) {
				ubus_abort_request(app->ubus, &app->idle_at_request);
				qmodem_voip_at_direct_done(&app->idle_at, 0);
			}
			app->call.idle_poll = 0;
			app->call.reconcile_pending = 0;
			app->call.reconcile_command_id = 0;
			idle_poll_waits = 0;
		}
		if (!app->call.reconcile_pending && !qscan_lock_active(app->modem_id)) {
			idle_poll_waits = 0;
			app->command_failed = 0;
			app->command_rejected = 0;
			app->last_at_error[0] = '\0';
			(void)qmodem_voip_poll_idle(&app->call, qmodem_voip_issue_idle_at, app);
			if (app->command_failed) {
				app->call.idle_poll = 0;
				app->call.reconcile_pending = 0;
				app->call.reconcile_command_id = 0;
			}
		}
	} else {
		active_poll_state = app->call.state;
		active_poll_waits = 0;
		idle_poll_waits = 0;
	}
	uloop_timeout_set(&app->call_timer, 1000);
}

static const struct ubus_method methods[] = {
	UBUS_METHOD_NOARG("status", status_method),
	UBUS_METHOD_NOARG("capabilities", capabilities_method),
	UBUS_METHOD_NOARG("reprobe_audio", reprobe_audio_method),
	UBUS_METHOD_NOARG("enable", enable_method),
	UBUS_METHOD_NOARG("disable", disable_method),
	UBUS_METHOD("originate", action_method, action_policy),
	UBUS_METHOD("answer", action_method, action_policy),
	UBUS_METHOD("reject", action_method, action_policy),
	UBUS_METHOD("hangup", action_method, action_policy),
	UBUS_METHOD("send_dtmf", action_method, action_policy),
	UBUS_METHOD_NOARG("call_history", call_history_method),
	UBUS_METHOD("delete_call_history", delete_call_history_method, delete_history_policy),
	UBUS_METHOD_NOARG("clear_call_history", clear_call_history_method),
	UBUS_METHOD("issue_media_token", qmodem_voip_media_token_method, qmodem_voip_media_token_policy),
	UBUS_METHOD("issue_socket_session", qmodem_voip_socket_session_method, qmodem_voip_socket_session_policy),
	UBUS_METHOD("attach_rtp", qmodem_voip_rtp_attach_method, qmodem_voip_rtp_policy),
	UBUS_METHOD_NOARG("release_rtp", qmodem_voip_rtp_release_method)
};

struct ubus_object_type qmodem_voip_object_type =
	UBUS_OBJECT_TYPE("qmodem_voip", methods);
