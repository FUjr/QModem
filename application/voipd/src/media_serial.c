#define _POSIX_C_SOURCE 200809L

#include "media_serial.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

static uint64_t serial_mono_ms(void)
{
	struct timespec now;
	if (clock_gettime(CLOCK_MONOTONIC, &now) != 0)
		return 0;
	return (uint64_t)now.tv_sec * 1000ULL + (uint64_t)now.tv_nsec / 1000000ULL;
}

static int iface_is_diag(const char *iface_dir)
{
	char p[544], cls[16] = { 0 }, sub[16] = { 0 }, proto[16] = { 0 };
	FILE *f;
	int n;
	n = snprintf(p, sizeof(p), "%s/bInterfaceClass", iface_dir);
	if (n < 0 || (size_t)n >= sizeof(p)) return 0;
	f = fopen(p, "r"); if (!f) return 0;
	if (!fgets(cls, sizeof(cls), f)) { fclose(f); return 0; }
	fclose(f);
	n = snprintf(p, sizeof(p), "%s/bInterfaceSubClass", iface_dir);
	if (n < 0 || (size_t)n >= sizeof(p)) return 0;
	f = fopen(p, "r"); if (!f) return 0;
	if (!fgets(sub, sizeof(sub), f)) { fclose(f); return 0; }
	fclose(f);
	n = snprintf(p, sizeof(p), "%s/bInterfaceProtocol", iface_dir);
	if (n < 0 || (size_t)n >= sizeof(p)) return 0;
	f = fopen(p, "r"); if (!f) return 0;
	if (!fgets(proto, sizeof(proto), f)) { fclose(f); return 0; }
	fclose(f);
	cls[strcspn(cls, "\r\n")] = '\0';
	sub[strcspn(sub, "\r\n")] = '\0';
	proto[strcspn(proto, "\r\n")] = '\0';
	return strcasecmp(cls, "ff") == 0 && strcasecmp(sub, "ff") == 0 &&
		(strcasecmp(proto, "30") == 0 || strcasecmp(proto, "ff") == 0);
}

static int slot_has_rndis(const char *sysfs_root, const char *slot)
{
	DIR *entries;
	struct dirent *entry;
	char prefix[80], p[544], cls[16], sub[16], proto[16];
	int found = 0, n;
	if (snprintf(prefix, sizeof(prefix), "%s:", slot) < 0)
		return 0;
	entries = opendir(sysfs_root);
	if (!entries)
		return 0;
	while ((entry = readdir(entries))) {
		if (strncmp(entry->d_name, prefix, strlen(prefix)) != 0)
			continue;
		n = snprintf(p, sizeof(p), "%s/%s/bInterfaceClass", sysfs_root, entry->d_name);
		if (n < 0 || (size_t)n >= sizeof(p)) continue;
		FILE *f = fopen(p, "r");
		if (!f) continue;
		if (!fgets(cls, sizeof(cls), f)) { fclose(f); continue; }
		fclose(f);
		n = snprintf(p, sizeof(p), "%s/%s/bInterfaceSubClass", sysfs_root, entry->d_name);
		if (n < 0 || (size_t)n >= sizeof(p)) continue;
		f = fopen(p, "r");
		if (!f) continue;
		if (!fgets(sub, sizeof(sub), f)) { fclose(f); continue; }
		fclose(f);
		proto[0] = '\0';
		n = snprintf(p, sizeof(p), "%s/%s/bInterfaceProtocol", sysfs_root, entry->d_name);
		if (n >= 0 && (size_t)n < sizeof(p)) {
			f = fopen(p, "r");
			if (f) {
				if (!fgets(proto, sizeof(proto), f))
					proto[0] = '\0';
				fclose(f);
			}
		}
		cls[strcspn(cls, "\r\n")] = '\0';
		sub[strcspn(sub, "\r\n")] = '\0';
		proto[strcspn(proto, "\r\n")] = '\0';
		if ((strcasecmp(cls, "e0") == 0 && strcasecmp(sub, "01") == 0) ||
		    (strcasecmp(cls, "02") == 0 && strcasecmp(sub, "02") == 0 &&
		     strcasecmp(proto, "ff") == 0)) {
			found = 1;
			break;
		}
	}
	closedir(entries);
	return found;
}

static void serial_detach_impl(struct qmodem_voip_media_engine *engine)
{
	qmodem_voip_serial_set_attached(engine, 0);
}

static const struct qmodem_voip_media_ops serial_media_ops = {
	.name = "serial_pcm",
	.capture = qmodem_voip_serial_capture,
	.playback = qmodem_voip_serial_playback,
	.detach = serial_detach_impl,
	.close = qmodem_voip_serial_close
};

static int read_line(const char *path, char *value, size_t size)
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

static int valid_slot(const char *slot)
{
	const unsigned char *cursor = (const unsigned char *)slot;
	if (!slot || !slot[0] || strlen(slot) >= 64)
		return 0;
	while (*cursor) {
		if ((*cursor < '0' || *cursor > '9') && *cursor != '-' && *cursor != '.')
			return 0;
		cursor++;
	}
	return 1;
}

static int valid_hex_id(const char *value)
{
	size_t len = value ? strlen(value) : 0;
	return len > 0 && len <= 4 &&
		strspn(value, "0123456789abcdefABCDEF") == len;
}

static int modem_identity(const char *root, const char *slot, const char *expected_usb_id)
{
	char path[512];
	char value[128];
	char exp_vendor[8] = { 0 };
	char exp_product[8] = { 0 };
	int check_exact = 0;

	if (expected_usb_id && expected_usb_id[0] && strcmp(expected_usb_id, "*") != 0) {
		const char *colon = strchr(expected_usb_id, ':');
		size_t vlen;
		if (!colon)
			return -1;
		vlen = (size_t)(colon - expected_usb_id);
		if (vlen == 0 || vlen > 4 || strlen(colon + 1) == 0 || strlen(colon + 1) > 4)
			return -1;
		memcpy(exp_vendor, expected_usb_id, vlen);
		exp_vendor[vlen] = '\0';
		(void)snprintf(exp_product, sizeof(exp_product), "%s", colon + 1);
		if (!valid_hex_id(exp_vendor) || !valid_hex_id(exp_product))
			return -1;
		check_exact = 1;
	}
	(void)snprintf(path, sizeof(path), "%s/%s/idVendor", root, slot);
	if (read_line(path, value, sizeof(value)) || !valid_hex_id(value))
		return -1;
	if (check_exact && strcasecmp(value, exp_vendor) != 0)
		return -1;
	(void)snprintf(path, sizeof(path), "%s/%s/idProduct", root, slot);
	if (read_line(path, value, sizeof(value)) || !valid_hex_id(value))
		return -1;
	if (check_exact && strcasecmp(value, exp_product) != 0)
		return -1;
	return 0;
}

static int tty_name_matches(const char *name, const char *tty_prefix)
{
	if (!name)
		return 0;
	if (tty_prefix && tty_prefix[0])
		return strncmp(name, tty_prefix, strlen(tty_prefix)) == 0;
	return strncmp(name, "ttyUSB", 6) == 0 || strncmp(name, "ttyACM", 6) == 0;
}

static int tty_in_directory(const char *directory, const char *tty_prefix,
			    char *tty, size_t tty_size)
{
	DIR *entries = opendir(directory);
	struct dirent *entry;
	unsigned matches = 0;
	if (!entries)
		return -1;
	while ((entry = readdir(entries))) {
		if (!tty_name_matches(entry->d_name, tty_prefix))
			continue;
		if (strlen(entry->d_name) >= tty_size) {
			closedir(entries);
			return -1;
		}
		(void)snprintf(tty, tty_size, "%s", entry->d_name);
		matches++;
	}
	closedir(entries);
	return matches == 1 ? 0 : -1;
}

static int tty_for_interface(const char *interface, const char *tty_prefix,
			     char *tty, size_t tty_size)
{
	DIR *entries;
	struct dirent *entry;
	char path[784];
	unsigned matches = 0;

	if (snprintf(path, sizeof(path), "%s/tty", interface) >= (int)sizeof(path))
		return -1;
	if (tty_in_directory(path, tty_prefix, tty, tty_size) == 0)
		return 0;
	entries = opendir(interface);
	if (!entries)
		return -1;
	while ((entry = readdir(entries))) {
		if (!tty_name_matches(entry->d_name, tty_prefix))
			continue;
		if (snprintf(path, sizeof(path), "%s/%s/tty", interface,
			entry->d_name) >= (int)sizeof(path))
			continue;
		if (tty_in_directory(path, tty_prefix, tty, tty_size) == 0)
			matches++;
	}
	closedir(entries);
	return matches == 1 ? 0 : -1;
}

static int iface_matches(const char *actual, const char *expected)
{
	char *end_a = NULL, *end_e = NULL;
	unsigned long a, e;
	if (!actual || !actual[0])
		return 0;
	if (!expected || !expected[0])
		expected = "01";
	a = strtoul(actual, &end_a, 16);
	e = strtoul(expected, &end_e, 16);
	return end_a != actual && end_e != expected && a == e;
}

static int serial_discover_internal(const char *sysfs_root, const char *device_root,
				    const char *slot, const char *expected_usb_id,
				    const char *interface_number, const char *tty_prefix,
				    const char *exclude_at_port,
				    char *path, size_t path_size)
{
	DIR *entries;
	struct dirent *entry;
	char prefix[80];
	char candidate[512];
	char value[16];
	char tty[64];
	unsigned matches = 0;

	if (!sysfs_root || !device_root || !path || !path_size || !valid_slot(slot) ||
		modem_identity(sysfs_root, slot, expected_usb_id))
		return -1;
	if (snprintf(prefix, sizeof(prefix), "%s:", slot) < 0)
		return -1;
	entries = opendir(sysfs_root);
	if (!entries)
		return -1;
	while ((entry = readdir(entries))) {
		if (strncmp(entry->d_name, prefix, strlen(prefix)) != 0)
			continue;
		(void)snprintf(candidate, sizeof(candidate), "%s/%s/bInterfaceNumber",
			sysfs_root, entry->d_name);
		if (read_line(candidate, value, sizeof(value)) ||
		    !iface_matches(value, interface_number))
			continue;
		(void)snprintf(candidate, sizeof(candidate), "%s/%s", sysfs_root,
			entry->d_name);
		if (iface_is_diag(candidate))
			continue;
		if (tty_for_interface(candidate, tty_prefix, tty, sizeof(tty)))
			continue;
		if (snprintf(path, path_size, "%s/%s", device_root, tty) < 0 ||
			strlen(device_root) + strlen(tty) + 2U > path_size) {
			closedir(entries);
			return -1;
		}
		if (exclude_at_port && exclude_at_port[0] && strcmp(path, exclude_at_port) == 0)
			continue;
		matches++;
	}
	closedir(entries);
	return matches == 1 ? 0 : -1;
}

int qmodem_voip_serial_discover_ex(const char *sysfs_root, const char *device_root,
				   const char *slot, const char *expected_usb_id,
				   const char *interface_number, const char *tty_prefix,
				   char *path, size_t path_size)
{
	return serial_discover_internal(sysfs_root, device_root, slot,
		expected_usb_id, interface_number, tty_prefix,
		getenv("QMODEM_VOIP_AT_PORT"), path, path_size);
}

int qmodem_voip_serial_discover(const char *sysfs_root, const char *device_root,
				const char *slot, char *path, size_t path_size)
{
	return qmodem_voip_serial_discover_ex(sysfs_root, device_root, slot,
		NULL, "01", NULL, path, path_size);
}

static int nonblocking(int fd)
{
	int flags = fcntl(fd, F_GETFL);
	return flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0 ? -1 : 0;
}

int qmodem_voip_serial_adopt(struct qmodem_voip_media_engine *engine, int fd,
			     const char *path)
{
	size_t eff_transfer;
	if (!engine || engine->serial.active || engine->serial.lock_ready || engine->serial.thread_started ||
	    fd < 0 || !path || !path[0] || strlen(path) >= sizeof(engine->serial.path) ||
		nonblocking(fd) || engine->profile.frame_bytes == 0 ||
		engine->profile.frame_bytes > sizeof(engine->serial.capture))
		return -1;
	eff_transfer = engine->profile.transfer_bytes ?
		engine->profile.transfer_bytes : QMODEM_VOIP_SERIAL_TRANSFER_BYTES;
	if (eff_transfer == 0 || eff_transfer > sizeof(engine->serial.playback) ||
	    (size_t)(QMODEM_VOIP_SERIAL_FRAME_BYTES - 1U) > sizeof(engine->serial.playback) - eff_transfer)
		return -1;
	memset(&engine->serial, 0, sizeof(engine->serial));
	if (pthread_mutex_init(&engine->serial.lock, NULL) != 0)
		return -1;
	engine->serial.lock_ready = 1;
	engine->serial.fd = fd;
	engine->serial.active = 1;
	(void)snprintf(engine->serial.path, sizeof(engine->serial.path), "%s", path);
	engine->device.capture_rate = engine->profile.sample_rate;
	engine->device.playback_rate = engine->profile.sample_rate;
	engine->device.full_duplex = 1;
	engine->backend = QMODEM_VOIP_MEDIA_BACKEND_SERIAL;
	engine->ops = &serial_media_ops;
	atomic_store(&engine->serial_io_failed, 0);
	atomic_store(&engine->ready, 1);
	return 0;
}

static int serial_failure(struct qmodem_voip_media_engine *engine);

static void *serial_capture_thread(void *opaque)
{
	struct qmodem_voip_media_engine *engine = opaque;
	struct pollfd descriptor = { .fd = engine->serial.fd, .events = POLLIN };
	while (atomic_load(&engine->serial.running)) {
		uint64_t now_ms = serial_mono_ms();
		if (qmodem_voip_serial_capture(engine, now_ms) < 0 ||
		    !atomic_load(&engine->serial.running))
			break;
		descriptor.revents = 0;
		int ready = poll(&descriptor, 1, 20);
		if (ready > 0) {
			atomic_fetch_add(&engine->serial.poll_wakeups, 1);
			if ((descriptor.revents & POLLNVAL) ||
			    ((descriptor.revents & (POLLERR | POLLHUP)) &&
			     !(descriptor.revents & POLLIN))) {
				atomic_fetch_add(&engine->serial.read_errors, 1);
				(void)serial_failure(engine);
				break;
			}
		}
		if (ready < 0 && errno != EINTR) {
			atomic_fetch_add(&engine->serial.read_errors, 1);
			(void)serial_failure(engine);
			break;
		}
	}
	return NULL;
}

static int valid_tty_path(const char *p, const char *device_root,
			  char *tty_name, size_t tty_size)
{
	const char *base = NULL;
	const char *digits;
	size_t rlen;

	if (!p || !p[0] || strstr(p, ".."))
		return 0;
	if (!strncmp(p, "/dev/", 5)) {
		base = p + 5;
	} else if (device_root && device_root[0]) {
		rlen = strlen(device_root);
		while (rlen > 1 && device_root[rlen - 1] == '/')
			rlen--;
		if (!strncmp(p, device_root, rlen) && p[rlen] == '/')
			base = p + rlen + 1;
	}
	if (!base || strchr(base, '/'))
		return 0;
	if (!strncmp(base, "ttyUSB", 6) || !strncmp(base, "ttyACM", 6))
		digits = base + 6;
	else
		return 0;
	if (!digits[0])
		return 0;
	while (*digits) {
		if (*digits < '0' || *digits > '9')
			return 0;
		digits++;
	}
	if (strlen(base) >= tty_size)
		return 0;
	(void)snprintf(tty_name, tty_size, "%s", base);
	return 1;
}

static int tty_matches_slot_iface(const char *sysfs_root, const char *slot,
				  const char *expected_usb_id, const char *tty_name,
				  const char *pref_if)
{
	DIR *entries;
	struct dirent *entry;
	char prefix[80];
	char candidate[512];
	char ifdir[512];
	char ifnum[16];
	int found = 0;

	if (!sysfs_root || !tty_name || !tty_name[0] || !valid_slot(slot) ||
	    modem_identity(sysfs_root, slot, expected_usb_id))
		return -1;
	if (snprintf(prefix, sizeof(prefix), "%s:", slot) < 0)
		return -1;
	entries = opendir(sysfs_root);
	if (!entries)
		return -1;
	while ((entry = readdir(entries))) {
		int direct = 0;
		if (strncmp(entry->d_name, prefix, strlen(prefix)) != 0)
			continue;
		if (snprintf(ifdir, sizeof(ifdir), "%s/%s", sysfs_root, entry->d_name) < 0)
			continue;
		if (snprintf(candidate, sizeof(candidate), "%s/%s", ifdir, tty_name) >= 0 &&
		    access(candidate, F_OK) == 0)
			direct = 1;
		else if (snprintf(candidate, sizeof(candidate), "%s/tty/%s", ifdir, tty_name) >= 0 &&
			 access(candidate, F_OK) == 0)
			direct = 1;
		if (!direct)
			continue;
		if (iface_is_diag(ifdir))
			continue;
		if (pref_if && pref_if[0]) {
			if (snprintf(candidate, sizeof(candidate), "%s/bInterfaceNumber", ifdir) < 0 ||
			    read_line(candidate, ifnum, sizeof(ifnum)))
				continue;
			if (!iface_matches(ifnum, pref_if)) {
				if (!(strcmp(pref_if, "01") == 0 &&
				      slot_has_rndis(sysfs_root, slot) &&
				      iface_matches(ifnum, "03")))
					continue;
			}
		}
		found = 1;
		break;
	}
	closedir(entries);
	return found ? 0 : -1;
}

int qmodem_voip_serial_start(struct qmodem_voip_media_engine *engine,
			     const char *sysfs_root, const char *device_root,
			     const char *slot)
{
	char path[256];
	char tty_name[64];
	const char *explicit_dev = getenv("QMODEM_VOIP_PCM_DEVICE");
	const char *hint_port = getenv("QMODEM_VOIP_PCM_PORT");
	const char *live_at;
	struct termios settings;
	int fd = -1;

	if (!engine)
		return -1;
	if (!device_root || !device_root[0])
		device_root = "/dev";
	if (!engine->profile.frame_bytes)
		qmodem_voip_profile_default(&engine->profile);
	live_at = engine->at_port[0] ? engine->at_port : getenv("QMODEM_VOIP_AT_PORT");
	if (explicit_dev && explicit_dev[0]) {
		size_t rlen = strlen(device_root);
		while (rlen > 1 && device_root[rlen - 1] == '/')
			rlen--;
		if (!valid_tty_path(explicit_dev, device_root, tty_name, sizeof(tty_name)))
			return -1;
		if (snprintf(path, sizeof(path), "%.*s/%s", (int)rlen, device_root, tty_name) < 0 ||
		    rlen + strlen(tty_name) + 2U > sizeof(path))
			return -1;
		fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
		if (fd < 0)
			return -1;
	} else {
		size_t rlen = strlen(device_root);
		while (rlen > 1 && device_root[rlen - 1] == '/')
			rlen--;
		if (hint_port && hint_port[0] &&
		    valid_tty_path(hint_port, device_root, tty_name, sizeof(tty_name)) &&
		    tty_matches_slot_iface(sysfs_root, slot, engine->profile.usb_id,
					   tty_name, engine->profile.interface_number_str) == 0 &&
		    snprintf(path, sizeof(path), "%.*s/%s", (int)rlen, device_root, tty_name) > 0 &&
		    rlen + strlen(tty_name) + 2U <= sizeof(path) &&
		    !(live_at && live_at[0] && strcmp(path, live_at) == 0)) {
			fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
		}
		if (fd < 0) {
			const char *pref_if = engine->profile.interface_number_str[0] ?
				engine->profile.interface_number_str : "01";
			if (serial_discover_internal(sysfs_root, device_root, slot,
			    engine->profile.usb_id, pref_if,
			    engine->profile.tty_prefix, live_at,
			    path, sizeof(path))) {
				/* RNDIS +2 offset shifts Quectel NMEA/PCM interface 01 -> 03 */
				if (strcmp(pref_if, "01") == 0 && slot_has_rndis(sysfs_root, slot) &&
				    serial_discover_internal(sysfs_root, device_root, slot,
					engine->profile.usb_id, "03",
					engine->profile.tty_prefix, live_at,
					path, sizeof(path)) == 0) {
					/* found shifted PCM port */
				} else {
					return -1;
				}
			}
			if (live_at && live_at[0] && strcmp(path, live_at) == 0)
				return -1;
			fd = open(path, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
			if (fd < 0)
				return -1;
		}
	}
	if (tcgetattr(fd, &settings) < 0) {
		close(fd);
		return -1;
	}
	settings.c_iflag &= ~(IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR |
		ICRNL | IXON | IXOFF | IXANY);
	settings.c_oflag &= ~OPOST;
	settings.c_lflag &= ~(ECHO | ECHONL | ICANON | ISIG | IEXTEN);
	settings.c_cflag &= ~(CSIZE | PARENB);
#ifdef CRTSCTS
	settings.c_cflag &= ~CRTSCTS;
#endif
	settings.c_cflag |= CS8 | CLOCAL | CREAD;
	settings.c_cc[VMIN] = 1;
	settings.c_cc[VTIME] = 0;
	if (tcsetattr(fd, TCSANOW, &settings) < 0 ||
		qmodem_voip_serial_adopt(engine, fd, path)) {
		close(fd);
		return -1;
	}
	atomic_store(&engine->serial.running, 1);
	engine->serial.thread_started = 1;
	if (pthread_create(&engine->serial.thread, NULL, serial_capture_thread,
		engine) != 0) {
		engine->serial.thread_started = 0;
		atomic_store(&engine->serial.running, 0);
		atomic_store(&engine->ready, 0);
		atomic_store(&engine->serial_io_failed, 1);
		qmodem_voip_serial_close(engine);
		return -1;
	}
	(void)snprintf(engine->device.slot, sizeof(engine->device.slot), "%s", slot ? slot : "");
	(void)snprintf(engine->device.pcm_name, sizeof(engine->device.pcm_name),
		"serial:if%02x", engine->profile.interface_number);
	return 0;
}

void qmodem_voip_serial_close(struct qmodem_voip_media_engine *engine)
{
	uint64_t reopen_count;
	if (!engine)
		return;
	reopen_count = atomic_load(&engine->serial.reopen_count);
	atomic_store(&engine->serial.running, 0);
	if (engine->serial.thread_started &&
		!pthread_equal(pthread_self(), engine->serial.thread))
		(void)pthread_join(engine->serial.thread, NULL);
	atomic_store(&engine->ready, 0);
	if (engine->serial.active)
		(void)close(engine->serial.fd);
	if (engine->serial.lock_ready)
		(void)pthread_mutex_destroy(&engine->serial.lock);
	memset(&engine->serial, 0, sizeof(engine->serial));
	atomic_store(&engine->serial.reopen_count, reopen_count);
}

void qmodem_voip_serial_set_attached(struct qmodem_voip_media_engine *engine,
				     int attached)
{
	if (!engine)
		return;
	atomic_store(&engine->serial.attached, attached != 0);
	atomic_store(&engine->serial.reopen_pending,
		attached != 0 && (!engine->serial.active || !atomic_load(&engine->ready)));
}

void qmodem_voip_serial_prepare_call(struct qmodem_voip_media_engine *engine)
{
	if (!engine || engine->backend != QMODEM_VOIP_MEDIA_BACKEND_SERIAL)
		return;
	qmodem_voip_serial_reset_stream(engine);
	/* Do not consume modem PCM while ATD/ATA is still in setup.  RM520
	 * exposes a short, non-audio stream during that interval; accepting it
	 * shifts the first real 20 ms frame and can poison the call lifetime. */
	qmodem_voip_serial_set_attached(engine, 0);
}

int qmodem_voip_serial_reopen(struct qmodem_voip_media_engine *engine)
{
	char slot[sizeof(engine->device.slot)];
	const char *sysfs = getenv("QMODEM_VOIP_SYSFS_ROOT");
	const char *devices = getenv("QMODEM_VOIP_DEVICE_ROOT");
	uint64_t count;
	int was_attached;
	if (!engine || engine->backend != QMODEM_VOIP_MEDIA_BACKEND_SERIAL ||
	    !atomic_load(&engine->serial.reopen_pending))
		return 0;
	(void)snprintf(slot, sizeof(slot), "%s", engine->device.slot);
	if (!sysfs)
		sysfs = "/sys/bus/usb/devices";
	if (!devices)
		devices = "/dev";
	count = atomic_load(&engine->serial.reopen_count);
	was_attached = atomic_load(&engine->serial.attached);
	qmodem_voip_serial_close(engine);
	if (qmodem_voip_serial_start(engine, sysfs, devices, slot) != 0) {
		(void)snprintf(engine->device.slot, sizeof(engine->device.slot), "%s", slot);
		atomic_store(&engine->serial.attached, was_attached);
		atomic_store(&engine->serial.reopen_pending, 1);
		atomic_store(&engine->serial.reopen_count, count);
		return -1;
	}
	atomic_store(&engine->serial.attached, was_attached);
	atomic_store(&engine->serial.reopen_pending, 0);
	atomic_store(&engine->serial.reopen_count, count + 1U);
	atomic_store(&engine->serial_io_failed, 0);
	return 0;
}

int qmodem_voip_serial_reopen_now(struct qmodem_voip_media_engine *engine)
{
	if (!engine || engine->backend != QMODEM_VOIP_MEDIA_BACKEND_SERIAL)
		return -1;
	atomic_store(&engine->serial.reopen_pending, 1);
	return qmodem_voip_serial_reopen(engine);
}

void qmodem_voip_serial_reset_stream(struct qmodem_voip_media_engine *engine)
{
	if (!engine)
		return;
	if (engine->serial.lock_ready)
		(void)pthread_mutex_lock(&engine->serial.lock);
	memset(engine->serial.capture, 0, sizeof(engine->serial.capture));
	memset(engine->serial.playback, 0, sizeof(engine->serial.playback));
	engine->serial.capture_used = 0;
	engine->serial.playback_used = 0;
	engine->serial.playback_offset = 0;
	engine->serial.next_playback_ms = 0;
	engine->serial.last_rx_ms = 0;
	engine->serial.drift_nudged_ms = 0;
	engine->serial.jitter_wait_since_ms = 0;
	engine->serial.rx_active = 0;
	engine->serial.playback_primed = 0;
	if (engine->serial.active)
		(void)tcflush(engine->serial.fd, TCIOFLUSH);
	if (engine->serial.lock_ready)
		(void)pthread_mutex_unlock(&engine->serial.lock);
}

static int serial_failure(struct qmodem_voip_media_engine *engine)
{
	atomic_store(&engine->serial.running, 0);
	if (!engine->serial.thread_started) {
		qmodem_voip_serial_close(engine);
	} else if (engine->serial.lock_ready) {
		(void)pthread_mutex_lock(&engine->serial.lock);
		atomic_store(&engine->ready, 0);
		(void)pthread_mutex_unlock(&engine->serial.lock);
	} else {
		atomic_store(&engine->ready, 0);
	}
	atomic_store(&engine->serial_io_failed, 1);
	return -1;
}

int qmodem_voip_serial_capture(struct qmodem_voip_media_engine *engine,
			       uint64_t timestamp_ms)
{
	ssize_t received;
	int locked = 0;
	if (!engine || !atomic_load(&engine->ready) || !engine->serial.active)
		return -1;
	if (engine->serial.lock_ready) {
		(void)pthread_mutex_lock(&engine->serial.lock);
		locked = 1;
	}
	if (!atomic_load(&engine->ready) || !engine->serial.active) {
		if (locked)
			(void)pthread_mutex_unlock(&engine->serial.lock);
		return -1;
	}
	for (;;) {
		if (engine->serial.thread_started &&
		    !atomic_load(&engine->serial.running)) {
			if (locked)
				(void)pthread_mutex_unlock(&engine->serial.lock);
			return 0;
		}
		received = read(engine->serial.fd,
			(unsigned char *)engine->serial.capture + engine->serial.capture_used,
			sizeof(engine->serial.capture) - engine->serial.capture_used);
		if (received > 0) {
			atomic_fetch_add(&engine->serial.read_bytes, (uint64_t)received);
			engine->serial.last_rx_ms = timestamp_ms;
			engine->serial.rx_active = 1;
			if (!atomic_load(&engine->serial.attached)) {
				engine->serial.capture_used = 0;
				continue;
			}
			engine->serial.capture_used += (size_t)received;
			while (engine->serial.capture_used >=
			       engine->profile.frame_bytes) {
				if (atomic_load(&engine->serial.attached) &&
					qmodem_voip_media_queue_push(&engine->modem_to_canonical,
					engine->serial.capture,
					QMODEM_VOIP_MEDIA_SAMPLES, timestamp_ms)) {
					if (locked)
						(void)pthread_mutex_unlock(&engine->serial.lock);
					return serial_failure(engine);
				}
				engine->serial.capture_used -= engine->profile.frame_bytes;
				memmove(engine->serial.capture,
					(unsigned char *)engine->serial.capture +
					engine->profile.frame_bytes,
					engine->serial.capture_used);
				memset((unsigned char *)engine->serial.capture +
					engine->serial.capture_used, 0,
					sizeof(engine->serial.capture) - engine->serial.capture_used);
				atomic_fetch_add(&engine->serial.captured_frames, 1);
				timestamp_ms += engine->profile.frame_ms;
			}
			continue;
		}
		if (received == 0) {
			if (locked)
				(void)pthread_mutex_unlock(&engine->serial.lock);
			return serial_failure(engine);
		}
		if (errno == EAGAIN || errno == EWOULDBLOCK) {
			atomic_fetch_add(&engine->serial.read_eagain, 1);
			if (locked)
				(void)pthread_mutex_unlock(&engine->serial.lock);
			return 0;
		}
		if (errno == EINTR)
			continue;
		atomic_fetch_add(&engine->serial.read_errors, 1);
		if (locked)
			(void)pthread_mutex_unlock(&engine->serial.lock);
		return serial_failure(engine);
	}
}

int qmodem_voip_serial_playback(struct qmodem_voip_media_engine *engine,
				 uint64_t timestamp_ms)
{
	struct qmodem_voip_media_frame frame;
	ssize_t written;
	int locked = 0;
	size_t transfer;
	if (!engine || !atomic_load(&engine->ready) || !engine->serial.active)
		return -1;
	transfer = engine->profile.transfer_bytes ?
		engine->profile.transfer_bytes : QMODEM_VOIP_SERIAL_TRANSFER_BYTES;
	if (transfer > sizeof(engine->serial.playback) ||
	    (size_t)(QMODEM_VOIP_SERIAL_FRAME_BYTES - 1U) > sizeof(engine->serial.playback) - transfer)
		return -1;
	if (engine->serial.lock_ready) {
		(void)pthread_mutex_lock(&engine->serial.lock);
		locked = 1;
	}
	if (!atomic_load(&engine->ready) || !engine->serial.active) {
		if (locked)
			(void)pthread_mutex_unlock(&engine->serial.lock);
		return -1;
	}
	for (;;) {
		if (!engine->serial.playback_offset) {
			if (engine->serial.next_playback_ms &&
			    timestamp_ms < engine->serial.next_playback_ms) {
				if (locked)
					(void)pthread_mutex_unlock(&engine->serial.lock);
				return 0;
			}
			/* Startup prefill cushion: wait until at least transfer bytes
			 * (rounded up to whole 20 ms frames, min 4 frames) are buffered
			 * before starting steady-phase serial TX. */
			if (!engine->serial.playback_primed) {
				unsigned need_frames = (unsigned)((transfer + QMODEM_VOIP_SERIAL_FRAME_BYTES - 1U) /
					QMODEM_VOIP_SERIAL_FRAME_BYTES);
				unsigned avail = 0;
				if (need_frames < 4U)
					need_frames = 4U;
				if (engine->canonical_to_modem.lock_ready) {
					if (pthread_mutex_lock(&engine->canonical_to_modem.lock) == 0) {
						avail = engine->canonical_to_modem.count;
						(void)pthread_mutex_unlock(&engine->canonical_to_modem.lock);
					}
				} else {
					avail = engine->canonical_to_modem.count;
				}
				if (avail < need_frames) {
					if (locked)
						(void)pthread_mutex_unlock(&engine->serial.lock);
					return 0;
				}
				engine->serial.playback_primed = 1;
				engine->serial.jitter_wait_since_ms = 0;
				engine->serial.next_playback_ms = timestamp_ms;
			}
			while (engine->serial.playback_used < transfer) {
				unsigned avail = 0;
				if (engine->canonical_to_modem.lock_ready) {
					if (pthread_mutex_lock(&engine->canonical_to_modem.lock) == 0) {
						avail = engine->canonical_to_modem.count;
						(void)pthread_mutex_unlock(&engine->canonical_to_modem.lock);
					}
				} else {
					avail = engine->canonical_to_modem.count;
				}
				if (avail == 0) {
					/* 24 ms jitter grace before silence fill avoids spurious underruns. */
					if (engine->serial.jitter_wait_since_ms == 0)
						engine->serial.jitter_wait_since_ms = timestamp_ms ? timestamp_ms : 1U;
					if (timestamp_ms < engine->serial.jitter_wait_since_ms + 24U) {
						if (locked)
							(void)pthread_mutex_unlock(&engine->serial.lock);
						return 0;
					}
					size_t pad = transfer - engine->serial.playback_used;
					if (pad > sizeof(engine->serial.playback) - engine->serial.playback_used)
						pad = sizeof(engine->serial.playback) - engine->serial.playback_used;
					memset((unsigned char *)engine->serial.playback + engine->serial.playback_used, 0, pad);
					engine->serial.playback_used += pad;
					engine->serial.jitter_wait_since_ms = 0;
					atomic_fetch_add(&engine->serial.silence_fills, 1);
					break;
				}
				int popped = qmodem_voip_media_queue_pop(
					&engine->canonical_to_modem, &frame);
				if (popped < 0) {
					if (locked)
						(void)pthread_mutex_unlock(&engine->serial.lock);
					return serial_failure(engine);
				}
				if (popped > 0) {
					if (locked)
						(void)pthread_mutex_unlock(&engine->serial.lock);
					return 0;
				}
				engine->serial.jitter_wait_since_ms = 0;
				if (sizeof(frame.samples) > sizeof(engine->serial.playback) - engine->serial.playback_used) {
					if (locked)
						(void)pthread_mutex_unlock(&engine->serial.lock);
					return serial_failure(engine);
				}
				memcpy((unsigned char *)engine->serial.playback +
					engine->serial.playback_used, frame.samples, sizeof(frame.samples));
				engine->serial.playback_used += sizeof(frame.samples);
				memset(&frame, 0, sizeof(frame));
			}
			engine->serial.playback_offset = 0;
		}
		written = write(engine->serial.fd,
			(unsigned char *)engine->serial.playback + engine->serial.playback_offset,
			transfer - engine->serial.playback_offset);
		if (written > 0) {
			atomic_fetch_add(&engine->serial.write_bytes, (uint64_t)written);
			engine->serial.playback_offset += (size_t)written;
			if (engine->serial.playback_offset == transfer) {
				size_t remaining = engine->serial.playback_used - transfer;
				memmove(engine->serial.playback,
					(unsigned char *)engine->serial.playback +
					transfer, remaining);
				memset((unsigned char *)engine->serial.playback + remaining, 0,
					sizeof(engine->serial.playback) - remaining);
				engine->serial.playback_used = remaining;
				engine->serial.playback_offset = 0;
				unsigned interval_ms = engine->profile.transfer_interval_ms ?
					engine->profile.transfer_interval_ms : QMODEM_VOIP_SERIAL_TRANSFER_INTERVAL_MS;
				/* Fixed-phase monotonic scheduling prevents cumulative drift. */
				if (engine->serial.next_playback_ms == 0) {
					engine->serial.next_playback_ms = timestamp_ms + interval_ms;
				} else {
					engine->serial.next_playback_ms += interval_ms;
					if (timestamp_ms > engine->serial.next_playback_ms + 250U) {
						engine->serial.next_playback_ms = timestamp_ms + interval_ms;
						atomic_fetch_add(&engine->serial.tx_late_resets, 1);
					}
				}
				/* Bounded RX-active drift nudge (<= 250 ms cumulative per call). */
				if (engine->serial.rx_active &&
				    timestamp_ms >= engine->serial.last_rx_ms &&
				    (timestamp_ms - engine->serial.last_rx_ms) <= 200U &&
				    engine->serial.drift_nudged_ms < 250U) {
					unsigned qcount = 0;
					if (engine->canonical_to_modem.lock_ready &&
					    pthread_mutex_lock(&engine->canonical_to_modem.lock) == 0) {
						qcount = engine->canonical_to_modem.count;
						(void)pthread_mutex_unlock(&engine->canonical_to_modem.lock);
					}
					if (qcount >= 12U && engine->serial.next_playback_ms > 0) {
						engine->serial.next_playback_ms -= 1U;
						engine->serial.drift_nudged_ms += 1U;
						atomic_fetch_add(&engine->serial.drift_nudges, 1);
					}
				}
				if (locked)
					(void)pthread_mutex_unlock(&engine->serial.lock);
				return 0;
			}
			continue;
		}
		if (written < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
			atomic_fetch_add(&engine->serial.write_eagain, 1);
			if (!engine->serial.playback_offset)
				engine->serial.next_playback_ms = timestamp_ms + 20U;
			if (locked)
				(void)pthread_mutex_unlock(&engine->serial.lock);
			return 0;
		}
		if (written < 0 && errno == EINTR)
			continue;
		atomic_fetch_add(&engine->serial.write_errors, 1);
		if (locked)
			(void)pthread_mutex_unlock(&engine->serial.lock);
		return serial_failure(engine);
	}
}
