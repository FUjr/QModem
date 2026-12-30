#!/bin/sh
qmodem_voip_adapter_authorize_usb() { /usr/bin/qmodem_voip_adb_unlock authorize; }

qmodem_voip_adapter_device_exists() { [ -c "$1" ]; }

qmodem_voip_adapter_bus()
{
	section=$(qmodem_voip_adapter_section) || return 1
	bus=$(uci -q get "qmodem.$section.data_interface") || return 1
	case $bus in usb|pcie) printf '%s\n' "$bus" ;; *) return 1 ;; esac
}

qmodem_voip_adapter_modem_meta()
{
	section=$(qmodem_voip_adapter_section) || return 1
	printf 'section=%s\nname=%s\nmanufacturer=%s\ndata_interface=%s\n' \
		"$section" \
		"$(uci -q get "qmodem.$section.name" 2>/dev/null || true)" \
		"$(uci -q get "qmodem.$section.manufacturer" 2>/dev/null || true)" \
		"$(uci -q get "qmodem.$section.data_interface" 2>/dev/null || true)"
}

qmodem_voip_adapter_usb_slot()
{
	section=$(qmodem_voip_adapter_section) || return 1
	bus=$(uci -q get "qmodem.$section.data_interface" 2>/dev/null || true)
	[ "$bus" = usb ] || return 1
	path=$(uci -q get "qmodem.$section.path") || return 1
	path=${path%/}
	slot=${path##*/}
	case $slot in ''|*[!0-9.-]*) return 1 ;; esac
	[ -d "${QMODEM_VOIP_SYSFS_ROOT:-/sys/bus/usb/devices}/$slot" ] || return 1
	printf '%s\n' "$slot"
}

qmodem_voip_adapter_slot()
{
	section=$(qmodem_voip_adapter_section) || return 1
	bus=$(uci -q get "qmodem.$section.data_interface" 2>/dev/null || true)
	if [ "$bus" = usb ]; then
		qmodem_voip_adapter_usb_slot
		return $?
	fi
	path=$(uci -q get "qmodem.$section.path" 2>/dev/null || true)
	path=${path%/}
	slot=${path##*/}
	case $slot in
		''|*[!A-Za-z0-9._:-]*) printf '%s\n' "$section" ;;
		*) printf '%s\n' "$slot" ;;
	esac
}

qmodem_voip_adapter_section()
{
	match=
	selected_id=${QMODEM_VOIP_MODEM_ID:-}
	if [ -z "$selected_id" ]; then
		selected_id=$(uci -q get qmodem_voip.main.modem_id 2>/dev/null || true)
	fi
	for section in $(uci -q show qmodem 2>/dev/null |
		sed -n 's/^qmodem\.\([A-Za-z0-9_]*\)=modem-device$/\1/p'); do
		[ -z "$selected_id" ] || [ "$section" = "$selected_id" ] || continue
		case $(uci -q get "qmodem.$section.data_interface" 2>/dev/null || true) in
			usb|pcie) ;;
			*) continue ;;
		esac
		[ -n "$(uci -q get "qmodem.$section.at_port" 2>/dev/null || true)" ] || continue
		[ -z "$match" ] || return 1
		match=$section
	done
	[ -n "$match" ] || return 1
	printf '%s\n' "$match"
}

qmodem_voip_adapter_enable_ubus()
{
	section=$(qmodem_voip_adapter_section) || return 1
	[ "$(uci -q get "qmodem.$section.use_ubus" 2>/dev/null)" = 1 ] && return 0
	uci -q set "qmodem.$section.use_ubus=1" || return 1
	uci -q commit qmodem
}

qmodem_voip_adapter_usb_id()
{
	slot=$(qmodem_voip_adapter_usb_slot) || return 1
	root=${QMODEM_VOIP_SYSFS_ROOT:-/sys/bus/usb/devices}
	vendor=$(cat "$root/$slot/idVendor" 2>/dev/null) || return 1
	product=$(cat "$root/$slot/idProduct" 2>/dev/null) || return 1
	case $vendor in ''|*[!0-9a-fA-F]*) return 1 ;; esac
	case $product in ''|*[!0-9a-fA-F]*) return 1 ;; esac
	printf '%s:%s\n' "$vendor" "$product"
}

qmodem_voip_adapter_endpoint()
{
	section=$(qmodem_voip_adapter_section) || return 1
	[ "$(uci -q get "qmodem.$section.state")" != disabled ] || return 1
	port=$(uci -q get "qmodem.$section.at_port") || return 1
	case $port in /dev/ttyUSB*|/dev/ttyACM*|/dev/mhi_DUN*|/dev/wwan*at*) ;; *) return 1 ;; esac
	qmodem_voip_adapter_device_exists \
		"${QMODEM_VOIP_DEVICE_ROOT:-/dev}/${port#/dev/}" || return 1
	printf '%s\n' "$port"
}

qmodem_voip_adapter_pcm_endpoint()
{
	section=$(qmodem_voip_adapter_section) || return 1
	port=$(uci -q get "qmodem.$section.voice_pcm_port") || return 1
	case $port in /dev/ttyUSB*|/dev/ttyACM*) ;; *) return 1 ;; esac
	qmodem_voip_adapter_device_exists \
		"${QMODEM_VOIP_DEVICE_ROOT:-/dev}/${port#/dev/}" || return 1
	printf '%s\n' "$port"
}

qmodem_voip_adapter_normalize()
{
	command=$1
	response=$(tr -d '\r' | sed '/^AT/d; /^OK$/d; /^$/d')
	case $command in
		AT+CGMM|AT+CGMR|AT+QGMR) printf '%s\n' "$response" | sed -n '1p' ;;
		AT+CPIN\?) printf '%s\n' "$response" | sed -n 's/^+CPIN: //p' ;;
		AT+CREG\?)
			status=$(printf '%s\n' "$response" | awk -F, '/^\+CREG:[[:space:]]*[0-9]+[[:space:]]*,/ { s=$2; gsub(/[[:space:]]/, "", s); print s; exit }')
			case $status in 1|5) printf '%s\n' registered ;; *) printf '%s\n' unregistered ;; esac ;;
		AT+CEREG\?)
			status=$(printf '%s\n' "$response" | awk -F, '/^\+CEREG:[[:space:]]*[0-9]+[[:space:]]*,/ { s=$2; gsub(/[[:space:]]/, "", s); print s; exit }')
			case $status in 1|5) printf '%s\n' registered ;; *) printf '%s\n' unregistered ;; esac ;;
		AT+C5GREG\?)
			status=$(printf '%s\n' "$response" | awk -F, '/^\+C5GREG:[[:space:]]*[0-9]+[[:space:]]*,/ { s=$2; gsub(/[[:space:]]/, "", s); print s; exit }')
			case $status in 1|5) printf '%s\n' registered ;; *) printf '%s\n' unregistered ;; esac ;;
		AT+Q*)
			_qlib=${QMODEM_VOIP_LIB_DIR:-/usr/lib/qmodem_voip}
			if [ -r "$_qlib/vendors/quectel_common.sh" ]; then
				. "$_qlib/vendors/quectel_common.sh"
				qmodem_voip_quectel_normalize "$command" "$response" && return 0
			fi
			printf '%s\n' "$response" ;;
		*) printf '%s\n' "$response" ;;
	esac
}

qmodem_voip_adapter_port_open()
{
	target_port=$1
	daemon_ports=$(ubus -t 5 call at-daemon list) || return 1
	json_load "$daemon_ports" 2>/dev/null || return 1
	json_select ports || return 1
	json_get_keys daemon_port_keys
	for daemon_port_key in $daemon_port_keys; do
		json_select "$daemon_port_key" || return 1
		json_get_var daemon_port port
		json_get_var daemon_port_open is_open
		json_select ..
		[ "$daemon_port" = "$target_port" ] || continue
		[ "$daemon_port_open" = 1 ] && return 0
		return 1
	done
	return 1
}

qmodem_voip_adapter_at_raw()
{
	command=$1
	port=$(qmodem_voip_adapter_endpoint) || return 1
	command -v json_init >/dev/null 2>&1 || . /usr/share/libubox/jshn.sh || return 1
	if ! qmodem_voip_adapter_port_open "$port"; then
		json_init
		json_add_string at_port "$port"
		json_add_int baudrate 115200
		json_add_int databits 8
		json_add_int parity 0
		json_add_int stopbits 1
		json_add_int timeout 3
		ubus -t 5 call at-daemon open "$(json_dump)" >/dev/null 2>&1 || :
	fi
	json_init
	json_add_string at_port "$port"
	json_add_string at_cmd "$command"
	payload=$(json_dump)
	attempt=0
	while [ "$attempt" -lt 3 ]; do
		result=$(ubus -t 5 call at-daemon sendat "$payload") || result=
		status=$(printf '%s\n' "$result" | jsonfilter -e '@.status')
		end_flag=$(printf '%s\n' "$result" | jsonfilter -e '@.end_flag_matched')
		response=$(printf '%s\n' "$result" | jsonfilter -e '@.response')
		if [ "$status" = success ] && [ "$end_flag" = OK ] && [ -n "$response" ]; then
			printf '%s\n' "$response"
			return 0
		fi
		# Distinguish a modem rejection from transport loss for native fallback.
		case $end_flag in ERROR|'+CME ERROR:'|'+CMS ERROR:'|'NO CARRIER'|BUSY|'NO DIALTONE'|'COMMAND NOT SUPPORT') return 2 ;; esac
		attempt=$((attempt + 1))
		sleep 1
	done
	return 1
}

qmodem_voip_adapter_at()
{
	command=$1
	raw_response=$(qmodem_voip_adapter_at_raw "$command")
	raw_rc=$?
	[ "$raw_rc" -eq 0 ] || return "$raw_rc"
	printf '%s\n' "$raw_response" | qmodem_voip_adapter_normalize "$command"
}

qmodem_voip_adapter_rediscover()
{
	requested_slot=$1
	slot=$(qmodem_voip_adapter_usb_slot) || return 1
	[ "$slot" = "$requested_slot" ] || return 1
	qmodem_voip_adapter_endpoint || return 1
	section=$(qmodem_voip_adapter_section) || return 1
	[ -n "$(uci -q get "qmodem.$section.voice_pcm_port")" ] || return 0
	qmodem_voip_adapter_pcm_endpoint
}

qmodem_voip_adapter_wait_reenumeration()
{
	slot=$1
	want_audio=$2
	remaining=${3:-30}
	root=${QMODEM_VOIP_SYSFS_ROOT:-/sys/bus/usb/devices}
	proc=${QMODEM_VOIP_PROC_ASOUND_ROOT:-/proc/asound}
	saw_absent=0
	rescan_requested=0
	while [ "$remaining" -gt 0 ]; do
		endpoint=$(qmodem_voip_adapter_endpoint 2>/dev/null) || endpoint=
		pcm_endpoint=$(qmodem_voip_adapter_pcm_endpoint 2>/dev/null) || pcm_endpoint=
		[ -d "$root/$slot" ] && [ -n "$endpoint" ] || saw_absent=1
		# Reuse the owning scanner when Linux renumbers serial devices. USB
		# hotplug may race the old UCI endpoint; never guess a ttyUSB number.
		if [ "$saw_absent" = 1 ] && [ -d "$root/$slot" ] &&
		   [ "$rescan_requested" = 0 ] && command -v modem_scanc >/dev/null 2>&1; then
			modem_scanc add "$slot" usb 0 >/dev/null 2>&1 || :
			rescan_requested=1
		fi
		has_audio=0
		for card in "$root/$slot"/"$slot":*/sound/card*; do
			[ -d "$card" ] && has_audio=1 && break
		done
		if [ "$saw_absent" = 1 ] && [ -n "$endpoint" ] &&
		   { [ -z "$pcm_endpoint" ] || [ "$endpoint" != "$pcm_endpoint" ]; } &&
		   { [ "$want_audio" = any ] || [ "$has_audio" = "$want_audio" ]; }; then
			# The same tty name can now refer to a new USB device. Discard the
			# daemon's pre-reboot fd and response buffer for this modem only;
			# the next AT request opens the rediscovered endpoint afresh.
			command -v json_init >/dev/null 2>&1 || . /usr/share/libubox/jshn.sh || return 1
			json_init
			json_add_string at_port "$endpoint"
			ubus -t 5 call at-daemon close "$(json_dump)" >/dev/null 2>&1 || return 1
			[ "$want_audio" != any ] || return 0
			[ "$want_audio" = 0 ] && [ -n "$pcm_endpoint" ] && return 0
			grep -q 'playback.*capture' "$proc/pcm" 2>/dev/null && return 0
		fi
		sleep 1
		remaining=$((remaining - 1))
	done
	return 1
}

if [ "${0##*/}" = at_daemon_adapter.sh ]; then
	case ${1:-} in
	at)
		[ "$#" -eq 2 ] || exit 64
		qmodem_voip_adapter_at "$2"
		;;
	endpoint)
		[ "$#" -eq 1 ] || exit 64
		qmodem_voip_adapter_endpoint
		;;
	*)
		exit 64
		;;
	esac
fi
