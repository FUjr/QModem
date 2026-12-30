#define _POSIX_C_SOURCE 200809L

#include "daemon_core.h"
#include "media_manager.h"
#include "modem_profile.h"

#include <libubox/uloop.h>
#include <libubus.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <syslog.h>
#include <unistd.h>

static void signal_handler(int signal_number)
{
	(void)signal_number;
	qmodem_voip_ctxt.stop = 1;
	uloop_end();
}

int main(int argc, char **argv)
{
	struct qmodem_voip_context *app = &qmodem_voip_ctxt;
	struct sigaction action = { 0 };
	const char *media_address = NULL;
	const char *media_cert = NULL;
	const char *media_key = NULL;
	const char *socket_path = NULL;
	const char *start_enabled_arg = NULL;
	const char *group_arg = NULL;
	const char *modem_id_arg = NULL;
	unsigned media_port = 9443U;
	int i;
	int result;
	for (i = 1; i < argc; i++) {
		if (strcmp(argv[i], "--media-address") == 0 && i + 1 < argc)
			media_address = argv[++i];
		else if (strcmp(argv[i], "--media-cert") == 0 && i + 1 < argc)
			media_cert = argv[++i];
		else if (strcmp(argv[i], "--media-key") == 0 && i + 1 < argc)
			media_key = argv[++i];
		else if (strcmp(argv[i], "--media-socket-path") == 0 && i + 1 < argc)
			socket_path = argv[++i];
		else if (strcmp(argv[i], "--start-enabled") == 0 && i + 1 < argc)
			start_enabled_arg = argv[++i];
		else if (strcmp(argv[i], "--group") == 0 && i + 1 < argc)
			group_arg = argv[++i];
		else if (strcmp(argv[i], "--modem-id") == 0 && i + 1 < argc)
			modem_id_arg = argv[++i];
		else if (strcmp(argv[i], "--media-port") == 0 && i + 1 < argc) {
			char *end = NULL;
			unsigned long parsed = strtoul(argv[++i], &end, 10);
			if (!end || *end || parsed < 1024UL || parsed > 65535UL)
				return 1;
			media_port = (unsigned)parsed;
		} else {
			return 1;
		}
	}
	if (!media_address || !media_cert || !media_key || !socket_path ||
	    !start_enabled_arg ||
	    (strcmp(start_enabled_arg, "0") != 0 && strcmp(start_enabled_arg, "1") != 0) ||
	    (media_cert[0] == '\0') != (media_key[0] == '\0') ||
	    !socket_path[0] || strlen(socket_path) >= QMODEM_VOIP_MEDIA_SOCKET_PATH_MAX)
		return 1;
	strcpy(app->object_name, "qmodem_voip");
	strcpy(app->journal_path, "/var/lib/qmodem_voip/modem-safety.journal");
	strcpy(app->history_path, "/var/lib/qmodem_voip/call-history.json");
	if (group_arg || modem_id_arg) {
		if (!group_arg || !group_arg[0] || strlen(group_arg) >= 48 ||
		    !modem_id_arg || !modem_id_arg[0] || strlen(modem_id_arg) >= 48)
			return 1;
		if (strspn(group_arg, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_") != strlen(group_arg) ||
		    strspn(modem_id_arg, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_") != strlen(modem_id_arg))
			return 1;
		strcpy(app->group, group_arg);
		strcpy(app->modem_id, modem_id_arg);
		snprintf(app->object_name, sizeof(app->object_name), "qmodem.voip.%s", app->group);
		snprintf(app->journal_path, sizeof(app->journal_path), "/var/lib/qmodem_voip/%s/modem-safety.journal", app->group);
		snprintf(app->history_path, sizeof(app->history_path), "/var/lib/qmodem_voip/%s/call-history.json", app->group);
		setenv("QMODEM_VOIP_GROUP", app->group, 1);
		setenv("QMODEM_VOIP_MODEM_ID", app->modem_id, 1);
		setenv("QMODEM_VOIP_JOURNAL", app->journal_path, 1);
	} else {
		const char *mid = getenv("QMODEM_VOIP_MODEM_ID");
		if (mid && mid[0] && strlen(mid) < sizeof(app->modem_id) &&
		    strspn(mid, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_") == strlen(mid))
			strcpy(app->modem_id, mid);
	}
	openlog("qmodem_voip", LOG_PID, LOG_DAEMON);
	qmodem_voip_call_init(&app->call);
	app->start_enabled = strcmp(start_enabled_arg, "1") == 0;
	(void)snprintf(app->media_socket_path, sizeof(app->media_socket_path),
		"%s", socket_path);
	qmodem_voip_profile_select(&app->media.profile, QMODEM_VOIP_PROFILE_PATH);
	syslog(LOG_INFO, "profile %s method=%s",
		app->media.profile.model, app->media.profile.method);
	app->rtp.fd = -1;
	app->cap_stdout_fd = -1;
	app->cap_stderr_fd = -1;
	app->browser.media_port = media_port;
	if (qmodem_voip_browser_configure(&app->browser, &app->media, media_address, media_cert, media_key) != 0)
		return 1;
	if(app->group[0])snprintf(app->browser.socket_path,sizeof(app->browser.socket_path),"/var/run/qmodem_voip/%s/websocket.sock",app->group);
	if (uloop_init() != 0)
		return 1;
	app->ubus = ubus_connect(NULL);
	if (!app->ubus) {
		uloop_done();
		return 1;
	}
	ubus_add_uloop(app->ubus);
	app->object.name = app->object_name;
	app->object.type = &qmodem_voip_object_type;
	app->object.methods = qmodem_voip_object_type.methods;
	app->object.n_methods = qmodem_voip_object_type.n_methods;
	result = ubus_add_object(app->ubus, &app->object);
	if (result != 0) {
		ubus_free(app->ubus);
		uloop_done();
		return 1;
	}
	app->at_events.cb = at_line_event;
	if (ubus_register_event_handler(app->ubus, &app->at_events,
					"qmodem.at.line") != 0) {
		ubus_free(app->ubus);
		uloop_done();
		return 1;
	}
	app->urc_events.cb = at_urc_event;
	if (ubus_register_event_handler(app->ubus, &app->urc_events,
					"qmodem.at.urc") != 0) {
		ubus_free(app->ubus);
		uloop_done();
		return 1;
	}
	app->browser_timer.cb = qmodem_voip_browser_timer;
	app->call_timer.cb = qmodem_voip_call_timer;
	uloop_timeout_set(&app->call_timer, 1000);
	app->activation_timer.cb = qmodem_voip_activation_timer;
	app->restart_timer.cb = qmodem_voip_restart_timer;
	if (qmodem_voip_media_manager_init(app) != 0) {
		ubus_free(app->ubus);
		uloop_done();
		return 1;
	}
	if (app->start_enabled)
		uloop_timeout_set(&app->activation_timer, 0);
	action.sa_handler = signal_handler;
	sigemptyset(&action.sa_mask);
	sigaction(SIGTERM, &action, NULL);
	sigaction(SIGINT, &action, NULL);
	uloop_run();
	uloop_timeout_cancel(&app->cap_timeout);
	if (app->cap_proc.pending) {
		pid_t cap_pid = app->cap_proc.pid;
		if (cap_pid > 1)
			(void)kill(-cap_pid, SIGKILL);
		uloop_process_delete(&app->cap_proc);
		if (cap_pid > 1)
			(void)waitpid(cap_pid, NULL, WNOHANG);
	}
	qmodem_voip_cancel_pending_dtmf(app, UBUS_STATUS_UNKNOWN_ERROR,
					"at_failed", "daemon shutting down");
	uloop_done();
	if (app->cap_stdout_fd >= 0) {
		(void)close(app->cap_stdout_fd);
		app->cap_stdout_fd = -1;
	}
	if (app->cap_stderr_fd >= 0) {
		(void)close(app->cap_stderr_fd);
		app->cap_stderr_fd = -1;
	}
	qmodem_voip_media_manager_shutdown(app);
	ubus_free(app->ubus);
	closelog();
	return app->stop ? 0 : 1;
}
