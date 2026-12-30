#!/bin/sh
# Track B (experimental, NV-mutating): RM520F-GL pure serial_pcm audio only.
# Strict VID:PID (2c7c:0801), exact model RM520F-GL, firmware regex from profiles.d,
# idle CLCC, SHA-256 journal schema=3, ZERO AT+QCFG="usbcfg" writes, and bounded
# AT+CFUN=1,1 software reboot only when NV/IMS parameters must reload.
rm520f_get() { awk -F= -v k="$1" '$1 == k { print substr($0, length(k)+2) }' "$QMODEM_VOIP_JOURNAL"; }
rm520f_error() { printf 'FAULT: RM520F-GL %s\n' "$1" >&2; return 1; }
rm520f_at() { qmodem_voip_adapter_at "$1"; }
rm520f_at_raw() {
	if command -v qmodem_voip_adapter_at_raw >/dev/null 2>&1; then
		qmodem_voip_adapter_at_raw "$1"
	else
		qmodem_voip_adapter_at "$1"
	fi
}
rm520f_value() { qmodem_voip_value "$1"; }
[ -r "${QMODEM_VOIP_LIB_DIR:-/usr/lib/qmodem_voip}/vendors/quectel_common.sh" ] && . "${QMODEM_VOIP_LIB_DIR:-/usr/lib/qmodem_voip}/vendors/quectel_common.sh"

rm520f_param() {
	local key=$1 def=$2 val=
	if [ -n "${QMODEM_VOIP_PROFILE_FILE:-}" ] && [ -r "$QMODEM_VOIP_PROFILE_FILE" ]; then
		val=$(jsonfilter -i "$QMODEM_VOIP_PROFILE_FILE" -e "@.backends[@.type=\"serial_pcm\"].driver_params.${key}" 2>/dev/null | head -n 1 || true)
	fi
	printf '%s' "${val:-$def}"
}

rm520f_identity() {
	f_slot=$(qmodem_voip_adapter_usb_slot) || return 1
	[ "$(qmodem_voip_adapter_usb_id)" = 2c7c:0801 ] || return 1
	[ "$(rm520f_value 'AT+CGMM')" = RM520F-GL ] || return 1
	f_firmware=$(rm520f_value 'AT+QGMR') || return 1
	f_fw_ok=0
	if [ -n "${QMODEM_VOIP_PROFILE_FILE:-}" ] && [ -r "$QMODEM_VOIP_PROFILE_FILE" ]; then
		f_regexes=$(jsonfilter -i "$QMODEM_VOIP_PROFILE_FILE" -e '@.match.verified_firmware_regex[*]' 2>/dev/null || true)
		while IFS= read -r f_re; do
			[ -n "$f_re" ] || continue
			if printf '%s\n' "$f_firmware" | grep -Eq -- "$f_re"; then
				f_fw_ok=1
				break
			fi
		done <<EOF
$f_regexes
EOF
	fi
	[ "$f_fw_ok" = 1 ] || rm520f_error 'unverified firmware'
}

rm520f_idle() {
	f_calls=$(rm520f_at 'AT+CLCC') || return 1
	printf '%s\n' "$f_calls" | awk -F, '
	/^[[:space:]]*$/ { next }
	/^\+CLCC: [0-9]+,[01],[0-9]+,1,[01](,|$)/ { next }
	{ exit 1 }
	' || rm520f_error 'call in progress or unknown CLCC; audio change deferred'
}

rm520f_read() {
	[ -f "$QMODEM_VOIP_JOURNAL" ] || return 1
	awk -F= '
	BEGIN {
		split("schema driver profile_id slot firmware audio_policy media_method phase fallback_reason attempts baseline_ims baseline_voice baseline_qpcmv baseline_qaudmod baseline_qdai baseline_qpcmv_cfg baseline_gps baseline_ue_usage checksum", a, " ")
		for (i in a) allowed[a[i]]=1
		opt["baseline_qsidet"]=1
	}
	NF != 2 || (!allowed[$1] && !opt[$1]) || seen[$1]++ || length($2)>128 || $2 ~ /[^A-Za-z0-9_.,x-]/ { exit 1 }
	END { for (k in allowed) if (seen[k]!=1) exit 1 }
	' "$QMODEM_VOIP_JOURNAL" || return 1
	f_sum=$(sed '/^checksum=/d' "$QMODEM_VOIP_JOURNAL" | sha256sum | awk '{print $1}')
	[ "$f_sum" = "$(rm520f_get checksum)" ] || return 1
	[ "$(rm520f_get schema)" = 3 ] || return 1
	[ "$(rm520f_get driver)" = quectel_rm520f ] || return 1
	[ "$(rm520f_get profile_id)" = quectel-rm520f-gl ] || return 1
	[ "$(rm520f_get slot)" = "$f_slot" ] && [ "$(rm520f_get firmware)" = "$f_firmware" ] || return 1
	f_policy=$(rm520f_get audio_policy)
	f_method=$(rm520f_get media_method)
	f_phase=$(rm520f_get phase)
	f_reason=$(rm520f_get fallback_reason)
	f_attempts=$(rm520f_get attempts)
	case $f_policy in auto|serial_pcm) ;; *) return 1 ;; esac
	[ "$f_method" = serial_pcm ] || return 1
	case $f_phase in captured|configuring|reboot|enabled|failed|restoring|restored) ;; *) return 1 ;; esac
	case $f_attempts in 0|1|2|3) ;; *) return 1 ;; esac
	f_ims=$(rm520f_get baseline_ims); f_voice=$(rm520f_get baseline_voice)
	f_qpcmv=$(rm520f_get baseline_qpcmv); f_qaudmod=$(rm520f_get baseline_qaudmod)
	f_qdai=$(rm520f_get baseline_qdai); f_pcmcfg=$(rm520f_get baseline_qpcmv_cfg)
	f_gps=$(rm520f_get baseline_gps); f_ue_usage=$(rm520f_get baseline_ue_usage)
	case $f_ims in 0|1|2) ;; *) return 1 ;; esac
	case $f_voice in 0|1|2) ;; *) return 1 ;; esac
	case $f_qpcmv in 0|0,0|0,2|1,0|1,2) ;; *) return 1 ;; esac
	case $f_qaudmod in 0|1|2|3) ;; *) return 1 ;; esac
	case $f_qdai in ''|*[!0-9x,]*) return 1 ;; esac
	case $f_pcmcfg in ''|*[!0-9,]*) return 1 ;; esac
	case $f_gps in none|usbnmea|uartnmea) ;; *) return 1 ;; esac
	case $f_ue_usage in 0|1|unknown) ;; *) return 1 ;; esac
	f_qsidet=$(rm520f_get baseline_qsidet)
	[ -n "$f_qsidet" ] || f_qsidet=unknown
	case $f_qsidet in
		unknown) ;;
		*[!0-9]*) return 1 ;;
		*) [ "$f_qsidet" -le 65535 ] || return 1 ;;
	esac
}

rm520f_write() {
	f_phase=$1
	mkdir -p "$(dirname "$QMODEM_VOIP_JOURNAL")" || return 1
	umask 077
	f_tmp=$(mktemp "${QMODEM_VOIP_JOURNAL}.XXXXXX") || return 1
	{
		printf 'schema=3\ndriver=quectel_rm520f\nprofile_id=quectel-rm520f-gl\nslot=%s\nfirmware=%s\naudio_policy=%s\nmedia_method=%s\nphase=%s\nfallback_reason=%s\nattempts=%s\n' \
			"$f_slot" "$f_firmware" "$f_policy" "$f_method" "$f_phase" "$f_reason" "$f_attempts"
		printf 'baseline_ims=%s\nbaseline_voice=%s\nbaseline_qpcmv=%s\nbaseline_qaudmod=%s\nbaseline_qdai=%s\nbaseline_qpcmv_cfg=%s\nbaseline_gps=%s\nbaseline_ue_usage=%s\nbaseline_qsidet=%s\n' \
			"$f_ims" "$f_voice" "$f_qpcmv" "$f_qaudmod" "$f_qdai" "$f_pcmcfg" "$f_gps" "$f_ue_usage" "${f_qsidet:-unknown}"
	} > "$f_tmp" || { rm -f "$f_tmp"; return 1; }
	f_sum=$(sha256sum "$f_tmp" | awk '{print $1}') || { rm -f "$f_tmp"; return 1; }
	printf 'checksum=%s\n' "$f_sum" >> "$f_tmp" && mv "$f_tmp" "$QMODEM_VOIP_JOURNAL"
}

rm520f_capture() {
	f_ims=$(rm520f_value 'AT+QCFG="ims"') || return 1
	f_voice=$(rm520f_value 'AT+QCALLCFG="voice_disable"') || return 1
	f_qpcmv=$(rm520f_value 'AT+QPCMV?') || return 1
	f_qaudmod=$(rm520f_value 'AT+QAUDMOD?') || return 1
	f_qdai=$(rm520f_value 'AT+QDAI?') || return 1
	f_pcmcfg=$(rm520f_value 'AT+QAUDCFG="qpcmv_cfg"') || return 1
	f_gps=$(rm520f_value 'AT+QGPSCFG="outport"' | tr -d '"') || return 1
	f_ue_usage=$(rm520f_value 'AT+QNWPREFCFG="ue_usage_setting"' 2>/dev/null || printf 'unknown')
	case $f_ue_usage in 0|1) ;; *) f_ue_usage=unknown ;; esac
	f_qsidet=$(rm520f_value 'AT+QSIDET?' 2>/dev/null || printf 'unknown')
	case $f_qsidet in ''|*[!0-9]*) f_qsidet=unknown ;; *) [ "$f_qsidet" -le 65535 ] || f_qsidet=unknown ;; esac
	f_attempts=0 f_reason=none f_method=serial_pcm
	rm520f_write captured && rm520f_read
}

rm520f_wait_usb() {
	qmodem_voip_adapter_wait_reenumeration "$f_slot" any 120 || return 1
	f_ready_tries=0
	while [ "$f_ready_tries" -lt 30 ]; do
		if rm520f_identity && rm520f_at 'AT+CLCC' >/dev/null; then return 0; fi
		f_ready_tries=$((f_ready_tries + 1))
		sleep 2
	done
	return 1
}

rm520f_wait_network() {
	f_network_tries=0
	while :; do
		if [ "$(rm520f_at 'AT+CEREG?')" = registered ] ||
		   [ "$(rm520f_at 'AT+C5GREG?')" = registered ]; then break; fi
		f_network_tries=$((f_network_tries + 1))
		[ "$f_network_tries" -lt 30 ] || return 1
		sleep 2
		rm520f_idle || return 1
	done
	return 0
}

rm520f_ims_volte_inactive() {
	if [ "$(rm520f_at 'AT+CEREG?')" != registered ] &&
	   [ "$(rm520f_at 'AT+C5GREG?')" != registered ]; then
		return 1
	fi
	f_qcfg_ims_raw=$(rm520f_at_raw 'AT+QCFG="ims"' 2>/dev/null || true)
	if printf '%s\n' "$f_qcfg_ims_raw" | tr -d '\r' | awk -F, '
		/^\+QCFG:[[:space:]]*"ims",[[:space:]]*[0-9]+[[:space:]]*,[[:space:]]*[0-9]+/ {
			s=$3; gsub(/[[:space:]]/, "", s)
			if (s == "1") { found=1; exit 0 }
		}
		END { exit (found ? 0 : 1) }
	'; then
		return 1
	fi
	f_ims_en=$(rm520f_at_raw 'AT+QIMSCFG="ims_enable"' 2>/dev/null || true)
	printf '%s\n' "$f_ims_en" | tr -d '\r' | awk -F, '
		{
			line=$0
			sub(/^[[:space:]]*/, "", line)
			if (line ~ /^\+QIMSCFG:[[:space:]]*"ims_enable",[[:space:]]*/) {
				sub(/^\+QIMSCFG:[[:space:]]*"ims_enable",[[:space:]]*/, "", line)
			} else {
				next
			}
			n = split(line, f, ",")
			if (n < 3) next
			v=f[1]; sub_id=f[2]; st=f[3]
			gsub(/[[:space:]]/, "", v); gsub(/[[:space:]]/, "", sub_id); gsub(/[[:space:]]/, "", st)
			if (v !~ /^[0-9]+$/ || sub_id !~ /^[0-9]+$/ || st !~ /^[0-9]+$/) next
			if (v == "1" && st == "0") { inactive=1; exit 0 }
			exit 1
		}
		END { exit (inactive ? 0 : 1) }
	'
}

rm520f_reboot() {
	# Full software reboot (zero AT+QCFG="usbcfg" writes) so NV parameters
	# (ims, voice_disable, ue_usage_setting, qdai) reload in Qualcomm baseband.
	rm520f_at 'AT+CFUN=1,1' >/dev/null 2>&1 || :
	rm520f_wait_usb || return 1
	if command -v qmodem_voip_quectel_wait_audrdy >/dev/null 2>&1; then
		qmodem_voip_quectel_wait_audrdy 15 || :
	fi
}

rm520f_configure() {
	rm520f_idle || return 1
	rm520f_write configuring || return 1
	f_stop_tries=0
	while :; do
		if rm520f_at 'AT+QPCMV=0' >/dev/null; then break; else f_result=$?; fi
		[ "$f_result" = 2 ] || return 1
		f_stop_tries=$((f_stop_tries + 1))
		[ "$f_stop_tries" -lt 15 ] || return 1
		sleep 2
		rm520f_idle || return 1
	done
	f_ims_cur=$(rm520f_value 'AT+QCFG="ims"' 2>/dev/null || printf '%s' "$f_ims")
	f_voice_cur=$(rm520f_value 'AT+QCALLCFG="voice_disable"' 2>/dev/null || printf '%s' "$f_voice")
	f_ue_cur=unknown
	case $f_ue_usage in
		0|1) f_ue_cur=$(rm520f_value 'AT+QNWPREFCFG="ue_usage_setting"' 2>/dev/null || printf '%s' "$f_ue_usage") ;;
	esac
	f_need_reboot=0
	rm520f_at 'AT+QCFG="ims",1' >/dev/null || return 1
	rm520f_at 'AT+QCALLCFG="voice_disable",2' >/dev/null || return 1
	# Keep Data Centric (ue_usage_setting=1) to preserve 5G SA attach when the
	# carrier MBN is VoLTE-only; self-heal modems previously forced to 0.
	if [ "$f_ue_usage" = 1 ] && [ "$f_ue_cur" = 0 ]; then
		rm520f_at 'AT+QNWPREFCFG="ue_usage_setting",1' >/dev/null || return 1
		f_need_reboot=1
	fi
	f_qaud=$(rm520f_param qaudmod 2)
	case $f_qaud in 0|1|2) ;; *) return 1 ;; esac
	f_gps_target=$(rm520f_param gps_outport none)
	f_pcm_target=$(rm520f_param qpcmv_cfg 8000,20)
	f_dai_target=$(rm520f_param qdai x,0,0,4,0,0,1,1)
	f_forward=$(rm520f_param qpcmv 1,0)
	case $f_pcm_target:$f_dai_target:$f_forward in *[!0-9x,:]*|'') return 1 ;; esac
	case $f_gps_target in none|usbnmea|uartnmea) ;; *) return 1 ;; esac

	rm520f_at "AT+QGPSCFG=\"outport\",\"$f_gps_target\"" >/dev/null || return 1
	f_dai_current=$(rm520f_value 'AT+QDAI?') || return 1
	[ "$f_dai_current" != "$f_dai_target" ] && f_need_reboot=1
	if [ "$f_ims_cur" != 1 ] && [ "$f_ims_cur" != 2 ]; then
		f_need_reboot=1
	fi
	[ "$f_voice_cur" != 2 ] && f_need_reboot=1
	if [ "$f_need_reboot" = 0 ] && [ "$f_attempts" -lt 2 ] &&
	   [ "${f_allow_ims_reboot:-0}" = 1 ] && rm520f_ims_volte_inactive; then
		f_need_reboot=1
	fi
	if [ "$f_dai_current" != "$f_dai_target" ]; then
		rm520f_at "AT+QDAI=$f_dai_target" >/dev/null || return 1
	fi
	if [ "$f_need_reboot" = 1 ]; then
		[ "$f_attempts" -lt 2 ] || return 1
		f_attempts=$((f_attempts + 1))
		rm520f_write reboot || return 1
		rm520f_reboot || return 1
	fi
	rm520f_at "AT+QAUDCFG=\"qpcmv_cfg\",$f_pcm_target" >/dev/null || return 1
	rm520f_at "AT+QAUDMOD=$f_qaud" >/dev/null || return 1
	if command -v qmodem_voip_quectel_wait_audrdy >/dev/null 2>&1; then
		qmodem_voip_quectel_wait_audrdy 15 || :
	fi
	f_qsidet_target=$(rm520f_param qsidet 0)
	case $f_qsidet_target in ''|*[!0-9]*) f_qsidet_target=0 ;; *) [ "$f_qsidet_target" -le 65535 ] || f_qsidet_target=0 ;; esac
	rm520f_at "AT+QSIDET=$f_qsidet_target" >/dev/null 2>&1 || :
	f_fwd_tries=0
	while :; do
		if rm520f_at "AT+QPCMV=$f_forward" >/dev/null; then break; else f_result=$?; fi
		[ "$f_result" = 2 ] || return 1
		f_fwd_tries=$((f_fwd_tries + 1))
		[ "$f_fwd_tries" -lt 15 ] || return 1
		sleep 2
	done
	[ "$(rm520f_value 'AT+QPCMV?')" = "$f_forward" ] || return 1
	rm520f_write enabled && rm520f_verify
}

rm520f_verify() {
	[ "$f_phase" = enabled ] || return 1
	f_qaud=$(rm520f_param qaudmod 2)
	f_pcm_target=$(rm520f_param qpcmv_cfg 8000,20)
	f_dai_target=$(rm520f_param qdai x,0,0,4,0,0,1,1)
	f_forward=$(rm520f_param qpcmv 1,0)
	f_ims_now=$(rm520f_value 'AT+QCFG="ims"') || return 1
	case "$f_ims_now" in 1|2) ;; *) return 1 ;; esac
	[ "$(rm520f_value 'AT+QCALLCFG="voice_disable"')" = 2 ] &&
	[ "$(rm520f_value 'AT+QAUDMOD?')" = "$f_qaud" ] &&
	[ "$(rm520f_value 'AT+QPCMV?')" = "$f_forward" ] &&
	[ "$(rm520f_value 'AT+QDAI?')" = "$f_dai_target" ] &&
	[ "$(rm520f_value 'AT+QAUDCFG="qpcmv_cfg"')" = "$f_pcm_target" ] || return 1
	if [ "$f_ue_usage" = 0 ] || [ "$f_ue_usage" = 1 ]; then
		[ "$(rm520f_value 'AT+QNWPREFCFG="ue_usage_setting"')" = "$f_ue_usage" ] || return 1
	fi
}

rm520f_qpcmv_match() {
	[ "$1" = "$2" ] || { [ "$1" = 0 -o "$1" = 0,0 ] && [ "$2" = 0 -o "$2" = 0,0 ]; }
}

rm520f_set_qpcmv() {
	f_target_qpcmv=$1
	f_qpcmv_tries=0
	while :; do
		if rm520f_at "AT+QPCMV=$f_target_qpcmv" >/dev/null; then return 0; else f_qpcmv_rc=$?; fi
		[ "$f_qpcmv_rc" = 2 ] || return 1
		f_qpcmv_tries=$((f_qpcmv_tries + 1))
		[ "$f_qpcmv_tries" -lt 15 ] || return 1
		sleep 2
		rm520f_idle || return 1
	done
}

rm520f_verify_persistent_baseline() {
	[ "$(rm520f_value 'AT+QDAI?')" = "$f_qdai" ] &&
	[ "$(rm520f_value 'AT+QCFG="ims"')" = "$f_ims" ] &&
	[ "$(rm520f_value 'AT+QCALLCFG="voice_disable"')" = "$f_voice" ] || return 1
	if [ "$f_ue_usage" = 0 ] || [ "$f_ue_usage" = 1 ]; then
		[ "$(rm520f_value 'AT+QNWPREFCFG="ue_usage_setting"')" = "$f_ue_usage" ] || return 1
	fi
}

rm520f_restore_volatile() {
	if command -v qmodem_voip_quectel_wait_audrdy >/dev/null 2>&1; then
		qmodem_voip_quectel_wait_audrdy 15 || :
	fi
	f_gps_cur=$(rm520f_value 'AT+QGPSCFG="outport"' | tr -d '"') || return 1
	if [ "$f_gps_cur" != "$f_gps" ]; then
		rm520f_at "AT+QGPSCFG=\"outport\",\"$f_gps\"" >/dev/null || return 1
	fi
	f_pcmcfg_cur=$(rm520f_value 'AT+QAUDCFG="qpcmv_cfg"') || return 1
	if [ "$f_pcmcfg_cur" != "$f_pcmcfg" ]; then
		rm520f_at "AT+QAUDCFG=\"qpcmv_cfg\",$f_pcmcfg" >/dev/null || return 1
	fi
	f_qaudmod_cur=$(rm520f_value 'AT+QAUDMOD?') || return 1
	if [ "$f_qaudmod_cur" != "$f_qaudmod" ]; then
		rm520f_at "AT+QAUDMOD=$f_qaudmod" >/dev/null || return 1
	fi
	case "${f_qsidet:-unknown}" in
		unknown|''|*[!0-9]*) ;;
		*)
			f_qsidet_cur=$(rm520f_value 'AT+QSIDET?' 2>/dev/null || printf 'unknown')
			if [ "$f_qsidet_cur" != "$f_qsidet" ]; then
				rm520f_at "AT+QSIDET=$f_qsidet" >/dev/null 2>&1 || :
			fi
			;;
	esac
	f_qpcmv_cur=$(rm520f_value 'AT+QPCMV?') || return 1
	if ! rm520f_qpcmv_match "$f_qpcmv_cur" "$f_qpcmv"; then
		rm520f_set_qpcmv "$f_qpcmv" || return 1
	fi
	rm520f_verify_persistent_baseline &&
	[ "$(rm520f_value 'AT+QGPSCFG="outport"' | tr -d '"')" = "$f_gps" ] &&
	[ "$(rm520f_value 'AT+QAUDCFG="qpcmv_cfg"')" = "$f_pcmcfg" ] &&
	[ "$(rm520f_value 'AT+QAUDMOD?')" = "$f_qaudmod" ] &&
	rm520f_qpcmv_match "$(rm520f_value 'AT+QPCMV?')" "$f_qpcmv"
}

rm520f_restore() {
	rm520f_idle || return 1
	if [ "$f_attempts" = 3 ]; then
		# Never issue a second restoration reboot; converge only volatile fields.
		rm520f_verify_persistent_baseline || return 1
		rm520f_restore_volatile || return 1
		rm520f_write restored
		return $?
	fi
	f_dai_cur=$(rm520f_value 'AT+QDAI?' 2>/dev/null || printf '%s' "$f_qdai")
	f_ims_cur=$(rm520f_value 'AT+QCFG="ims"' 2>/dev/null || printf '%s' "$f_ims")
	f_voice_cur=$(rm520f_value 'AT+QCALLCFG="voice_disable"' 2>/dev/null || printf '%s' "$f_voice")
	f_ue_cur=unknown
	case $f_ue_usage in
		0|1) f_ue_cur=$(rm520f_value 'AT+QNWPREFCFG="ue_usage_setting"' 2>/dev/null || printf '%s' "$f_ue_usage") ;;
	esac
	rm520f_write restoring || return 1
	rm520f_at 'AT+QPCMV=0' >/dev/null || return 1
	rm520f_at "AT+QCFG=\"ims\",$f_ims" >/dev/null || return 1
	rm520f_at "AT+QCALLCFG=\"voice_disable\",$f_voice" >/dev/null || return 1
	if [ "$f_ue_usage" = 0 ] || [ "$f_ue_usage" = 1 ]; then
		rm520f_at "AT+QNWPREFCFG=\"ue_usage_setting\",$f_ue_usage" >/dev/null || return 1
	fi
	rm520f_at "AT+QAUDMOD=$f_qaudmod" >/dev/null || return 1
	case "${f_qsidet:-unknown}" in
		unknown|''|*[!0-9]*) ;;
		*) rm520f_at "AT+QSIDET=$f_qsidet" >/dev/null 2>&1 || : ;;
	esac
	rm520f_at "AT+QGPSCFG=\"outport\",\"$f_gps\"" >/dev/null || return 1
	rm520f_at "AT+QDAI=$f_qdai" >/dev/null || return 1
	rm520f_at "AT+QAUDCFG=\"qpcmv_cfg\",$f_pcmcfg" >/dev/null || return 1
	f_restore_reboot=0
	[ "$f_dai_cur" != "$f_qdai" ] && f_restore_reboot=1
	[ "$f_ims_cur" != "$f_ims" ] && f_restore_reboot=1
	[ "$f_voice_cur" != "$f_voice" ] && f_restore_reboot=1
	if { [ "$f_ue_usage" = 0 ] || [ "$f_ue_usage" = 1 ]; } && [ "$f_ue_cur" != "$f_ue_usage" ]; then
		f_restore_reboot=1
	fi
	if [ "$f_restore_reboot" = 1 ]; then
		f_attempts=3
		rm520f_write restoring || return 1
		rm520f_reboot || return 1
	fi
	rm520f_restore_volatile || return 1
	rm520f_write restored
}

rm520f_dispatch() {
	f_action=$1
	f_allow_ims_reboot=0
	rm520f_identity || return 1
	[ "$f_action" != probe ] || { printf 'SUPPORTED slot=%s method=serial_pcm firmware=%s\n' "$f_slot" "$f_firmware"; return 0; }
	if [ -f "$QMODEM_VOIP_JOURNAL" ] && ! rm520f_read; then
		[ "$f_action" = enable ] && rm520f_idle || return 1
		mv "$QMODEM_VOIP_JOURNAL" "${QMODEM_VOIP_JOURNAL}.previous" || return 1
	fi
	case $f_action in
		enable|reprobe|disable) ;;
		*) [ -f "$QMODEM_VOIP_JOURNAL" ] || return 1 ;;
	esac
	case $f_action in
		enable)
			f_allow_ims_reboot=1
			if [ -f "$QMODEM_VOIP_JOURNAL" ]; then
				case "$f_phase" in
					enabled)
						if rm520f_verify; then
							if [ "$f_attempts" -lt 2 ] && rm520f_ims_volte_inactive; then
								rm520f_idle || return 1
							else
								rm520f_wait_network
								return $?
							fi
						else
							rm520f_idle || return 1
						fi
						;;
					captured|configuring|reboot)
						# Preserve baseline_* and f_attempts; resume only when idle.
						rm520f_idle || return 1
						;;
					*)
						return 1
						;;
				esac
				if rm520f_configure; then rm520f_wait_network; return $?; fi
				rm520f_restore || :
				rm520f_write failed
				return 1
			fi
			f_policy_section=${QMODEM_VOIP_GROUP:-main}
			f_policy=$(uci -q get "qmodem_voip.$f_policy_section.audio_policy" 2>/dev/null || true)
			[ -n "$f_policy" ] || f_policy=$(uci -q get qmodem_voip.main.audio_policy 2>/dev/null || true)
			[ -n "$f_policy" ] || f_policy=auto
			case $f_policy in auto|serial_pcm) ;; uac) f_policy=auto ;; *) return 1 ;; esac
			rm520f_idle && qmodem_voip_adapter_enable_ubus && rm520f_capture || return 1
			if rm520f_configure; then rm520f_wait_network; return $?; fi
			rm520f_restore || :
			rm520f_write failed
			return 1
			;;
		reprobe)
			f_allow_ims_reboot=1
			rm520f_idle || return 1
			[ -f "$QMODEM_VOIP_JOURNAL" ] || return 0
			f_attempts=0 f_reason=none
			if rm520f_configure; then return 0; fi
			rm520f_restore || :
			rm520f_write failed
			return 1
			;;
		verify) rm520f_verify ;;
		arm)
			[ "$f_phase" = enabled ] || return 1
			[ "$(rm520f_value 'AT+QPCMV?')" = "$(rm520f_param qpcmv 1,0)" ]
			;;
		recover)
			[ "$f_phase" = enabled ] || return 1
			if rm520f_verify; then
				f_qsidet_target=$(rm520f_param qsidet 0)
				case $f_qsidet_target in ''|*[!0-9]*) f_qsidet_target=0 ;; *) [ "$f_qsidet_target" -le 65535 ] || f_qsidet_target=0 ;; esac
				f_qsidet_now=$(rm520f_value 'AT+QSIDET?' 2>/dev/null || printf 'unknown')
				if [ "$f_qsidet_now" != "$f_qsidet_target" ]; then
					rm520f_at "AT+QSIDET=$f_qsidet_target" >/dev/null 2>&1 || :
				fi
				return 0
			fi
			rm520f_idle || return 1
			if rm520f_configure; then return 0; fi
			rm520f_restore || :
			rm520f_write failed
			return 1
			;;
		disable)
			[ -f "$QMODEM_VOIP_JOURNAL" ] || return 0
			rm520f_restore && rm -f "$QMODEM_VOIP_JOURNAL"
			;;
		fail)
			f_reason=media_not_ready
			rm520f_write failed
			;;
		fallback) return 1 ;;
		*) return 64 ;;
	esac
}

vendor_probe() { rm520f_dispatch probe; }
vendor_capture_baseline() { rm520f_identity && rm520f_capture; }
vendor_apply_backend() { rm520f_dispatch enable; }
vendor_arm_call() { rm520f_dispatch arm; }
vendor_verify_backend() { rm520f_dispatch verify; }
vendor_restore_baseline() { rm520f_dispatch disable; }
