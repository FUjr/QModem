#ifndef QMODEM_VOIP_MODEM_PROFILE_H
#define QMODEM_VOIP_MODEM_PROFILE_H

#include <stddef.h>
#include <stdint.h>

#define QMODEM_VOIP_PROFILE_PATH "/usr/share/qmodem_voip/modem_profiles.json"
#define QMODEM_VOIP_PROFILES_DIR "/usr/share/qmodem_voip/profiles.d"
#define QMODEM_VOIP_MAX_BACKENDS 4U

#define QMODEM_VOIP_CAP_MULTI_BACKEND   (1U << 0)
#define QMODEM_VOIP_CAP_AUTO_FALLBACK   (1U << 1)
#define QMODEM_VOIP_CAP_REPROBE         (1U << 2)
#define QMODEM_VOIP_CAP_IDLE_DISABLE    (1U << 3)
#define QMODEM_VOIP_CAP_IDLE_CLCC_POLL  (1U << 4)

struct qmodem_voip_backend_spec {
	char type[24];
	char interface_number[8];
	char tty_prefix[16];
	char alsa_capture_device[32];
	char alsa_playback_device[32];
	char socket_path[108];
	unsigned sample_rate;
	unsigned channels;
	unsigned frame_ms;
	unsigned transfer_bytes;
	unsigned transfer_interval_ms;
	unsigned allow_fallback;
};

struct qmodem_voip_modem_profile {
	char id[64];
	char vendor[32];
	char driver[32];
	char model[64];
	char usb_id[32];
	char bus[16];
	char support_tier[16];
	unsigned nv_mutate_allowed;
	unsigned capability_flags;
	char method[24];
	char audio_policy[24];
	char fallback_reason[64];
	char selection_state[32];
	char firmware[96];
	char verified_firmware_regex[4][96];
	size_t verified_firmware_regex_count;
	char socket_path[108];
	char alsa_capture_device[32];
	char alsa_playback_device[32];
	char interface_number_str[8];
	char tty_prefix[16];
	unsigned idle_clcc_poll;
	unsigned interface_number;
	unsigned sample_rate;
	unsigned frame_ms;
	unsigned transfer_bytes;
	unsigned transfer_interval_ms;
	unsigned frame_samples;
	unsigned frame_bytes;
	struct qmodem_voip_backend_spec backends[QMODEM_VOIP_MAX_BACKENDS];
	size_t backend_count;
};

void qmodem_voip_profile_default(struct qmodem_voip_modem_profile *profile);
const struct qmodem_voip_backend_spec *qmodem_voip_profile_find_backend(
	const struct qmodem_voip_modem_profile *profile, const char *type);
int qmodem_voip_profile_firmware_verified(
	const struct qmodem_voip_modem_profile *profile, const char *firmware);
int qmodem_voip_profile_load(struct qmodem_voip_modem_profile *profile,
			     const char *path, const char *model, const char *usb_id);
void qmodem_voip_profile_select(struct qmodem_voip_modem_profile *profile,
				const char *path);

#endif
