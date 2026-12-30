#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

export QMODEM_VOIP_DEVICE_ROOT="$TMP/dev"
export QMODEM_VOIP_SYSFS_ROOT="$TMP/sys"
mkdir -p "$TMP/dev" "$TMP/sys/2-1"
: >"$TMP/dev/mhi_DUN0"
: >"$TMP/dev/wwan0at0"
: >"$TMP/dev/ttyACM1"

uci() {
	[ "${1:-}" = -q ] && shift
	case "$1:$2" in
		show:qmodem)
			printf 'qmodem.m_pcie=modem-device\n'
			printf 'qmodem.m_wwan=modem-device\n'
			;;
		get:qmodem.m_pcie.data_interface) echo pcie ;;
		get:qmodem.m_pcie.name) echo fm350-gl ;;
		get:qmodem.m_pcie.manufacturer) echo fibocom ;;
		get:qmodem.m_pcie.at_port) echo /dev/mhi_DUN0 ;;
		get:qmodem.m_pcie.path) echo /sys/bus/pci/devices/0000:01:00.0 ;;
		get:qmodem.m_wwan.data_interface) echo pcie ;;
		get:qmodem.m_wwan.name) echo custom-5g ;;
		get:qmodem.m_wwan.manufacturer) echo generic ;;
		get:qmodem.m_wwan.at_port) echo /dev/wwan0at0 ;;
		get:qmodem.m_wwan.voice_pcm_port) echo /dev/ttyACM1 ;;
		get:qmodem.m_wwan.path) echo /sys/bus/pci/devices/0000:02:00.0 ;;
		get:qmodem_voip.main.modem_id) printf '%s\n' "${TEST_MAIN_MODEM_ID:-}" ;;
		*) return 1 ;;
	esac
}

. "$ROOT/files/usr/lib/qmodem_voip/at_daemon_adapter.sh"
qmodem_voip_adapter_device_exists() { [ -e "$1" ]; }

# Multiple modems without explicit modem_id must fail closed.
unset QMODEM_VOIP_MODEM_ID TEST_MAIN_MODEM_ID || true
if qmodem_voip_adapter_section >/dev/null 2>&1; then
	echo 'FAIL: adapter accepted ambiguous multi-modem selection' >&2
	exit 1
fi

# Disambiguate via qmodem_voip.main.modem_id -> m_pcie (/dev/mhi_DUN0).
TEST_MAIN_MODEM_ID=m_pcie
export TEST_MAIN_MODEM_ID
[ "$(qmodem_voip_adapter_section)" = m_pcie ]
[ "$(qmodem_voip_adapter_bus)" = pcie ]
[ "$(qmodem_voip_adapter_endpoint)" = /dev/mhi_DUN0 ]
[ "$(qmodem_voip_adapter_slot)" = 0000:01:00.0 ]
if qmodem_voip_adapter_usb_slot >/dev/null 2>&1; then
	echo 'FAIL: PCIe modem returned a USB slot' >&2
	exit 1
fi
qmodem_voip_adapter_modem_meta | grep -qx 'name=fm350-gl'

# Disambiguate via QMODEM_VOIP_MODEM_ID env -> m_wwan (/dev/wwan0at0 + /dev/ttyACM1).
QMODEM_VOIP_MODEM_ID=m_wwan
export QMODEM_VOIP_MODEM_ID
[ "$(qmodem_voip_adapter_section)" = m_wwan ]
[ "$(qmodem_voip_adapter_endpoint)" = /dev/wwan0at0 ]
[ "$(qmodem_voip_adapter_pcm_endpoint)" = /dev/ttyACM1 ]
[ "$(qmodem_voip_adapter_slot)" = 0000:02:00.0 ]

echo 'PASS: PCIe/MHI/wwan AT discovery, arbitrary models, and modem_id disambiguation'
