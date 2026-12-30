#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

export QMODEM_VOIP_LIB_DIR="$ROOT/files/usr/lib/qmodem_voip"
export QMODEM_VOIP_SYSFS_ROOT="$TMP/sys"
export QMODEM_VOIP_PROC_ASOUND_ROOT="$TMP/proc"
export QMODEM_VOIP_JOURNAL="$TMP/journal"
export QMODEM_VOIP_SAFETY_LOCK="$TMP/safety.lock"

mkdir -p "$TMP/sys/2-1/2-1:1.6/sound/card0" "$TMP/proc" "$TMP/dev" "$TMP/profiles" "$TMP/bin"
printf '00-00: USB Audio : playback 1 : capture 1\n' >"$TMP/proc/pcm"
printf '12d1\n' >"$TMP/sys/2-1/idVendor"
printf '15c1\n' >"$TMP/sys/2-1/idProduct"

AT_LOG="$TMP/at.log"
: >"$AT_LOG"
qmodem_voip_adapter_at() {
	printf '%s\n' "$1" >>"$AT_LOG"
	case "$1" in
		'AT+CPIN?') printf 'READY\n' ;;
		'AT+CEREG?') printf '%s\n' "${TEST_REG:-registered}" ;;
		'AT+C5GREG?') printf 'unregistered\n' ;;
		'AT+CREG?') printf 'unregistered\n' ;;
		*) return 1 ;;
	esac
}
qmodem_voip_value() { qmodem_voip_adapter_at "$1"; }
qmodem_voip_adapter_usb_slot() { printf '2-1\n'; }
qmodem_voip_adapter_slot() { printf '2-1\n'; }
qmodem_voip_adapter_bus() { printf '%s\n' "${TEST_BUS:-usb}"; }
qmodem_voip_adapter_pcm_endpoint() { printf '/dev/ttyACM1\n'; }

. "$QMODEM_VOIP_LIB_DIR/journal.sh"

# Test 1: all 4 Track A plugins must reject 'unregistered' and accept 'registered' with zero NV writes.
for drv in generic_uac alsa_card external_pcm generic_serial_pcm; do
	rm -f "$QMODEM_VOIP_JOURNAL"
	: >"$AT_LOG"
	export QMODEM_VOIP_ALSA_DEVICE="hw:0,0"
	export QMODEM_VOIP_PROFILE_ID="test-$drv"
	export QMODEM_VOIP_SUPPORT_TIER="experimental"
	. "$QMODEM_VOIP_LIB_DIR/vendors/${drv}.sh"

	TEST_REG=unregistered
	if vendor_probe >/dev/null 2>&1; then
		echo "FAIL: Track A plugin $drv accepted unregistered state" >&2
		exit 1
	fi
	TEST_REG=registered
	vendor_probe >/dev/null
	vendor_capture_baseline
	vendor_apply_backend
	vendor_verify_backend
	vendor_arm_call
	[ "$(qmodem_voip_journal_get schema)" = 3 ]
	[ "$(qmodem_voip_journal_get nv_mutated)" = 0 ]
	[ "$(qmodem_voip_journal_get driver)" = "$drv" ]
	qmodem_voip_journal_verify_checksum
	if grep -E '^AT\+(QCFG|GTUSBMODE|QDAI|CFUN|QPOWD)' "$AT_LOG"; then
		echo "FAIL: Track A plugin $drv emitted NV-mutating AT command" >&2
		exit 1
	fi
	vendor_restore_baseline
	[ ! -f "$QMODEM_VOIP_JOURNAL" ]
done

# Test 2: Quectel normalizer accepts non-CMCC/CU carriers (e.g. CT and overseas).
. "$QMODEM_VOIP_LIB_DIR/at_daemon_adapter.sh"
out=$(printf '+QMBNCFG: "list",0,1,1,"CT_Volte_OpenMkt"\nOK\n' | qmodem_voip_adapter_normalize 'AT+QMBNCFG="list"')
[ -n "$out" ] && [ "$out" != none ]
[ "$(printf '+CREG: 0,1\nOK\n' | qmodem_voip_adapter_normalize 'AT+CREG?')" = registered ]
[ "$(printf '+CREG: 0,0\nOK\n' | qmodem_voip_adapter_normalize 'AT+CREG?')" = unregistered ]

# Test 3: Dispatcher refuses Track B driver when profile has nv_mutate_allowed=false.
cat >"$TMP/profiles/bad-trackb.json" <<'EOF'
{
  "schema": 2,
  "id": "bad-trackb",
  "driver": "quectel_rm520n",
  "support_tier": "experimental",
  "nv_mutate_allowed": false,
  "match": {
    "models": ["FAKE-MODEM"],
    "usb_ids": ["12d1:15c1"],
    "buses": ["usb"]
  },
  "backends": [{ "type": "uac" }]
}
EOF
cat >"$TMP/adapter.sh" <<EOF
qmodem_voip_adapter_bus() { echo usb; }
qmodem_voip_adapter_usb_slot() { echo 2-1; }
qmodem_voip_adapter_usb_id() { echo 12d1:15c1; }
qmodem_voip_adapter_at() {
	case "\$1" in
		'AT+CGMM') echo FAKE-MODEM ;;
		*) return 1 ;;
	esac
}
EOF
cat >"$TMP/bin/jsonfilter" <<'EOF'
#!/bin/sh
python3 -c '
import json, sys, re
f = sys.argv[2]; expr = sys.argv[4]
d = json.load(open(f))
cur = [d]
for tok in re.findall(r"\.([A-Za-z0-9_]+)|\[(\*|[0-9]+)\]", expr.lstrip("@")):
    nxt = []
    if tok[0]:
        for c in cur:
            if isinstance(c, dict) and tok[0] in c:
                nxt.append(c[tok[0]])
    else:
        for c in cur:
            if isinstance(c, list):
                if tok[1] == "*": nxt.extend(c)
                elif int(tok[1]) < len(c): nxt.append(c[int(tok[1])])
    cur = nxt
if not cur: sys.exit(1)
for item in cur:
    if isinstance(item, bool): print("true" if item else "false")
    else: print(item)
' "$@"
EOF
chmod +x "$TMP/bin/jsonfilter"
if PATH="$TMP/bin:$PATH" QMODEM_VOIP_PROFILES_DIR="$TMP/profiles" \
   QMODEM_VOIP_ADAPTER="$TMP/adapter.sh" QMODEM_VOIP_SUPPORTS="$TMP/no-supports.json" \
   sh "$ROOT/files/usr/sbin/qmodem_voip_modem_safety" probe >/dev/null 2>&1; then
	echo 'FAIL: dispatcher allowed Track B driver with nv_mutate_allowed=false' >&2
	exit 1
fi

# Test 4: Track B RM520N-GL rejects wrong VID:PID and 8-field usbcfg.
QMODEM_VOIP_LIB_DIR="$ROOT/files/usr/lib/qmodem_voip"
. "$QMODEM_VOIP_LIB_DIR/vendors/quectel_rm520n.sh"
if printf '0x2c7c,0x0801,1,1,1,1,1,0\n' | rm520n_usb_tuple "0x2c7c,0x0801,1,1,1,1,1,0" 1 >/dev/null 2>&1; then
	echo 'FAIL: rm520n_usb_tuple accepted 8-field usbcfg' >&2
	exit 1
fi
if rm520n_usb_tuple "0x12d1,0x15c1,1,1,1,1,1,0,0" 1 >/dev/null 2>&1; then
	echo 'FAIL: rm520n_usb_tuple accepted non-2c7c:0801 tuple' >&2
	exit 1
fi

# Test 5: generic_uac rejects stale quectel_rm520n Track B journal.
rm -f "$QMODEM_VOIP_JOURNAL"
qmodem_voip_journal_write_v3 enabled quectel_rm520n quectel-rm520n-gl 2-1 usb serial_pcm verified 1
export QMODEM_VOIP_PROFILE_ID="quectel-rm520f-gl"
. "$QMODEM_VOIP_LIB_DIR/vendors/generic_uac.sh"
if vendor_verify_backend >/dev/null 2>&1; then
	echo 'FAIL: generic_uac accepted stale quectel_rm520n journal' >&2
	exit 1
fi
rm -f "$QMODEM_VOIP_JOURNAL"

# Test 6: AT+CGMM failure with QMODEM_VOIP_MODEM_MODEL=rm520f-gl must NOT fall back to generic_serial_pcm,
# and disable must clean up an existing Track A generic_serial_pcm journal cleanly.
mkdir -p "$TMP/p6" "$TMP/sys/2-1" "$TMP/dev"
printf '2c7c\n' >"$TMP/sys/2-1/idVendor"
printf '0801\n' >"$TMP/sys/2-1/idProduct"
printf 'RM520F-GL\n' >"$TMP/sys/2-1/product"
: >"$TMP/dev/ttyUSB1"
cp "$ROOT/files/usr/share/qmodem_voip/profiles.d/15-quectel-rm520f-gl.json" "$TMP/p6/"
cp "$ROOT/files/usr/share/qmodem_voip/profiles.d/98-generic-serial-pcm.json" "$TMP/p6/"
cat >"$TMP/adapter_busy.sh" <<'EOF'
qmodem_voip_adapter_bus() { echo usb; }
qmodem_voip_adapter_usb_slot() { echo 2-1; }
qmodem_voip_adapter_usb_id() { echo 2c7c:0801; }
qmodem_voip_adapter_pcm_endpoint() { echo /dev/ttyUSB1; }
qmodem_voip_adapter_at() { return 1; }
EOF
if PATH="$TMP/bin:$PATH" QMODEM_VOIP_PROFILES_DIR="$TMP/p6" \
   QMODEM_VOIP_ADAPTER="$TMP/adapter_busy.sh" QMODEM_VOIP_SUPPORTS="$TMP/no-supports.json" \
   QMODEM_VOIP_ALLOW_EXPERIMENTAL=1 QMODEM_VOIP_MODEM_MODEL=rm520f-gl QMODEM_VOIP_PCM_PORT=/dev/ttyUSB1 \
   sh "$ROOT/files/usr/sbin/qmodem_voip_modem_safety" probe >/dev/null 2>&1; then
	echo 'FAIL: busy AT+CGMM fell back to generic_serial_pcm instead of failing closed under quectel_rm520f' >&2
	exit 1
fi
qmodem_voip_journal_write_v3 enabled generic_serial_pcm generic-serial-pcm 2-1 usb serial_pcm experimental 0 audio_policy=serial_pcm
PATH="$TMP/bin:$PATH" QMODEM_VOIP_PROFILES_DIR="$TMP/p6" \
QMODEM_VOIP_ADAPTER="$TMP/adapter_busy.sh" QMODEM_VOIP_SUPPORTS="$TMP/no-supports.json" \
QMODEM_VOIP_ALLOW_EXPERIMENTAL=1 QMODEM_VOIP_MODEM_MODEL=rm520f-gl QMODEM_VOIP_PCM_PORT=/dev/ttyUSB1 \
sh "$ROOT/files/usr/sbin/qmodem_voip_modem_safety" disable
[ ! -f "$QMODEM_VOIP_JOURNAL" ] || { echo 'FAIL: disable did not remove Track A generic_serial_pcm journal' >&2; exit 1; }

echo 'PASS: dual-track safety gates, unregistered rejection, carrier unlock, stale journal guard, NV-mutation guard, AT-busy fallback guard, and Track A disable cleanup'
