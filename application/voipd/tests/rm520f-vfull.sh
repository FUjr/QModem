#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
drv="$root/files/usr/lib/qmodem_voip/vendors/quectel_rm520f.sh"
prof="$root/files/usr/share/qmodem_voip/profiles.d/15-quectel-rm520f-gl.json"
safety="$root/files/usr/sbin/qmodem_voip_modem_safety"

sh -n "$drv"
sh -n "$root/files/usr/lib/qmodem_voip/vendors/quectel_common.sh"
sh -n "$root/files/usr/lib/qmodem_voip/vendors/quectel_rm520n.sh"
sh -n "$safety"

# Zero AT+QCFG="usbcfg" writes in RM520F driver
! grep -q 'AT+QCFG=\\"usbcfg\\"' "$drv"
! grep -q 'AT+QCFG="usbcfg"' "$drv"
# Track B whitelist & dispatch wired
grep -q 'quectel_rm520n|quectel_rm520f|quectel_legacy' "$safety"
grep -q 'quectel_rm520f)' "$safety"

# Profile invariants: pure serial_pcm, experimental, nv_mutate_allowed=true, 64 ms
python3 - "$prof" <<'PY'
import json, re, sys
p = json.load(open(sys.argv[1]))
assert p["driver"] == "quectel_rm520f"
assert p["support_tier"] == "experimental"
assert p["nv_mutate_allowed"] is True
assert len(p["backends"]) == 1 and p["backends"][0]["type"] == "serial_pcm"
assert p["backends"][0]["transfer_interval_ms"] == 64
assert p["backends"][0]["driver_params"]["qsidet"] == 0
assert any(re.search(r, "RM520FGLBAR03A01M4G_01.200.01.200") for r in p["match"]["verified_firmware_regex"])
assert not any(re.search(r, "RM520FGLBAR01A01M4G_00.001") for r in p["match"]["verified_firmware_regex"])
PY

# Exercise quectel_common normalizers (ims 0/1/2, ue_usage_setting, QAUDRDY?)
sh -eu -c '
. "$1"
[ "$(qmodem_voip_quectel_normalize "AT+QCFG=\"ims\"" "+QCFG: \"ims\",2,1")" = "2" ]
[ "$(qmodem_voip_quectel_normalize "AT+QNWPREFCFG=\"ue_usage_setting\"" "+QNWPREFCFG: \"ue_usage_setting\",1")" = "1" ]
[ "$(qmodem_voip_quectel_normalize "AT+QAUDRDY?" "+QAUDRDY: 1")" = "1" ]
[ "$(qmodem_voip_quectel_normalize "AT+QSIDET?" "+QSIDET: 8192")" = "8192" ]
[ "$(qmodem_voip_quectel_normalize "AT+QSIDET?" "+QSIDET:0")" = "0" ]
qmodem_voip_adapter_at() { printf "+QAUDRDY: 1\n"; }
qmodem_voip_quectel_wait_audrdy 3
qmodem_voip_adapter_at() { printf "ERROR\n"; }
qmodem_voip_quectel_wait_audrdy 3
' sh "$root/files/usr/lib/qmodem_voip/vendors/quectel_common.sh"

# Verify ue_usage_setting transition, single CFUN cycle on ims/ue_usage change, and probe firmware output
python3 - "$drv" <<'PY'
import sys
src = open(sys.argv[1]).read()
assert 'SUPPORTED slot=%s method=serial_pcm firmware=%s' in src, 'probe missing firmware='
assert 'AT+QNWPREFCFG="ue_usage_setting",0' not in src and 'AT+QNWPREFCFG=\\"ue_usage_setting\\",0' not in src, 'must NOT force ue_usage_setting=0 (Voice Centric breaks 5G SA)'
assert 'AT+QNWPREFCFG="ue_usage_setting",1' in src or 'AT+QNWPREFCFG=\\"ue_usage_setting\\",1' in src, 'missing ue_usage_setting=1 self-heal'
assert 'AT+QNWPREFCFG=\\"ue_usage_setting\\",$f_ue_usage' in src, 'missing ue_usage_setting restore'
assert 'AT+CFUN=1,1' in src and 'AT+CFUN=0' not in src, 'must use AT+CFUN=1,1 full software reboot'
assert 'f_need_reboot=1' in src and 'f_restore_reboot=1' in src, 'missing reboot cycle guards'
PY

# Full state-machine mock tests directly invoking rm520f_dispatch
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
mkdir -p "$tmp/bin"
cat > "$tmp/bin/jsonfilter" <<'JF'
#!/bin/sh
python3 - "$@" <<'PY'
import json, sys, re
args = sys.argv[1:]
fpath = args[args.index("-i") + 1]
expr = args[args.index("-e") + 1]
data = json.load(open(fpath))
cur = [data]
parts = re.findall(r'\.([A-Za-z0-9_]+)|\[(\*|[0-9]+|@[A-Za-z0-9_]+="[^"]*")\]', expr.lstrip("@"))
for key, idx in parts:
    nxt = []
    if key:
        for item in cur:
            if isinstance(item, dict) and key in item:
                nxt.append(item[key])
    elif idx == "*":
        for item in cur:
            if isinstance(item, list):
                nxt.extend(item)
    elif idx.startswith("@"):
        m = re.match(r'@([A-Za-z0-9_]+)="([^"]*)"', idx)
        k, v = m.group(1), m.group(2)
        for item in cur:
            if isinstance(item, list):
                nxt.extend([x for x in item if isinstance(x, dict) and str(x.get(k)) == v])
    else:
        i = int(idx)
        for item in cur:
            if isinstance(item, list) and i < len(item):
                nxt.append(item[i])
    cur = nxt
if not cur:
    sys.exit(1)
for item in cur:
    if isinstance(item, bool):
        print("true" if item else "false")
    else:
        print(item)
PY
JF
chmod +x "$tmp/bin/jsonfilter"

PATH="$tmp/bin:$PATH" \
TMP_F="$tmp" \
QMODEM_VOIP_JOURNAL="$tmp/journal" \
QMODEM_VOIP_PROFILE_FILE="$prof" \
QMODEM_VOIP_LIB_DIR="$root/files/usr/lib/qmodem_voip" \
sh -eu -c '
. "$QMODEM_VOIP_LIB_DIR/vendors/quectel_rm520f.sh"
sleep() { :; }
uci() { echo auto; }
qmodem_voip_adapter_usb_slot() { echo 2-1; }
qmodem_voip_adapter_usb_id() { echo 2c7c:0801; }
qmodem_voip_adapter_enable_ubus() { :; }
qmodem_voip_adapter_wait_reenumeration() {
	printf "WAIT_REENUM %s %s %s\n" "$1" "$2" "$3" >> "$TMP_F/at"
	return 0
}
qmodem_voip_value() { qmodem_voip_adapter_at "$1"; }
qmodem_voip_adapter_at_raw() {
	printf "%s\n" "$1" >> "$TMP_F/at"
	case "$1" in
		"AT+CEREG?") cat "$TMP_F/cereg" ;;
		"AT+C5GREG?") cat "$TMP_F/c5greg" ;;
		"AT+QIMSCFG=\"ims_enable\"") cat "$TMP_F/ims_enable" ;;
		"AT+QCFG=\"ims\"") printf "+QCFG: \"ims\",%s,%s\n" "$(cat "$TMP_F/ims")" "$(cat "$TMP_F/ims_reg")" ;;
		*) qmodem_voip_adapter_at "$1" ;;
	esac
}
qmodem_voip_adapter_at() {
	printf "%s\n" "$1" >> "$TMP_F/at"
	case "$1" in
		"AT+CGMM") echo RM520F-GL ;;
		"AT+QGMR") echo RM520FGLBAR03A01M4G_01.200.01.200 ;;
		"AT+CLCC") cat "$TMP_F/calls" ;;
		"AT+CEREG?") cat "$TMP_F/cereg" ;;
		"AT+C5GREG?") cat "$TMP_F/c5greg" ;;
		"AT+QIMSCFG=\"ims_enable\"") cat "$TMP_F/ims_enable" ;;
		"AT+QCFG=\"ims\"") cat "$TMP_F/ims" ;;
		"AT+QCFG=\"ims\","*) printf "%s\n" "${1#AT+QCFG=\"ims\",}" > "$TMP_F/ims" ;;
		"AT+QCALLCFG=\"voice_disable\"") cat "$TMP_F/voice" ;;
		"AT+QCALLCFG=\"voice_disable\","*) printf "%s\n" "${1#AT+QCALLCFG=\"voice_disable\",}" > "$TMP_F/voice" ;;
		"AT+QNWPREFCFG=\"ue_usage_setting\"") cat "$TMP_F/ue_usage" ;;
		"AT+QNWPREFCFG=\"ue_usage_setting\","*) printf "%s\n" "${1#AT+QNWPREFCFG=\"ue_usage_setting\",}" > "$TMP_F/ue_usage" ;;
		"AT+QAUDMOD?") cat "$TMP_F/qaudmod" ;;
		AT+QAUDMOD=*) printf "%s\n" "${1#AT+QAUDMOD=}" > "$TMP_F/qaudmod" ;;
		"AT+QSIDET?") cat "$TMP_F/qsidet" ;;
		AT+QSIDET=*) printf "%s\n" "${1#AT+QSIDET=}" > "$TMP_F/qsidet" ;;
		"AT+QPCMV?") cat "$TMP_F/qpcmv" ;;
		AT+QPCMV=*)
			v=${1#AT+QPCMV=}
			if [ -f "$TMP_F/fail_qpcmv" ] && [ "$v" = "$(cat "$TMP_F/fail_qpcmv")" ]; then return 1; fi
			printf "%s\n" "$v" > "$TMP_F/qpcmv" ;;
		"AT+QDAI?") cat "$TMP_F/qdai" ;;
		AT+QDAI=*) printf "%s\n" "${1#AT+QDAI=}" > "$TMP_F/qdai" ;;
		"AT+QAUDCFG=\"qpcmv_cfg\"") cat "$TMP_F/pcmcfg" ;;
		"AT+QAUDCFG=\"qpcmv_cfg\","*) printf "%s\n" "${1#AT+QAUDCFG=\"qpcmv_cfg\",}" > "$TMP_F/pcmcfg" ;;
		"AT+QGPSCFG=\"outport\"") cat "$TMP_F/gps" ;;
		"AT+QGPSCFG=\"outport\","*) printf "%s\n" "${1#AT+QGPSCFG=\"outport\",}" | tr -d "\"" > "$TMP_F/gps" ;;
		"AT+QAUDRDY?") echo 1 ;;
		"AT+CFUN=1,1") echo "+QIMSCFG: \"ims_enable\",1,0,1" > "$TMP_F/ims_enable"; echo 1 > "$TMP_F/ims_reg" ;;
		*) return 1 ;;
	esac
}
reset_f() {
	rm -f "$QMODEM_VOIP_JOURNAL" "$TMP_F/fail_qpcmv"
	echo 0 > "$TMP_F/ims"
	echo 0 > "$TMP_F/ims_reg"
	echo registered > "$TMP_F/cereg"
	echo registered > "$TMP_F/c5greg"
	echo "+QIMSCFG: \"ims_enable\",1,0,1" > "$TMP_F/ims_enable"
	echo 1 > "$TMP_F/voice"
	echo 1 > "$TMP_F/ue_usage"
	echo 1 > "$TMP_F/qaudmod"
	echo 8192 > "$TMP_F/qsidet"
	echo 0,0 > "$TMP_F/qpcmv"
	echo x,0,0,4,0,0,1,0 > "$TMP_F/qdai"
	echo 8000,20 > "$TMP_F/pcmcfg"
	echo usbnmea > "$TMP_F/gps"
	: > "$TMP_F/calls"
	: > "$TMP_F/at"
	f_slot=2-1 f_firmware=RM520FGLBAR03A01M4G_01.200.01.200 f_policy=auto f_method=serial_pcm
	f_reason=none f_attempts=0 f_ims=0 f_voice=1 f_qpcmv=0,0 f_qaudmod=1
	f_qdai=x,0,0,4,0,0,1,0 f_pcmcfg=8000,20 f_gps=usbnmea f_ue_usage=1 f_qsidet=8192
}

# 1. Interrupted captured / configuring / reboot resume cleanly (NV already converged, ue_usage=1 preserved -> 0 CFUN)
for ph in captured configuring reboot; do
	reset_f
	echo 1 > "$TMP_F/ims"; echo 2 > "$TMP_F/voice"; echo 1 > "$TMP_F/ue_usage"
	echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"
	f_attempts=1
	rm520f_write "$ph"
	rm520f_dispatch enable
	[ "$(rm520f_get phase)" = enabled ]
	[ "$(rm520f_get attempts)" = 1 ]
	[ "$(cat "$TMP_F/ue_usage")" = 1 ]
	! grep -q "ue_usage_setting\",0" "$TMP_F/at"
	! grep -q "^AT+CFUN=" "$TMP_F/at"
done

# 1b. Self-heal existing un-rebooted enabled journal (attempts=1 + ims_enable=1,0,0) -> single AT+CFUN=1,1 reboot, keeps ue_usage=1
reset_f
echo 1 > "$TMP_F/ims"; echo 2 > "$TMP_F/voice"; echo 1 > "$TMP_F/ue_usage"
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"; echo 2 > "$TMP_F/qaudmod"; echo 1,0 > "$TMP_F/qpcmv"
echo "+QIMSCFG: \"ims_enable\",1,0,0" > "$TMP_F/ims_enable"
f_attempts=1
rm520f_write enabled
rm520f_dispatch enable
[ "$(rm520f_get phase)" = enabled ]
[ "$(rm520f_get attempts)" = 2 ]
[ "$(cat "$TMP_F/ue_usage")" = 1 ]
! grep -q "ue_usage_setting\",0" "$TMP_F/at"
[ "$(grep -c "^AT+CFUN=1,1$" "$TMP_F/at")" -eq 1 ]
grep -q "^WAIT_REENUM 2-1 any 120$" "$TMP_F/at"

# 1c. Fresh enable with NV converged (ue_usage=1) but ims_enable=1,0,0 (attempts=0) triggers single AT+CFUN=1,1 reboot
reset_f
echo 1 > "$TMP_F/ims"; echo 2 > "$TMP_F/voice"; echo 1 > "$TMP_F/ue_usage"
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"
echo "+QIMSCFG: \"ims_enable\",1,0,0" > "$TMP_F/ims_enable"
rm520f_dispatch enable
[ "$(rm520f_get phase)" = enabled ]
[ "$(rm520f_get attempts)" = 1 ]
[ "$(cat "$TMP_F/ue_usage")" = 1 ]
! grep -q "ue_usage_setting\",0" "$TMP_F/at"
[ "$(grep -c "^AT+CFUN=1,1$" "$TMP_F/at")" -eq 1 ]

# 1d. Existing journal with baseline_ue_usage=1 but NV stuck at 0 (from older build) self-heals to 1 + single AT+CFUN=1,1
reset_f
echo 1 > "$TMP_F/ims"; echo 2 > "$TMP_F/voice"; echo 0 > "$TMP_F/ue_usage"
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"; echo 2 > "$TMP_F/qaudmod"; echo 1,0 > "$TMP_F/qpcmv"
f_attempts=1
rm520f_write enabled
rm520f_dispatch enable
[ "$(rm520f_get phase)" = enabled ]
[ "$(rm520f_get attempts)" = 2 ]
[ "$(cat "$TMP_F/ue_usage")" = 1 ]
grep -q "^AT+QNWPREFCFG=\"ue_usage_setting\",1$" "$TMP_F/at"
! grep -q "ue_usage_setting\",0" "$TMP_F/at"
[ "$(grep -c "^AT+CFUN=1,1$" "$TMP_F/at")" -eq 1 ]

# 2. Interrupted reboot with NV NOT converged & attempts=2 hits budget cap -> failed
reset_f
f_attempts=2
rm520f_write reboot
if rm520f_dispatch enable; then exit 1; fi
[ "$(rm520f_get phase)" = failed ]
! grep -q "^AT+CFUN=" "$TMP_F/at"

# 3. Interrupted reboot with NV NOT converged & attempts=1 performs bounded retry -> enabled
reset_f
f_attempts=1
rm520f_write reboot
rm520f_dispatch enable
[ "$(rm520f_get phase)" = enabled ]
[ "$(rm520f_get attempts)" = 2 ]
[ "$(grep -c "^AT+CFUN=1,1$" "$TMP_F/at")" -eq 1 ]
rm520f_dispatch disable
[ ! -f "$QMODEM_VOIP_JOURNAL" ]
[ "$(cat "$TMP_F/ims")" = 0 ] && [ "$(cat "$TMP_F/ue_usage")" = 1 ] && [ "$(cat "$TMP_F/qaudmod")" = 1 ]

# 3b. Restore triggers AT+CFUN=1,1 when ONLY voice_disable differs from baseline
reset_f
echo 2 > "$TMP_F/voice"
f_ims=0 f_voice=1 f_ue_usage=0 f_qdai=x,0,0,4,0,0,1,1 f_qaudmod=1 f_qpcmv=0,0 f_attempts=1
echo 0 > "$TMP_F/ims"; echo 0 > "$TMP_F/ue_usage"; echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"
rm520f_write enabled
rm520f_dispatch disable
[ ! -f "$QMODEM_VOIP_JOURNAL" ]
[ "$(cat "$TMP_F/voice")" = 1 ]
[ "$(grep -c "^AT+CFUN=1,1$" "$TMP_F/at")" -eq 1 ]

# 4a. attempts=3 + phase=restoring with baseline_qpcmv=1,0, current=0, baseline_qaudmod=1, current=0 -> 0 CFUN restore
reset_f
f_qpcmv=1,0 f_qaudmod=1 f_attempts=3
echo 0 > "$TMP_F/qpcmv"; echo 0 > "$TMP_F/qaudmod"
rm520f_write restoring
rm520f_dispatch disable
[ ! -f "$QMODEM_VOIP_JOURNAL" ]
[ "$(cat "$TMP_F/qpcmv")" = 1,0 ]
[ "$(cat "$TMP_F/qaudmod")" = 1 ]
! grep -q "^AT+CFUN=" "$TMP_F/at"

# 4b. attempts=3 + phase=restoring with baseline_qpcmv=0, current=0 -> succeeds cleanly with 0 CFUN
reset_f
f_qpcmv=0 f_attempts=3
echo 0 > "$TMP_F/qpcmv"
rm520f_write restoring
rm520f_dispatch disable
[ ! -f "$QMODEM_VOIP_JOURNAL" ]
! grep -q "^AT+CFUN=" "$TMP_F/at"

# 4c. attempts=3 with persistent QDAI mismatch -> fails closed with 0 CFUN
reset_f
f_attempts=3
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"
rm520f_write restoring
if rm520f_dispatch disable; then exit 1; fi
[ -f "$QMODEM_VOIP_JOURNAL" ]
! grep -q "^AT+CFUN=" "$TMP_F/at"

# 5. failed/restoring/restored reject enable with zero AT writes
for ph in failed restoring restored; do
	reset_f
	rm520f_write "$ph"
	: > "$TMP_F/at"
	if rm520f_dispatch enable; then exit 1; fi
	if grep -E "^AT\+(CFUN=|QPCMV=|QCFG=|QDAI=|QAUDMOD=|QCALLCFG=|QNWPREFCFG=|QSIDET=)" "$TMP_F/at"; then exit 1; fi
done

# 6. Active voice call blocks enable/disable/reprobe without clobbering phase to failed
reset_f
rm520f_write reboot
echo "+CLCC: 1,1,0,0,0" > "$TMP_F/calls"
if rm520f_dispatch enable; then exit 1; fi
[ "$(rm520f_get phase)" = reboot ]
if rm520f_dispatch disable; then exit 1; fi
[ "$(rm520f_get phase)" = reboot ]
if rm520f_dispatch reprobe; then exit 1; fi
[ "$(rm520f_get phase)" = reboot ]

# 7. reprobe failure converges via restore and writes failed
reset_f
echo 1 > "$TMP_F/ims"; echo 2 > "$TMP_F/voice"; echo 1 > "$TMP_F/ue_usage"
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"; echo 2 > "$TMP_F/qaudmod"; echo 1,0 > "$TMP_F/qpcmv"
rm520f_write enabled
echo 1,0 > "$TMP_F/fail_qpcmv"
if rm520f_dispatch reprobe; then exit 1; fi
[ "$(rm520f_get phase)" = failed ]
[ "$(cat "$TMP_F/ims")" = 0 ] && [ "$(cat "$TMP_F/ue_usage")" = 1 ]

# 8a. QCFG "ims",1,1 (registered) + QIMSCFG "ims_enable",1,0,0 -> 0 AT+CFUN=1,1 reboots
reset_f
echo 1 > "$TMP_F/ims"; echo 1 > "$TMP_F/ims_reg"; echo 2 > "$TMP_F/voice"; echo 1 > "$TMP_F/ue_usage"
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"; echo 2 > "$TMP_F/qaudmod"; echo 1,0 > "$TMP_F/qpcmv"
echo "+QIMSCFG: \"ims_enable\",1,0,0" > "$TMP_F/ims_enable"
f_attempts=1
rm520f_write enabled
rm520f_dispatch enable
[ "$(rm520f_get phase)" = enabled ]
[ "$(rm520f_get attempts)" = 1 ]
! grep -q "^AT+CFUN=" "$TMP_F/at"

# 8b. QCFG "ims",1,0 (unregistered) + QIMSCFG "ims_enable",1,0,0 on enable -> 1 AT+CFUN=1,1 reboot
reset_f
echo 1 > "$TMP_F/ims"; echo 0 > "$TMP_F/ims_reg"; echo 2 > "$TMP_F/voice"; echo 1 > "$TMP_F/ue_usage"
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"; echo 2 > "$TMP_F/qaudmod"; echo 1,0 > "$TMP_F/qpcmv"
echo "+QIMSCFG: \"ims_enable\",1,0,0" > "$TMP_F/ims_enable"
f_attempts=0
rm520f_write enabled
rm520f_dispatch enable
[ "$(rm520f_get phase)" = enabled ]
[ "$(rm520f_get attempts)" = 1 ]
[ "$(grep -c "^AT+CFUN=1,1$" "$TMP_F/at")" -eq 1 ]

# 8c. recover with IMS inactive -> 0 reboots (f_allow_ims_reboot=0)
reset_f
echo 1 > "$TMP_F/ims"; echo 0 > "$TMP_F/ims_reg"; echo 2 > "$TMP_F/voice"; echo 1 > "$TMP_F/ue_usage"
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"; echo 0 > "$TMP_F/qaudmod"; echo 0,0 > "$TMP_F/qpcmv"
echo "+QIMSCFG: \"ims_enable\",1,0,0" > "$TMP_F/ims_enable"
f_attempts=0
rm520f_write enabled
rm520f_dispatch recover
[ "$(rm520f_get phase)" = enabled ]
[ "$(rm520f_get attempts)" = 0 ]
! grep -q "^AT+CFUN=" "$TMP_F/at"

# 8d. Unregistered CEREG/C5GREG with 1,0,0 -> 0 reboots (wait_network returns 1 as expected)
reset_f
echo unregistered > "$TMP_F/cereg"; echo unregistered > "$TMP_F/c5greg"
echo 1 > "$TMP_F/ims"; echo 0 > "$TMP_F/ims_reg"; echo 2 > "$TMP_F/voice"; echo 1 > "$TMP_F/ue_usage"
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"; echo 0 > "$TMP_F/qaudmod"; echo 0,0 > "$TMP_F/qpcmv"
echo "+QIMSCFG: \"ims_enable\",1,0,0" > "$TMP_F/ims_enable"
f_attempts=0
rm520f_write enabled
if rm520f_ims_volte_inactive; then exit 1; fi
if rm520f_dispatch enable; then exit 1; fi
[ "$(rm520f_get attempts)" = 0 ]
! grep -q "^AT+CFUN=" "$TMP_F/at"

# 8e. Multi-field +CEREG: 2,1,"5C0A","09A23D01",7 normalizes to registered; 2,10 does NOT match 1
(
. "$QMODEM_VOIP_LIB_DIR/at_daemon_adapter.sh"
[ "$(printf "+CEREG: 2,1,\"5C0A\",\"09A23D01\",7\r\n" | qmodem_voip_adapter_normalize "AT+CEREG?")" = registered ]
[ "$(printf "+C5GREG: 2,5,\"1111\",\"2222\",11\r\n" | qmodem_voip_adapter_normalize "AT+C5GREG?")" = registered ]
[ "$(printf "+CEREG: 2,10,\"5C0A\",\"09A23D01\",7\r\n" | qmodem_voip_adapter_normalize "AT+CEREG?")" = unregistered ]
)

# 9. QSIDET=0 configured after QAUDMOD, re-asserted on recover after cold reboot, restored on disable, never written in arm
reset_f
rm520f_dispatch enable
[ "$(rm520f_get baseline_qsidet)" = 8192 ]
[ "$(cat "$TMP_F/qsidet")" = 0 ]
qaud_line=$(grep -n "^AT+QAUDMOD=2$" "$TMP_F/at" | head -n 1 | cut -d: -f1)
qsidet_line=$(grep -n "^AT+QSIDET=0$" "$TMP_F/at" | head -n 1 | cut -d: -f1)
[ -n "$qaud_line" ] && [ -n "$qsidet_line" ] && [ "$qsidet_line" -gt "$qaud_line" ]
: > "$TMP_F/at"
echo 8192 > "$TMP_F/qsidet"
rm520f_dispatch verify
! grep -q "QSIDET=" "$TMP_F/at"
rm520f_dispatch arm
! grep -q "QSIDET=" "$TMP_F/at"
rm520f_dispatch recover
[ "$(cat "$TMP_F/qsidet")" = 0 ]
grep -q "^AT+QSIDET=0$" "$TMP_F/at"
rm520f_dispatch disable
[ ! -f "$QMODEM_VOIP_JOURNAL" ]
[ "$(cat "$TMP_F/qsidet")" = 8192 ]

# 10. Legacy 19-field schema=3 journal backward-compatibility (no baseline_qsidet line, valid 19-field checksum)
reset_f
rm -f "${QMODEM_VOIP_JOURNAL}.previous"
unset f_qsidet
cat > "$TMP_F/legacy19" <<EOF
schema=3
driver=quectel_rm520f
profile_id=quectel-rm520f-gl
slot=2-1
firmware=RM520FGLBAR03A01M4G_01.200.01.200
audio_policy=auto
media_method=serial_pcm
phase=enabled
fallback_reason=none
attempts=1
baseline_ims=0
baseline_voice=1
baseline_qpcmv=0,0
baseline_qaudmod=1
baseline_qdai=x,0,0,4,0,0,1,0
baseline_qpcmv_cfg=8000,20
baseline_gps=usbnmea
baseline_ue_usage=1
EOF
legacy_sum=$(sha256sum "$TMP_F/legacy19" | awk "{print \$1}")
printf "checksum=%s\n" "$legacy_sum" >> "$TMP_F/legacy19"
cp "$TMP_F/legacy19" "$QMODEM_VOIP_JOURNAL"
echo 1 > "$TMP_F/ims"; echo 2 > "$TMP_F/voice"; echo 1 > "$TMP_F/ue_usage"
echo x,0,0,4,0,0,1,1 > "$TMP_F/qdai"; echo 2 > "$TMP_F/qaudmod"; echo 1,0 > "$TMP_F/qpcmv"
echo 8192 > "$TMP_F/qsidet"
rm520f_read
[ "$f_qsidet" = unknown ]
[ ! -e "${QMODEM_VOIP_JOURNAL}.previous" ]
rm520f_dispatch verify
rm520f_dispatch recover
[ "$(cat "$TMP_F/qsidet")" = 0 ]
[ ! -e "${QMODEM_VOIP_JOURNAL}.previous" ]
echo 8192 > "$TMP_F/qsidet"
rm520f_dispatch enable
[ ! -e "${QMODEM_VOIP_JOURNAL}.previous" ]
echo 0 > "$TMP_F/qaudmod"
echo 8192 > "$TMP_F/qsidet"
rm520f_dispatch enable
[ "$(cat "$TMP_F/qsidet")" = 0 ]
[ "$(rm520f_get baseline_qsidet)" = unknown ]
[ ! -e "${QMODEM_VOIP_JOURNAL}.previous" ]
echo 8192 > "$TMP_F/qsidet"
: > "$TMP_F/at"
rm520f_dispatch disable
[ ! -f "$QMODEM_VOIP_JOURNAL" ]
[ ! -e "${QMODEM_VOIP_JOURNAL}.previous" ]
! grep -q "QSIDET=" "$TMP_F/at"
'

echo "PASS: RM520F V-FULL pure serial_pcm, zero usbcfg writes, Track B whitelist, common normalizers, ue_usage_setting & CFUN cycle, crash/restore recovery"
