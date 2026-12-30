#!/bin/sh
# Track A (zero-NV-write): generic USB UAC modem audio plugin.
# Never sends usbcfg, GTUSBMODE, QDAI, CFUN, or QPOWD mutations.

generic_uac_check_reg() {
	local lte nr cs
	lte=$(qmodem_voip_adapter_at 'AT+CEREG?' 2>/dev/null) || lte=unregistered
	nr=$(qmodem_voip_adapter_at 'AT+C5GREG?' 2>/dev/null) || nr=unregistered
	cs=$(qmodem_voip_adapter_at 'AT+CREG?' 2>/dev/null) || cs=unregistered
	[ "$lte" = registered ] || [ "$nr" = registered ] || [ "$cs" = registered ]
}

generic_uac_has_card() {
	local slot=$1 root=${QMODEM_VOIP_SYSFS_ROOT:-/sys/bus/usb/devices}
	local proc=${QMODEM_VOIP_PROC_ASOUND_ROOT:-/proc/asound}
	local card card_num
	for card in "$root/$slot"/"$slot":*/sound/card*; do
		[ -d "$card" ] || continue
		card_num=${card##*card}
		if [ ! -r "$proc/pcm" ]; then
			return 0
		fi
		if awk -v c="$card_num" '
			$0 ~ "^0*" c "-" {
				if (index($0, "capture")) cap = 1
				if (index($0, "playback")) play = 1
			}
			END { exit (cap && play) ? 0 : 1 }
		' "$proc/pcm"; then
			return 0
		fi
	done
	return 1
}

vendor_probe() {
	local slot pin
	slot=$(qmodem_voip_adapter_usb_slot) || return 1
	pin=$(qmodem_voip_value 'AT+CPIN?') || return 1
	[ "$pin" = READY ] || return 1
	generic_uac_check_reg || return 1
	generic_uac_has_card "$slot" || return 1
	printf 'SUPPORTED slot=%s\n' "$slot"
}

vendor_capture_baseline() {
	local slot
	slot=$(qmodem_voip_adapter_usb_slot) || return 1
	qmodem_voip_journal_write_v3 captured generic_uac "${QMODEM_VOIP_PROFILE_ID:-generic-uac}" \
		"$slot" usb uac "${QMODEM_VOIP_SUPPORT_TIER:-experimental}" 0
}

vendor_apply_backend() {
	local slot
	slot=$(qmodem_voip_adapter_usb_slot) || return 1
	generic_uac_has_card "$slot" || return 1
	qmodem_voip_journal_write_v3 enabled generic_uac "${QMODEM_VOIP_PROFILE_ID:-generic-uac}" \
		"$slot" usb uac "${QMODEM_VOIP_SUPPORT_TIER:-experimental}" 0
}

vendor_arm_call() { return 0; }

vendor_verify_backend() {
	local slot j_drv j_pid
	qmodem_voip_journal_read_v3 || return 1
	j_drv=$(qmodem_voip_journal_get driver) || return 1
	[ "$j_drv" = generic_uac ] || return 1
	if [ -n "${QMODEM_VOIP_PROFILE_ID:-}" ]; then
		j_pid=$(qmodem_voip_journal_get profile_id) || return 1
		[ "$j_pid" = "$QMODEM_VOIP_PROFILE_ID" ] || return 1
	fi
	[ "$(qmodem_voip_journal_get phase)" = enabled ] || return 1
	slot=$(qmodem_voip_adapter_usb_slot) || return 1
	generic_uac_has_card "$slot"
}

vendor_restore_baseline() {
	rm -f "$(qmodem_voip_journal_file)"
}
