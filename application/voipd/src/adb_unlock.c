#define _GNU_SOURCE

#include <crypt.h>
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <syslog.h>
#include <sys/wait.h>
#include <unistd.h>

#define AT_ADAPTER "/usr/lib/qmodem_voip/at_daemon_adapter.sh"
#define ADB_KEY_TEXT "SH_adb_quectel"
#define MAX_OUTPUT 512

static int run_capture_timeout(const char *program, char *const argv[], char *output,
			       size_t output_size, unsigned timeout_seconds)
{
	int pipe_fd[2];
	pid_t child;
	ssize_t used = 0;
	int status = 0;
	int waited;

	if (!program || !argv || !output || output_size < 2 || pipe(pipe_fd) != 0)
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
		close(pipe_fd[1]);
		if (timeout_seconds)
			alarm(timeout_seconds);
		execv(program, argv);
		_exit(127);
	}
	close(pipe_fd[1]);
	while (used < (ssize_t)output_size - 1) {
		ssize_t received = read(pipe_fd[0], output + used,
			output_size - 1U - (size_t)used);
		if (received > 0) {
			used += received;
			continue;
		}
		if (received < 0 && errno == EINTR)
			continue;
		break;
	}
	output[used > 0 ? used : 0] = '\0';
	close(pipe_fd[0]);
	while ((waited = waitpid(child, &status, 0)) < 0 && errno == EINTR)
		;
	if (waited < 0)
		return -1;
	return WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : -1;
}

static int run_capture(const char *program, char *const argv[], char *output,
		       size_t output_size)
{
	return run_capture_timeout(program, argv, output, output_size, 0);
}

static int adapter_at(const char *command, char *output, size_t output_size)
{
	char *const argv[] = { (char *)AT_ADAPTER, "at", (char *)command, NULL };
	return run_capture(AT_ADAPTER, argv, output, output_size);
}

static int adb_key(const char *response, char *key, size_t key_size)
{
	const char *prefix = "+QADBKEY:";
	const char *value;
	char serial[64];
	char salt[80];
	const char *hashed;
	size_t prefix_length;
	char *end;

	if (!response || !key || key_size < 16 ||
		!(value = strstr(response, prefix)))
		return -1;
	value += strlen(prefix);
	while (isspace((unsigned char)*value))
		value++;
	if (snprintf(serial, sizeof(serial), "%s", value) < 0)
		return -1;
	end = serial + strcspn(serial, "\r\n ,");
	*end = '\0';
	if (!serial[0] || strlen(serial) >= sizeof(salt) - 5U)
		return -1;
	for (value = serial; *value; value++)
		if (!isalnum((unsigned char)*value) && *value != '_' && *value != '-')
			return -1;
	if (snprintf(salt, sizeof(salt), "$1$%s$", serial) < 0)
		return -1;
	hashed = crypt(ADB_KEY_TEXT, salt);
	if (!hashed)
		return -1;
	prefix_length = strlen(salt);
	if (strncmp(hashed, salt, prefix_length) != 0 || strlen(hashed) < prefix_length + 15U)
		return -1;
	memcpy(key, hashed + prefix_length, 15U);
	key[15] = '\0';
	return 0;
}

int main(int argc, char **argv)
{
	char response[MAX_OUTPUT];
	char key[16];
	char command[MAX_OUTPUT + 32];

	openlog("qmodem_voip_adb", LOG_PID, LOG_DAEMON);
	if (argc != 2 || strcmp(argv[1], "authorize") != 0)
		return 64;
	if (adapter_at("AT+QADBKEY?", response, sizeof(response)) != 0 ||
		adb_key(response, key, sizeof(key)) != 0)
		return 1;
	(void)snprintf(command, sizeof(command), "AT+QADBKEY=\"%s\"", key);
	/* Authorize a composition write over AT without enabling ADB or resetting USB. */
	return adapter_at(command, response, sizeof(response)) == 0 ? 0 : 1;
}
