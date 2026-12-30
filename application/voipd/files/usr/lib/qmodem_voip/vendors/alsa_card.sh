#!/bin/sh
# Track A (zero-NV-write): explicit ALSA sound card backend (USB or PCIe/MHI + I2S/codec).
# Never sends persistent modem NV or USB-composition commands.

alsa_card_device_ok() {
	local dev=$1 proc=${QMODEM_VOIP_PROC_ASOUND_ROOT:-/proc/asound}
	local card sub
	case "$dev" in
		''|*[!A-Za-z0-9:_,.-]*) return 1 ;;
	esac
	case "$dev" in
		hw:[0-9]*,[0-9]*|plughw:[0-9]*,[0-9]*)
			card=${dev#*:}; card=${card%%,*}
			sub=${dev##*,}
			[ -r "$proc/pcm" ] || return 0
			grep -qE "^0*${card}-0*${sub}:" "$proc/pcm"
			;;
		*)
			return 0
			;;
	esac
}

alsa_card_check_reg() {
	local lte nr cs
	lte=$(qmodem_voip_adapter_at 'AT+CEREG?' 2>/dev/null) || lte=unregistered
	nr=$(qmodem_voip_adapter_at 'AT+C5GREG?' 2>/dev/null) || nr=unregistered
	cs=$(qmodem_voip_adapter_at 'AT+CREG?' 2>/dev/null) || cs=unregistered
	[ "$lte" = registered ] || [ "$nr" = registered ] || [ "$cs" = registered ]
}

vendor_probe() {
	local slot pin dev
	dev=${QMODEM_VOIP_ALSA_DEVICE:-}
	[ -n "$dev" ] || return 1
	alsa_card_device_ok "$dev" || return 1
	slot=$(qmodem_voip_adapter_slot) || return 1
	pin=$(qmodem_voip_value 'AT+CPIN?') || return 1
	[ "$pin" = READY ] || return 1
	alsa_card_check_reg || return 1
	printf 'SUPPORTED slot=%s\n' "$slot"
}

vendor_capture_baseline() {
	local slot bus dev
	dev=${QMODEM_VOIP_ALSA_DEVICE:-}
	[ -n "$dev" ] || return 1
	slot=$(qmodem_voip_adapter_slot) || return 1
	bus=$(qmodem_voip_adapter_bus 2>/dev/null || echo usb)
	qmodem_voip_journal_write_v3 captured alsa_card "${QMODEM_VOIP_PROFILE_ID:-generic-alsa-card}" \
		"$slot" "$bus" alsa_card "${QMODEM_VOIP_SUPPORT_TIER:-experimental}" 0 \
		"alsa_capture_device=$dev" "alsa_playback_device=$dev"
}

vendor_apply_backend() {
	local slot bus dev
	dev=${QMODEM_VOIP_ALSA_DEVICE:-}
	[ -n "$dev" ] || return 1
	alsa_card_device_ok "$dev" || return 1
	slot=$(qmodem_voip_adapter_slot) || return 1
	bus=$(qmodem_voip_adapter_bus 2>/dev/null || echo usb)
	qmodem_voip_journal_write_v3 enabled alsa_card "${QMODEM_VOIP_PROFILE_ID:-generic-alsa-card}" \
		"$slot" "$bus" alsa_card "${QMODEM_VOIP_SUPPORT_TIER:-experimental}" 0 \
		"alsa_capture_device=$dev" "alsa_playback_device=$dev"
}

vendor_arm_call() { return 0; }

vendor_verify_backend() {
	local dev
	qmodem_voip_journal_read_v3 || return 1
	[ "$(qmodem_voip_journal_get phase)" = enabled ] || return 1
	dev=$(qmodem_voip_journal_get alsa_capture_device)
	[ -n "$dev" ] && alsa_card_device_ok "$dev"
}

vendor_restore_baseline() {
	rm -f "$(qmodem_voip_journal_file)"
}
