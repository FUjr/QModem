#!/bin/sh
# Track A (zero-NV-write): external PCM UNIX socket bridge (e.g. RG500Q-EA / FXS / BT).
# Never sends persistent modem NV or USB-composition commands.

external_pcm_check_reg() {
	local lte nr cs
	lte=$(qmodem_voip_adapter_at 'AT+CEREG?' 2>/dev/null) || lte=unregistered
	nr=$(qmodem_voip_adapter_at 'AT+C5GREG?' 2>/dev/null) || nr=unregistered
	cs=$(qmodem_voip_adapter_at 'AT+CREG?' 2>/dev/null) || cs=unregistered
	[ "$lte" = registered ] || [ "$nr" = registered ] || [ "$cs" = registered ]
}

vendor_probe() {
	local slot pin
	slot=$(qmodem_voip_adapter_slot) || return 1
	pin=$(qmodem_voip_value 'AT+CPIN?') || return 1
	[ "$pin" = READY ] || return 1
	external_pcm_check_reg || return 1
	printf 'SUPPORTED slot=%s\n' "$slot"
}

vendor_capture_baseline() {
	local slot bus
	slot=$(qmodem_voip_adapter_slot) || return 1
	bus=$(qmodem_voip_adapter_bus 2>/dev/null || echo usb)
	qmodem_voip_journal_write_v3 captured external_pcm "${QMODEM_VOIP_PROFILE_ID:-external-pcm}" \
		"$slot" "$bus" pcm_socket "${QMODEM_VOIP_SUPPORT_TIER:-verified}" 0
}

vendor_apply_backend() {
	local slot bus
	slot=$(qmodem_voip_adapter_slot) || return 1
	bus=$(qmodem_voip_adapter_bus 2>/dev/null || echo usb)
	qmodem_voip_journal_write_v3 enabled external_pcm "${QMODEM_VOIP_PROFILE_ID:-external-pcm}" \
		"$slot" "$bus" pcm_socket "${QMODEM_VOIP_SUPPORT_TIER:-verified}" 0
}

vendor_arm_call() { return 0; }

vendor_verify_backend() {
	qmodem_voip_journal_read_v3 || return 1
	[ "$(qmodem_voip_journal_get phase)" = enabled ]
}

vendor_restore_baseline() {
	rm -f "$(qmodem_voip_journal_file)"
}
