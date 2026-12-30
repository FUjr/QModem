#!/bin/sh
# Quectel-private AT response normalization helpers.
# Carrier allowlisting (CMCC/CU) is intentionally removed so CT and overseas IMS work.

qmodem_voip_quectel_normalize() {
	local command=$1 response=$2
	case "$command" in
		AT+QMBNCFG=\"list\")
			if [ -n "$response" ]; then
				printf '%s\n' "$response" | sed -n '1p'
			else
				printf '%s\n' none
			fi
			;;
		AT+QCFG=\"ims\")
			printf '%s\n' "$response" | sed -n 's/^+QCFG: "ims",\([012]\)\(,.*\)\{0,1\}$/\1/p'
			;;
		AT+QNWPREFCFG=\"ue_usage_setting\")
			printf '%s\n' "$response" | sed -n 's/^+QNWPREFCFG: "ue_usage_setting",\([01]\).*$/\1/p'
			;;
		AT+QAUDRDY\?)
			printf '%s\n' "$response" | sed -n 's/^+QAUDRDY: *\([01]\).*$/\1/p'
			;;
		AT+QCALLCFG=\"voice_disable\")
			printf '%s\n' "$response" | sed -n 's/^+QCALLCFG: "voice_disable",//p'
			;;
		AT+QPCMV\?)
			printf '%s\n' "$response" | sed -n 's/^+QPCMV: //p'
			;;
		AT+QDAI\?)
			printf '%s\n' "$response" | sed -n 's/^+QDAI: //p'
			;;
		AT+QAUDCFG=\"qpcmv_cfg\")
			printf '%s\n' "$response" | sed -n 's/^+QAUDCFG: "[Qq][Pp][Cc][Mm][Vv]_[Cc][Ff][Gg]",//p'
			;;
		AT+QAUDMOD\?)
			printf '%s\n' "$response" | sed -n 's/^+QAUDMOD: //p'
			;;
		AT+QSIDET\?)
			printf '%s\n' "$response" | sed -n 's/^+QSIDET: *//p'
			;;
		AT+QGPSCFG=\"outport\")
			printf '%s\n' "$response" | sed -n 's/^+QGPSCFG: "outport",//p'
			;;
		AT+QCFG=\"usbcfg\")
			printf '%s\n' "$response" | sed -n 's/^+QCFG: "usbcfg",//p'
			;;
		*)
			return 1
			;;
	esac
}

# Poll AT+QAUDRDY? up to max_tries (default 15 x 1s). Returns 0 when ready
# or when the modem does not support AT+QAUDRDY? (bounded graceful fallback).
qmodem_voip_quectel_wait_audrdy() {
	local max_tries=${1:-15} tries=0 resp norm
	while [ "$tries" -lt "$max_tries" ]; do
		if ! resp=$(qmodem_voip_adapter_at 'AT+QAUDRDY?' 2>/dev/null); then
			return 0
		fi
		case "$resp" in
			*ERROR*|*error*) return 0 ;;
		esac
		norm=$(qmodem_voip_quectel_normalize 'AT+QAUDRDY?' "$resp" || true)
		[ "$norm" = "1" ] && return 0
		tries=$((tries + 1))
		[ "$tries" -lt "$max_tries" ] && sleep 1
	done
	return 1
}
