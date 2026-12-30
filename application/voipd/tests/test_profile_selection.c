#define _POSIX_C_SOURCE 200809L
#include "modem_profile.h"

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static void write_file(const char *path, const char *content)
{
	FILE *file = fopen(path, "w");
	assert(file != NULL);
	assert(fputs(content, file) >= 0);
	assert(fclose(file) == 0);
}

static void cleanup_slot(const char *root, const char *slot)
{
	char path[512];
	(void)snprintf(path, sizeof(path), "%s/%s/product", root, slot);
	(void)unlink(path);
	(void)snprintf(path, sizeof(path), "%s/%s/idVendor", root, slot);
	(void)unlink(path);
	(void)snprintf(path, sizeof(path), "%s/%s/idProduct", root, slot);
	(void)unlink(path);
	(void)snprintf(path, sizeof(path), "%s/%s", root, slot);
	(void)rmdir(path);
}

int main(int argc, char **argv)
{
	struct qmodem_voip_modem_profile profile;
	char tmpdir[] = "/tmp/voipd-profile-test-XXXXXX";
	char sysfs[256];
	char slot_dir[320];
	char path[384];
	char journal[320];

	assert(argc >= 2);
	assert(mkdtemp(tmpdir) != NULL);

	(void)snprintf(journal, sizeof(journal), "%s/journal", tmpdir);
	(void)snprintf(sysfs, sizeof(sysfs), "%s/sys", tmpdir);
	(void)snprintf(slot_dir, sizeof(slot_dir), "%s/2-1.1", sysfs);
	assert(mkdir(sysfs, 0700) == 0);
	assert(mkdir(slot_dir, 0700) == 0);

	assert(setenv("QMODEM_VOIP_JOURNAL", journal, 1) == 0);
	assert(setenv("QMODEM_VOIP_PROFILES_DIR", argv[1], 1) == 0);
	assert(setenv("QMODEM_VOIP_SYSFS_ROOT", sysfs, 1) == 0);
	assert(unsetenv("QMODEM_VOIP_MODEM_MODEL") == 0);
	assert(unsetenv("QMODEM_VOIP_ALLOW_EXPERIMENTAL") == 0);

	/* 1. Empty/NULL model with 2c7c:0801 must fail closed (never match RM520N-GL) */
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], NULL, "2c7c:0801") != 0);
	assert(profile.nv_mutate_allowed == 0U);
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "", "2c7c:0801") != 0);
	assert(profile.nv_mutate_allowed == 0U);

	/* 2. RM520F-GL uses Track B experimental quectel_rm520f (pure serial_pcm, nv_mutate_allowed=1) */
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "RM520F-GL", "2c7c:0801") == 0);
	assert(!strcmp(profile.id, "quectel-rm520f-gl"));
	assert(!strcmp(profile.driver, "quectel_rm520f"));
	assert(!strcmp(profile.support_tier, "experimental"));
	assert(profile.nv_mutate_allowed == 1U);
	assert(!strcmp(profile.method, "serial_pcm"));
	assert(profile.transfer_interval_ms == 64U);
	assert(qmodem_voip_profile_firmware_verified(&profile, "RM520FGLBAR03A01M4G_01.200.01.200") == 1);
	assert(qmodem_voip_profile_firmware_verified(&profile, "RM520FGLBAR01A01M4G_00.001") == 0);

	/* 3. MT5700M-CN fails closed without ALLOW_EXPERIMENTAL, generic-uac with it */
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "MT5700M-CN", "12d1:15c1") != 0);
	assert(profile.nv_mutate_allowed == 0U);

	assert(setenv("QMODEM_VOIP_ALLOW_EXPERIMENTAL", "1", 1) == 0);
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "MT5700M-CN", "12d1:15c1") == 0);
	assert(!strcmp(profile.id, "generic-uac"));
	assert(profile.nv_mutate_allowed == 0U);
	assert(unsetenv("QMODEM_VOIP_ALLOW_EXPERIMENTAL") == 0);

	/* 4. qmodem_voip_profile_select() reads sysfs <slot>/product */
	(void)snprintf(path, sizeof(path), "%s/idVendor", slot_dir);
	write_file(path, "2c7c\n");
	(void)snprintf(path, sizeof(path), "%s/idProduct", slot_dir);
	write_file(path, "0801\n");

	(void)snprintf(path, sizeof(path), "%s/product", slot_dir);
	write_file(path, "RM520N-GL\n");
	qmodem_voip_profile_default(&profile);
	qmodem_voip_profile_select(&profile, argv[1]);
	assert(!strcmp(profile.id, "quectel-rm520n-gl"));
	assert(profile.nv_mutate_allowed == 1U);

	write_file(path, "RM520F-GL\n");
	qmodem_voip_profile_default(&profile);
	qmodem_voip_profile_select(&profile, argv[1]);
	assert(!strcmp(profile.id, "quectel-rm520f-gl"));
	assert(profile.nv_mutate_allowed == 1U);

	assert(unlink(path) == 0);
	qmodem_voip_profile_default(&profile);
	qmodem_voip_profile_select(&profile, argv[1]);
	assert(profile.id[0] == '\0');
	assert(profile.nv_mutate_allowed == 0U);

	/* 5. Stale RM520N-GL Track B journal must be ignored when loading RM520F-GL */
	write_file(journal,
		"schema=3\n"
		"phase=enabled\n"
		"driver=quectel_rm520n\n"
		"profile_id=quectel-rm520n-gl\n"
		"support_tier=verified\n"
		"nv_mutated=1\n"
		"method=serial_pcm\n");
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "RM520F-GL", "2c7c:0801") == 0);
	assert(!strcmp(profile.id, "quectel-rm520f-gl"));
	assert(!strcmp(profile.method, "serial_pcm"));
	assert(profile.nv_mutate_allowed == 1U);
	assert(unlink(journal) == 0);

	/* 6. Legacy v1 JSON with NULL/empty model must fail closed */
	(void)snprintf(path, sizeof(path), "%s/legacy-v1.json", tmpdir);
	write_file(path,
		"{\"modems\":[{\"model\":\"RM520N-GL\",\"usb_id\":\"2c7c:0801\",\"audio\":{\"method\":\"uac\"}}]}\n");
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, path, NULL, "2c7c:0801") != 0);
	assert(profile.nv_mutate_allowed == 0U);
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, path, "", "2c7c:0801") != 0);
	assert(profile.nv_mutate_allowed == 0U);
	assert(unlink(path) == 0);

	/* 7. Explicit ALSA_DEVICE + PCM_PORT must select generic-alsa-card (score 9 > 8) */
	assert(setenv("QMODEM_VOIP_ALLOW_EXPERIMENTAL", "1", 1) == 0);
	assert(setenv("QMODEM_VOIP_ALSA_DEVICE", "hw:0,0", 1) == 0);
	assert(setenv("QMODEM_VOIP_PCM_PORT", "/dev/ttyUSB1", 1) == 0);
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "MT5700M-CN", "12d1:15c1") == 0);
	assert(!strcmp(profile.id, "generic-alsa-card"));
	assert(unsetenv("QMODEM_VOIP_ALSA_DEVICE") == 0);

	/* 8. PCM_PORT alone selects generic-serial-pcm (score 8 > 5/7) */
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "MT5700M-CN", "12d1:15c1") == 0);
	assert(!strcmp(profile.id, "generic-serial-pcm"));

	/* 9. Track A journal affinity: phase=enabled pins score 10 over ALSA_DEVICE/PCM_PORT; phase=captured must not */
	assert(setenv("QMODEM_VOIP_ALSA_DEVICE", "hw:0,0", 1) == 0);
	write_file(journal,
		"schema=3\n"
		"phase=captured\n"
		"driver=generic_uac\n"
		"profile_id=generic-uac\n"
		"support_tier=experimental\n"
		"nv_mutated=0\n"
		"media_method=uac\n");
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "MT5700M-CN", "12d1:15c1") == 0);
	assert(!strcmp(profile.id, "generic-alsa-card"));

	write_file(journal,
		"schema=3\n"
		"phase=enabled\n"
		"driver=generic_uac\n"
		"profile_id=generic-uac\n"
		"support_tier=experimental\n"
		"nv_mutated=0\n"
		"media_method=uac\n");
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "MT5700M-CN", "12d1:15c1") == 0);
	assert(!strcmp(profile.id, "generic-uac"));
	assert(unlink(journal) == 0);

	/* 10. QMODEM_VOIP_AUDIO_POLICY overrides audio_policy when not enabled, not when journal phase=enabled */
	assert(setenv("QMODEM_VOIP_AUDIO_POLICY", "serial_pcm", 1) == 0);
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "RM520N-GL", "2c7c:0801") == 0);
	assert(!strcmp(profile.audio_policy, "serial_pcm"));
	write_file(journal,
		"schema=3\n"
		"phase=enabled\n"
		"driver=quectel_rm520n\n"
		"profile_id=quectel-rm520n-gl\n"
		"support_tier=verified\n"
		"audio_policy=uac\n"
		"media_method=uac\n");
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "RM520N-GL", "2c7c:0801") == 0);
	assert(!strcmp(profile.audio_policy, "uac"));
	assert(unlink(journal) == 0);
	assert(unsetenv("QMODEM_VOIP_AUDIO_POLICY") == 0);

	/* 11. QMODEM_VOIP_AUDIO_POLICY=uac is ignored on serial_pcm-only RM520F-GL; journal firmware= overrides profile firmware */
	assert(setenv("QMODEM_VOIP_AUDIO_POLICY", "uac", 1) == 0);
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "RM520F-GL", "2c7c:0801") == 0);
	assert(strcmp(profile.audio_policy, "uac") != 0);
	assert(unsetenv("QMODEM_VOIP_AUDIO_POLICY") == 0);
	write_file(journal,
		"schema=3\n"
		"driver=quectel_rm520f\n"
		"profile_id=quectel-rm520f-gl\n"
		"firmware=RM520FGLBAR03A01M4G_01.200.99.999\n"
		"phase=enabled\n"
		"media_method=serial_pcm\n");
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "RM520F-GL", "2c7c:0801") == 0);
	assert(!strcmp(profile.firmware, "RM520FGLBAR03A01M4G_01.200.99.999"));
	assert(unlink(journal) == 0);

	assert(unsetenv("QMODEM_VOIP_ALSA_DEVICE") == 0);
	assert(unsetenv("QMODEM_VOIP_PCM_PORT") == 0);
	assert(unsetenv("QMODEM_VOIP_ALLOW_EXPERIMENTAL") == 0);

	cleanup_slot(sysfs, "2-1.1");
	(void)rmdir(sysfs);
	(void)rmdir(tmpdir);

	puts("PASS: profile selection, empty-model fail-closed, stale journal rejection, RM520F-GL Track A, MT5700M-CN experimental, ALSA+PCM priority, enabled Track A affinity, audio_policy env override, journal firmware");
	/* Verify RM520N-GL firmware regex helper */
	qmodem_voip_profile_default(&profile);
	assert(qmodem_voip_profile_load(&profile, argv[1], "RM520N-GL", "2c7c:0801") == 0);
	assert(qmodem_voip_profile_firmware_verified(&profile, "RM520NGLAAR03A04M4G_A0.305_A0.305") == 1);
	assert(qmodem_voip_profile_firmware_verified(&profile, "RM520NGLAAR03A03M4G_01.201.01.201") == 1);
	assert(qmodem_voip_profile_firmware_verified(&profile, "RM520NGLAAR01A01M4G_00.001") == 0);

	return 0;
}
