#!/bin/sh
# Track A (zero-NV-write): generic serial PCM plugin for already-exposed PCM tty ports.
# Never sends usbcfg, GTUSBMODE, QDAI, CFUN, or QPOWD mutations.

generic_serial_check_reg() {
	local lte nr cs
	lte=$(qmodem_voip_adapter_at 'AT+CEREG?' 2>/dev/null) || lte=unregistered
	nr=$(qmodem_voip_adapter_at 'AT+C5GREG?' 2>/dev/null) || nr=unregistered
	cs=$(qmodem_voip_adapter_at 'AT+CREG?' 2>/dev/null) || cs=unregistered
	[ "$lte" = registered ] || [ "$nr" = registered ] || [ "$cs" = registered ]
}

generic_serial_has_uac_sound() {
	local slot=$1 root=${QMODEM_VOIP_SYSFS_ROOT:-/sys/bus/usb/devices}
	local proc=${QMODEM_VOIP_PROC_ASOUND_ROOT:-/proc/asound}
	local card card_num
	[ -n "$slot" ] || return 1
	for card in "$root/$slot"/"$slot":*/sound/card*; do
		[ -d "$card" ] || continue
		card_num=${card##*card}
		[ -r "$proc/pcm" ] || return 0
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

generic_serial_profile_has_uac() {
	[ -n "${QMODEM_VOIP_PROFILE_FILE:-}" ] && [ -r "$QMODEM_VOIP_PROFILE_FILE" ] || return 1
	command -v jsonfilter >/dev/null 2>&1 || return 1
	jsonfilter -i "$QMODEM_VOIP_PROFILE_FILE" -e '@.backends[*].type' 2>/dev/null | grep -qx 'uac'
}

generic_serial_select_method() {
	local slot=$1 policy='' strict_uac=0 legacy_main=0
	GSP_METHOD=
	GSP_EFF_POLICY=auto
	GSP_FB_REASON=
	if ! generic_serial_profile_has_uac; then
		GSP_EFF_POLICY=serial_pcm
		if qmodem_voip_adapter_pcm_endpoint >/dev/null 2>&1; then
			GSP_METHOD=serial_pcm
			return 0
		fi
		return 1
	fi
	if [ -n "${QMODEM_VOIP_AUDIO_POLICY:-}" ]; then
		policy=$QMODEM_VOIP_AUDIO_POLICY
		strict_uac=1
	elif [ -n "${QMODEM_VOIP_GROUP:-}" ] && command -v uci >/dev/null 2>&1; then
		policy=$(uci -q get "qmodem_voip.$QMODEM_VOIP_GROUP.audio_policy" 2>/dev/null || true)
		[ -n "$policy" ] && strict_uac=1
	fi
	if [ -z "$policy" ] && command -v uci >/dev/null 2>&1; then
		policy=$(uci -q get qmodem_voip.main.audio_policy 2>/dev/null || true)
		[ -n "$policy" ] && legacy_main=1
	fi
	[ -n "$policy" ] || policy=auto
	case "$policy" in
		uac)
			if generic_serial_has_uac_sound "$slot"; then
				GSP_EFF_POLICY=uac
				GSP_METHOD=uac
				return 0
			fi
			if [ "$strict_uac" = 1 ] || [ "$legacy_main" = 0 ]; then
				return 1
			fi
			if qmodem_voip_adapter_pcm_endpoint >/dev/null 2>&1; then
				GSP_EFF_POLICY=auto
				GSP_FB_REASON=uac_unavailable
				GSP_METHOD=serial_pcm
				return 0
			fi
			return 1
			;;
		serial_pcm)
			GSP_EFF_POLICY=serial_pcm
			if qmodem_voip_adapter_pcm_endpoint >/dev/null 2>&1; then
				GSP_METHOD=serial_pcm
				return 0
			fi
			return 1
			;;
		*)
			GSP_EFF_POLICY=auto
			if qmodem_voip_adapter_pcm_endpoint >/dev/null 2>&1; then
				GSP_METHOD=serial_pcm
				return 0
			fi
			if generic_serial_has_uac_sound "$slot"; then
				GSP_METHOD=uac
				return 0
			fi
			return 1
			;;
	esac
}

vendor_probe() {
	local slot pin
	slot=$(qmodem_voip_adapter_usb_slot) || return 1
	generic_serial_select_method "$slot" || return 1
	pin=$(qmodem_voip_value 'AT+CPIN?') || return 1
	[ "$pin" = READY ] || return 1
	generic_serial_check_reg || return 1
	printf 'SUPPORTED slot=%s method=%s\n' "$slot" "$GSP_METHOD"
}

vendor_capture_baseline() {
	local slot
	slot=$(qmodem_voip_adapter_usb_slot) || return 1
	generic_serial_select_method "$slot" || return 1
	if [ -n "${GSP_FB_REASON:-}" ]; then
		qmodem_voip_journal_write_v3 captured generic_serial_pcm \
			"${QMODEM_VOIP_PROFILE_ID:-generic-serial-pcm}" \
			"$slot" usb "$GSP_METHOD" "${QMODEM_VOIP_SUPPORT_TIER:-experimental}" 0 \
			"audio_policy=${GSP_EFF_POLICY:-auto}" "fallback_reason=$GSP_FB_REASON"
	else
		qmodem_voip_journal_write_v3 captured generic_serial_pcm \
			"${QMODEM_VOIP_PROFILE_ID:-generic-serial-pcm}" \
			"$slot" usb "$GSP_METHOD" "${QMODEM_VOIP_SUPPORT_TIER:-experimental}" 0 \
			"audio_policy=${GSP_EFF_POLICY:-auto}"
	fi
}

vendor_apply_backend() {
	local slot
	slot=$(qmodem_voip_adapter_usb_slot) || return 1
	generic_serial_select_method "$slot" || return 1
	if [ -n "${GSP_FB_REASON:-}" ]; then
		qmodem_voip_journal_write_v3 enabled generic_serial_pcm \
			"${QMODEM_VOIP_PROFILE_ID:-generic-serial-pcm}" \
			"$slot" usb "$GSP_METHOD" "${QMODEM_VOIP_SUPPORT_TIER:-experimental}" 0 \
			"audio_policy=${GSP_EFF_POLICY:-auto}" "fallback_reason=$GSP_FB_REASON"
	else
		qmodem_voip_journal_write_v3 enabled generic_serial_pcm \
			"${QMODEM_VOIP_PROFILE_ID:-generic-serial-pcm}" \
			"$slot" usb "$GSP_METHOD" "${QMODEM_VOIP_SUPPORT_TIER:-experimental}" 0 \
			"audio_policy=${GSP_EFF_POLICY:-auto}"
	fi
}

vendor_arm_call() { return 0; }

vendor_verify_backend() {
	local slot method
	qmodem_voip_journal_read_v3 || return 1
	[ "$(qmodem_voip_journal_get phase)" = enabled ] || return 1
	method=$(qmodem_voip_journal_get media_method 2>/dev/null || printf 'serial_pcm')
	if [ "$method" = uac ]; then
		slot=$(qmodem_voip_adapter_usb_slot) || return 1
		generic_serial_has_uac_sound "$slot"
	else
		qmodem_voip_adapter_pcm_endpoint >/dev/null
	fi
}

vendor_restore_baseline() {
	rm -f "$(qmodem_voip_journal_file)"
}
