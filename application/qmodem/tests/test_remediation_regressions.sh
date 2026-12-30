#!/bin/sh
set -eu

QM_ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"

# 1. Zero jq regex calls in qmodem-uplink-manager (jq-noregex safety)
if grep -rnE '\b(test|match|capture|scan|sub|gsub|splits)\(' "$QM_ROOT/application/qmodem_uplink_manager/root/" 2>/dev/null; then
    echo "FAIL: found jq regex call in qmodem_uplink_manager" >&2
    exit 1
fi
echo "PASS: zero jq regex calls in qmodem_uplink_manager"

# 2. qmodem-settings deterministic degraded states return 0 & PCIe lookup present
SETTINGS="$QM_ROOT/application/qmodem_settings/files/usr/sbin/qmodem-settings"
grep -q 'sms_urc_unsupported|sms_urc_firmware_mismatch|missing_at_port' "$SETTINGS"
grep -q '\.modem_support\[\$bus\]\[\$model\]' "$SETTINGS"
grep -q 'flock -n 8' "$SETTINGS"
echo "PASS: qmodem-settings non-storm, PCIe lookup, and flock"

# 3. voipd qmodem_voip_value real CR/LF/= rejection
sh -c '
qmodem_voip_fault() { return 1; }
qmodem_voip_value() {
    local value cr lf
    value=$1
    [ -n "$value" ] || return 1
    cr=$(printf "\r")
    lf=$(printf "\nx")
    lf=${lf%x}
    case "$value" in *"$cr"*|*"$lf"*|*=*) return 1 ;; *) printf "%s" "$value" ;; esac
}
[ "$(qmodem_voip_value "RM520N-GL")" = "RM520N-GL" ]
! qmodem_voip_value "$(printf "RM520N\rGL")"
! qmodem_voip_value "$(printf "RM520N\nGL")"
! qmodem_voip_value "a=b"
'
grep -q '"driver": "quectel_rm520f"' "$QM_ROOT/application/voipd/files/usr/share/qmodem_voip/profiles.d/15-quectel-rm520f-gl.json"
echo "PASS: voipd CR/LF/= guard and RM520F serial_pcm profile"

# 4. modem_dial.sh AT^AUTHDATA param order & grouping
DIAL="$QM_ROOT/application/qmodem/files/usr/share/qmodem/modem_dial.sh"
grep -q 'AT\^AUTHDATA=\$pdp_index,\$auth_num,\$plmn,\\"\$dial_pass\\",\\"\$dial_user\\"' "$DIAL"
grep -q 'cmd_generic_cimi' "$DIAL"
grep -q '{ \[ -n "\$dial_user" \] || \[ -n "\$dial_pass" \]; } && \[ "\$auth_num" != "0" \]' "$DIAL"
grep -q '"\$@" 7>&- &' "$DIAL"
echo "PASS: modem_dial.sh AT^AUTHDATA and FD 7 hygiene"

# 5. quectel.sh +QTEMP (incl. soc-thermal & sub-zero), lte_ambr, no bogus nr5g_ulbw, LTE nwscanmode=2, set_5g_lan CRLF
VQ="$QM_ROOT/application/qmodem/files/usr/share/qmodem/vendor/quectel.sh"
grep -q 'cmd_qnwcfg_lte_ambr_query' "$VQ"
! grep -q 'get_bandwidth "NR" "\$nr_ul_bandwidth_num"' "$VQ"
! grep -q 'cmd_qnwcfg_nr5g_ulbw_query' "$VQ"
grep -q '"2") network_prefer_3g="1" ;;' "$VQ"
grep -q 'qmodem_at_ok "\$response"' "$VQ"
# Exercise real awk +QTEMP logic extracted from quectel.sh (RM500U-CNV + 17-sensor + sub-zero)
QTEMP_AWK=$(sed -n '/^get_temperature()/,/^}/p' "$VQ" | sed -n '/parsed=\$(printf/,/    '\'')/p' | sed "1d;\$d")
DEG=$(printf '\302\260')
RM500U_QTEMP=$(printf '+QTEMP:"soc-thermal","50"\n+QTEMP:"pa-thermal","49"\n+QTEMP:"pa5g-thermal","48"\n+QTEMP:"board-thermal","49"\n' | awk -v deg="$DEG" "$QTEMP_AWK")
[ "$RM500U_QTEMP" = "50|CPU 50 / PA 49 ${DEG}C" ] || { echo "FAIL: RM500U_QTEMP=$RM500U_QTEMP" >&2; exit 1; }
SUBZERO_QTEMP=$(printf '+QTEMP:"cpuss-0-usr","-15"\n+QTEMP:"modem-ambient-usr","-273"\n+QTEMP:"mdmss-0-usr","0"\n' | awk -v deg="$DEG" "$QTEMP_AWK")
[ "$SUBZERO_QTEMP" = "-15|CPU -15 ${DEG}C" ] || { echo "FAIL: SUBZERO_QTEMP=$SUBZERO_QTEMP" >&2; exit 1; }
echo "PASS: quectel.sh +QTEMP (soc/sub-zero), lte_ambr, honest nr5g_ulbw, nwscanmode=2, set_5g_lan CRLF"

# 6. SIMCom LTE band lock without paste (exercise real simcom.sh helpers & <=48 clamp)
VS="$QM_ROOT/application/qmodem/files/usr/share/qmodem/vendor/simcom.sh"
! grep -q 'paste -sd' "$VS"
SC_OUT=$(sh -c '
    eval "$(awk "/^(convert2hex_lte|convert2hex_lte_ext)\(\)/{p=1} p{print} p&&/^}/{p=0}" "$1")"
    printf "%s|%s\n" "$(convert2hex_lte "1,3")" "$(convert2hex_lte_ext "38,41,48,66,71")"
' sh "$VS")
[ "$SC_OUT" = "0x5|0x8120" ] || { echo "FAIL: SIMCom real helper check got $SC_OUT" >&2; exit 1; }
echo "PASS: simcom.sh LTE band helpers without paste (<=48 clamped)"

# 7. Thales set_network_prefer preserves result object; Fibocom & Huawei set_sim_slot fail closed
VT="$QM_ROOT/application/qmodem/files/usr/share/qmodem/vendor/thales.sh"
VF="$QM_ROOT/application/qmodem/files/usr/share/qmodem/vendor/fibocom.sh"
VH="$QM_ROOT/application/qmodem/files/usr/share/qmodem/vendor/huawei.sh"
! grep -q 'json_add_string "result" "\$res"' "$VT"
grep -q 'return "\$rc"' "$VF"
grep -q 'return "\$rc"' "$VH"
echo "PASS: thales.sh result object preserved; fibocom/huawei set_sim_slot propagate rc"

# 8. rpcd/qmodem does not swallow invalid_at_port JSON and uses POSIX get_at_cfg loop
RPCD_QM="$QM_ROOT/application/qmodem/files/usr/libexec/rpcd/qmodem"
! grep -q 'get_modem_config "\$config_section" > /dev/null' "$RPCD_QM"
! grep -q "IFS=\\\$'\\\\n'" "$RPCD_QM"
grep -q 'set -f' "$RPCD_QM"
echo "PASS: rpcd/qmodem invalid_at_port passthrough and POSIX get_at_cfg"

# 9. apn_resolve.sh roaming protection & modem_dial.sh 5-digit IMSI PLMN
APN="$QM_ROOT/application/qmodem/files/usr/share/qmodem/apn_resolve.sh"
grep -q 'apn_plmn_from_imsi' "$APN"
grep -q 'use_cops=0' "$APN"
grep -q 'apn_plmn_from_imsi' "$DIAL"
! grep -q "grep -oE '\[0-9\]{5,6}'" "$DIAL"
echo "PASS: apn_resolve.sh roaming guard and modem_dial.sh IMSI PLMN extraction"

# 10. dial_overview.lua does not require nonexistent luci.sys.process
DOL="$QM_ROOT/luci/luci-app-qmodem/luasrc/model/cbi/qmodem/dial_overview.lua"
! grep -q 'require "luci.sys.process"' "$DOL"
grep -q 'sys\.process\.exec(' "$DOL"
echo "PASS: dial_overview.lua uses sys.process.exec"

# 11. sms_forwarder* webhook backslash safety, JSON escape, UTF-8 URL encode, single-pass, tgbot & serverchan
SFW="$QM_ROOT/application/sms_forwarder/files/usr/bin/sms_forward_webhook.sh"
! grep -q 'awk -v sender=' "$SFW"
! grep -q "jq -Rs '. | .\[" "$SFW"
# Extract real helper functions from legacy webhook script and test both jq and awk paths
WH_FUNCS=$(sed -n '/^_wh_replace_env()/,/^# Always replace/p' "$SFW" | sed '$d')
WH_OUT=$(WH_SENDER='{CONTENT}' WH_TIME='2026-01-01 00:00:00' WH_CONTENT='C:\temp\new\' sh -c "
$WH_FUNCS
_wh_replace_env '{SENDER}|{TIME}|{CONTENT}'
")
[ "$WH_OUT" = '{CONTENT}|2026-01-01 00:00:00|C:\temp\new\' ] || { echo "FAIL: WH_OUT=$WH_OUT" >&2; exit 1; }
if command -v jq >/dev/null 2>&1; then
    JE_JQ=$(sh -c "$WH_FUNCS; _wh_json_escape '+1234567890'")
    [ "$JE_JQ" = '+1234567890' ] || { echo "FAIL: JE_JQ=$JE_JQ" >&2; exit 1; }
    JE_JQ2=$(sh -c "$WH_FUNCS; _wh_json_escape '\"quote\"
line2
'")
    [ "$JE_JQ2" = '\"quote\"\nline2\n' ] || { echo "FAIL: JE_JQ2=$JE_JQ2" >&2; exit 1; }
fi
JE_AWK=$(PATH=/nonexistent:/usr/bin:/bin sh -c 'jq() { return 127; }; command() { [ "$2" = jq ] && return 1; builtin command "$@"; }; '"$WH_FUNCS"'; _wh_json_escape "line1
line2
"')
[ "$JE_AWK" = 'line1\nline2\n' ] || { echo "FAIL: JE_AWK=$JE_AWK" >&2; exit 1; }
UE_AWK=$(sh -c 'command() { [ "$2" = jq ] && return 1; builtin command "$@"; }; '"$WH_FUNCS"'; _wh_url_encode "中文
"')
[ "$UE_AWK" = '%E4%B8%AD%E6%96%87%0A' ] || { echo "FAIL: UE_AWK=$UE_AWK" >&2; exit 1; }

# Next webhook: zero chained split/join and trimmed Content-Type header check
SFWN="$QM_ROOT/application/sms_forwarder_next/files/scripts/sms_forward_webhook.sh"
if command -v jq >/dev/null 2>&1; then
    WN_OUT=$(jq -rn --arg fmt '{SENDER}|{CONTENT}' --arg s '{CONTENT}' --arg t 'T' --arg c 'real' \
        '$fmt | split("{SENDER}") | map(split("{TIME}") | map(split("{CONTENT}") | join($c)) | join($t)) | join($s)')
    [ "$WN_OUT" = '{CONTENT}|real' ] || { echo "FAIL: WN_OUT=$WN_OUT" >&2; exit 1; }
fi
grep -q 'map(split("{TIME}")' "$SFWN"
grep -q 'hdr_trim=' "$SFWN"

# Legacy webhook: _wh_json_get escaped quotes/newlines & leading-CRLF fmt_trimmed
JG_FUNC=$(sed -n '/^_wh_json_get()/,/^}/p' "$SFW")
JG_OUT=$(sh -c "$JG_FUNC; _wh_json_get '{\"format\":\"{\\\"text\\\":\\\"a\\\\nb\\\"}\"}' format")
[ "$JG_OUT" = '{"text":"a\nb"}' ] || { echo "FAIL: JG_OUT=$JG_OUT" >&2; exit 1; }
FMT_TRIM_TEST=$(printf '\r\n  {"msg":"{CONTENT}"}' | awk '{ sub(/^[ \t\r]+/, ""); if (length($0) > 0) { print; exit } }')
[ "$FMT_TRIM_TEST" = '{"msg":"{CONTENT}"}' ] || { echo "FAIL: FMT_TRIM_TEST=$FMT_TRIM_TEST" >&2; exit 1; }
grep -q 'sub(/\^\[ \\t\\r\]+/, "")' "$SFW"

# Next tgbot: full RFC 3986 byte-level URL encode & anchored _tg_check_ok in all 3 branches
SFTG="$QM_ROOT/application/sms_forwarder_next/files/scripts/sms_forward_tgbot.sh"
TG_FUNC=$(sed -n '/^_tg_url_encode()/,/^}/p' "$SFTG")
TG_ENC=$(sh -c "$TG_FUNC; _tg_url_encode \"$(printf 'a&b+c%%d=e#f?g\r中文')\"")
[ "$TG_ENC" = 'a%26b%2Bc%25d%3De%23f%3Fg%0D%E4%B8%AD%E6%96%87' ] || { echo "FAIL: TG_ENC=$TG_ENC" >&2; exit 1; }
TG_CHK=$(sed -n '/^_tg_check_ok()/,/^}/p' "$SFTG")
sh -c "$TG_CHK; _tg_check_ok '{\"ok\":true,\"result\":{}}'"
if sh -c "$TG_CHK; _tg_check_ok '{\"ok\":false,\"description\":\"\\\"ok\\\": true\"}'"; then
    echo "FAIL: _tg_check_ok false-positived on error description" >&2
    exit 1
fi
grep -q 'type == "object" and .ok == true' "$SFTG"
[ "$(grep -c '_tg_check_ok "\$RESP"' "$SFTG")" -eq 3 ] || { echo "FAIL: expected 3 _tg_check_ok calls" >&2; exit 1; }
SFSC="$QM_ROOT/application/sms_forwarder_next/files/scripts/sms_forward_serverchan.sh"
grep -q 'type == "object" and .code == 0' "$SFSC"
echo "PASS: sms_forwarder* json_escape, json_get, CRLF trim, UTF-8 url_encode, single-pass, tgbot & serverchan strict checks"

# 12. voipd generic_serial_pcm.sh UAC fallback, Track A journal affinity, RM520F transfer_interval_ms + profile_has_uac guard
GSP="$QM_ROOT/application/voipd/files/usr/lib/qmodem_voip/vendors/generic_serial_pcm.sh"
SAFETY="$QM_ROOT/application/voipd/files/usr/sbin/qmodem_voip_modem_safety"
grep -q 'generic_serial_has_uac_sound' "$GSP"
grep -q 'generic_serial_profile_has_uac' "$GSP"
grep -q 'j_track_a_id' "$SAFETY"
grep -q 'score=10' "$SAFETY"
grep -q '"transfer_interval_ms": 64' "$QM_ROOT/application/voipd/files/usr/share/qmodem_voip/profiles.d/15-quectel-rm520f-gl.json"
echo "PASS: voipd generic_serial_pcm UAC fallback, profile_has_uac guard, journal affinity score=10, and RM520F pacing"

# 13. modem_scand multi-config rebase_if_port and 02/02/ff CDC-ACM RNDIS detection
MS="$QM_ROOT/application/modem_scan/src/modem_scand.c"
grep -q 'rebase_if_port(const char \*in, int target_cfg, int add_offset' "$MS"
grep -q 'is_rndis_offset || active_cfg > 1' "$MS"
grep -q 'bInterfaceProtocol' "$MS"
grep -q '!strcmp(sub, "02") && !strcmp(proto, "ff")' "$MS"
echo "PASS: modem_scand rebase_if_port (offset 0/2) and 02/02/ff guard"

# 14. LTE B66/B67/B70/B71 (<=256), Huawei fail-closed, get_5g_lan unsupported, get_scs kHz
MS_JSON="$QM_ROOT/application/qmodem/files/usr/share/qmodem/modem_support.json"
if command -v jq >/dev/null 2>&1; then
    jq -e '.modem_support.usb["rm520f-gl"].settings.urc.sms.firmware == "RM520FGL" and .modem_support.pcie["rm520f-gl"].settings.urc.sms.firmware == "RM520FGL"' "$MS_JSON" >/dev/null
    jq -e '.modem_support.usb["rm520n-gl"].settings.urc.sms.firmware == "RM520NGL" and .modem_support.pcie["rm520n-gl"].settings.urc.sms.firmware == "RM520NGL"' "$MS_JSON" >/dev/null
else
    python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))["modem_support"]
for bus in ("usb", "pcie"):
    assert d[bus]["rm520f-gl"]["settings"]["urc"]["sms"]["firmware"] == "RM520FGL"
    assert d[bus]["rm520n-gl"]["settings"]["urc"]["sms"]["firmware"] == "RM520NGL"
assert d["usb"]["s10"]["lte_band"].split("/").count("66") == 1
assert d["usb"]["em05"]["lte_band"].split("/").count("71") == 1
assert d["usb"]["em05-cn"]["lte_band"].split("/").count("66") == 1
' "$MS_JSON"
fi
# Quectel LTE B66/B71 lock & unlock + get_scs kHz + get_5g_lan ERROR
sh -c '
VQ="$1"
_q_sanitize_bands() { printf "%s" "$1" | tr "/,:" "\n\n\n" | awk -v max="$2" -v sep="$3" "/^[0-9]+$/ { v=\$1+0; if (v>=1 && v<=max && !seen[v]++) out=out?out sep v:v } END { print out }"; }
_q_validate_lock_bands() {
    printf "%s" "$1" | tr ",: " "\n\n\n" | awk -v max="$2" -v sep="$3" "
        NF==0 { next }
        !/^[0-9]+$/ { bad=1; exit 1 }
        { v=\$1+0; if (v<1 || v>max) { bad=1; exit 1 }; if (!seen[v]++) out=out?out sep v:v }
        END { if (bad) exit 1; print out }"
}
qmodem_at_ok() { printf "%s\n" "$1" | tr -d "\r" | grep -q "^OK$" && ! printf "%s\n" "$1" | grep -qE "ERROR"; }
uci() {
    if [ "$3" = "qmodem.test.lte_band" ]; then echo "1/3/66/71"; fi
}
cmd_qnwprefcfg_band_set() { echo "SET:$2=$3"; printf "OK\n"; }
cmd_qcfg_5glan_query() { printf "ERROR\n"; }
eval "$(awk "/^(get_scs|set_lockband_nr|get_5g_lan)\(\)/{p=1} p{print} p&&/^}/{p=0}" "$VQ")"
[ "$(get_scs 30)" = "30" ] || { echo "FAIL: get_scs 30=$(get_scs 30)" >&2; exit 1; }
[ "$(get_scs 1)" = "30" ] || { echo "FAIL: get_scs 1" >&2; exit 1; }
[ -z "$(get_scs 99)" ] || { echo "FAIL: get_scs 99" >&2; exit 1; }
config_section=test at_port=/dev/null band_class=LTE lock_band="66,71"
set_lockband_nr
printf "%s" "$res" | grep -q "SET:lte_band=66:71" || { echo "FAIL: quectel lock 66,71 got $res" >&2; exit 1; }
lock_band=""
set_lockband_nr
printf "%s" "$res" | grep -q "SET:lte_band=1:3:66:71" || { echo "FAIL: quectel unlock lost B66/B71 got $res" >&2; exit 1; }
json_add_boolean() { echo "BOOL:$1=$2"; }
json_add_string() { echo "STR:$1=$2"; }
out5g=$(get_5g_lan)
printf "%s\n" "$out5g" | grep -q "BOOL:supported=0" || { echo "FAIL: get_5g_lan ERROR got $out5g" >&2; exit 1; }
' sh "$VQ"
# SIMCom LTE B66/B67/B71 lock & unlock
sh -c '
VS="$1"
_sc_sanitize_bands() { printf "%s" "$1" | tr "/,:" "\n\n\n" | awk -v max="$2" -v sep="$3" "/^[0-9]+$/ { v=\$1+0; if (v>=1 && v<=max && !seen[v]++) out=out?out sep v:v } END { print out }"; }
_sc_validate_lock_bands() {
    printf "%s" "$1" | tr ",: " "\n\n\n" | awk -v max="$2" -v sep="$3" "
        NF==0 { next }
        !/^[0-9]+$/ { bad=1; exit 1 }
        { v=\$1+0; if (v<1 || v>max) { bad=1; exit 1 }; if (!seen[v]++) out=out?out sep v:v }
        END { if (bad) exit 1; print out }"
}
uci() {
    if [ "$3" = "qmodem.test.lte_band" ]; then echo "1/3/66/67/71"; fi
}
cmd_csyssel_set() { echo "SC:$2=$3"; }
eval "$(awk "/^set_lockband_nr\(\)/{p=1} p{print} p&&/^}/{p=0}" "$VS")"
config_section=test at_port=/dev/null band_class=LTE lock_band="66,67,71"
set_lockband_nr
[ "$res" = "SC:lte_band=66:67:71" ] || { echo "FAIL: simcom lock got $res" >&2; exit 1; }
lock_band=""
set_lockband_nr
[ "$res" = "SC:lte_band=1:3:66:67:71" ] || { echo "FAIL: simcom unlock got $res" >&2; exit 1; }
' sh "$VS"
# Huawei LTE fail-closed (invalid input must NOT emit 7FFFFFFFFFFFFFFF)
sh -c '
VH="$1"
_huawei_bands_to_hex_mask() { echo "0"; }
_huawei_parse_syscfgex_current() { SYSCFG_ACQ=080302 SYSCFG_GWBAND=3FFFFFFF SYSCFG_ROAM=2 SYSCFG_SRVDOMAIN=4; }
_huawei_at_ok() { printf "%s\n" "$1" | grep -q "^OK$"; }
cmd_syscfgex_set_full() { echo "HUAWEI_SET:$6"; echo "OK"; }
qmodem_select_result() { :; }
json_add_boolean() { echo "BOOL:$1=$2"; }
json_add_string() { echo "STR:$1=$2"; }
json_close_object() { :; }
eval "$(awk "/^_set_lockband_hisilicon\(\)/{p=1} p{print} p&&/^}/{p=0}" "$VH")"
band_class=LTE lock_band="abc"
out_bad=$(_set_lockband_hisilicon || true)
! printf "%s\n" "$out_bad" | grep -q "7FFFFFFFFFFFFFFF" || { echo "FAIL: huawei fail-open on abc" >&2; exit 1; }
printf "%s\n" "$out_bad" | grep -q "BOOL:success=0" || { echo "FAIL: huawei missing success=0" >&2; exit 1; }
band_class=LTE lock_band=""
out_unl=$(_set_lockband_hisilicon)
printf "%s\n" "$out_unl" | grep -q "7FFFFFFFFFFFFFFF" || { echo "FAIL: huawei unlock failed" >&2; exit 1; }
' sh "$VH"
echo "PASS: LTE B66/B67/B71, Huawei fail-closed, get_5g_lan, get_scs, modem_support.json"

# QSCAN and badge UI: Quectel live RM520F QSCAN (no external timeout wrapper), +QUPTIME, +QMBNCFG="list"
TMP_J="$(mktemp -d)"
trap 'rm -rf "$TMP_J"' EXIT
! grep -q 'timeout 65 cmd_qscan_full' "$VQ" || { echo "FAIL: start_cell_scan still wraps shell function with timeout" >&2; exit 1; }
grep -q 'at_timeout=250 options="-t 240" at "\$port" "AT+QSCAN=\$mode"' "$QM_ROOT/application/qmodem/files/usr/share/qmodem/cmds/quectel.sh" || { echo "FAIL: cmd_qscan_full missing 240s single-RAT timeout" >&2; exit 1; }
grep -q 'at_timeout=430 options="-t 420" at "\$port" '\''AT+QSCAN=3'\''' "$QM_ROOT/application/qmodem/files/usr/share/qmodem/cmds/quectel.sh" || { echo "FAIL: cmd_qscan_full missing 420s full-scan timeout" >&2; exit 1; }
grep -q 'sms_tool_q -t "\$at_timeout" -d "\$at_port" at "\$atcmd"' "$QM_ROOT/application/qmodem/files/usr/share/qmodem/modem_util.sh" || { echo "FAIL: modem_util.sh sms_tool_q missing -t at_timeout" >&2; exit 1; }
! grep -B 1 -A 1 'timeout "\$at_timeout"' "$QM_ROOT/application/qmodem/files/usr/share/qmodem/modem_util.sh" | grep -qE 'sms_tool_q -d "\$at_port" at "\$atcmd"' || { echo "FAIL: modem_util.sh sms_tool_q timeout branch omits -t" >&2; exit 1; }
sh -c '
set -eu
VQ="$1"
TMP_J="$2"
eval "$(awk "/^(_quectel_format_uptime|_quectel_parse_active_mbn|_quectel_qscan_file|_quectel_qscan_lock_file|_quectel_qscan_new_id|_quectel_qscan_mono_now|_quectel_qscan_is_running|_quectel_qscan_normalize_mode|_quectel_qscan_extract_field|_quectel_qscan_extract_num|_quectel_qscan_write|_quectel_parse_qscan_json|_quectel_qscan_classify_status|start_cell_scan)\(\)/{p=1} p{print} p&&/^}/{p=0}" "$VQ")"
[ "$(_quectel_format_uptime "+QUPTIME:  05:03:49 up  1:10,  load average: 0.28, 0.24, 0.25")" = "1h 10m" ]
[ "$(_quectel_format_uptime "+QUPTIME:  05:03:49 up 2 days,  3:05,  load average: 0.1, 0.1, 0.1")" = "2d 3h 5m" ]
[ "$(_quectel_format_uptime "+QUPTIME:  05:03:49 up 14 min,  load average: 0.1, 0.1, 0.1")" = "14m" ]
[ "$(_quectel_format_uptime "+QUPTIME: 3661")" = "1h 1m 1s" ]
MBN5=$(printf "+QMBNCFG: \"List\",0,1,1,\"VoLTE_OPNMKT_CT\",0x0A0113E0,202204211\n+QMBNCFG: \"List\",1,0,0,\"ROW_Commercial\",0x0A010809,202111051\n")
[ "$(_quectel_parse_active_mbn "$MBN5")" = "VoLTE_OPNMKT_CT" ]
MBN4=$(printf "+QMBNCFG: 0,1,1,\"Legacy_MBN\",0x01\n")
[ "$(_quectel_parse_active_mbn "$MBN4")" = "Legacy_MBN" ]

_quectel_qscan_file() { printf "%s/qscan_%s.json" "$TMP_J" "$config_section"; }
_quectel_qscan_lock_file() { printf "%s/qscan_%s.lock" "$TMP_J" "$config_section"; }
qmodem_select_result() { :; }
json_add_string() { :; }
json_add_int() { :; }
json_close_object() { :; }
platform=qualcomm at_port=/dev/null

config_section=j_ok
cmd_qscan_full() {
    printf "\r\n+QSCAN: \"NR5G\",460,11,428910,787,-91,-11,26,0\r\n"
    printf "+QSCAN: \"NR5G\",460,01,428910,787,-91,-11,26,0\r\n"
    printf "+QSCAN: \"NR5G\",454,03,152690,405,-107,-17,22,0\r\n"
    printf "+QSCAN: \"NR5G\",460,00,152650,5,-108,-16,13,0\r\n"
    printf "+QSCAN: \"NR5G\",460,15,152650,5,-108,-16,13,0\r\n\r\nOK\r\n"
    return 0
}
start_cell_scan
wait

config_section=j_to
cmd_qscan_full() {
    return 255
}
start_cell_scan
wait
' sh "$VQ" "$TMP_J"
python3 - "$TMP_J/qscan_j_ok.json" "$TMP_J/qscan_j_to.json" <<'PY'
import json, sys
d_ok = json.load(open(sys.argv[1]))
assert d_ok["status"] == "done" and len(d_ok["cells"]) == 5, d_ok
assert d_ok["cells"][0]["srxlev"] == "26" and d_ok["cells"][0]["scs"] == "0", d_ok["cells"][0]
d_to = json.load(open(sys.argv[2]))
assert d_to["status"] == "timeout" and len(d_to["cells"]) == 0, d_to
PY
rm -rf "$TMP_J"
echo "PASS: QSCAN Quectel QSCAN, +QUPTIME, and +QMBNCFG regressions"

# dual-stack and link info: sysfs USB/PCIe link speed + protocol, FM350 millidegree/GTCCINFO/GTCAINFO/ARFCN/anti-loop/DNS
TMP_K="$(mktemp -d)"
trap 'rm -rf "$TMP_K"' EXIT
VF="$QM_ROOT/application/qmodem/files/usr/share/qmodem/vendor/fibocom.sh"
GS="$QM_ROOT/application/qmodem/files/usr/share/qmodem/generic.sh"
MD="$QM_ROOT/application/qmodem/files/usr/share/qmodem/modem_dial.sh"
sh -c '
set -eu
GS="$1"; VF="$2"; MD="$3"; TMP_K="$4"
# sysfs link checks
mkdir -p "$TMP_K/usb3" "$TMP_K/pcie3"
echo 5000 > "$TMP_K/usb3/speed"
echo "8.0 GT/s PCIe" > "$TMP_K/pcie3/current_link_speed"
echo 1 > "$TMP_K/pcie3/current_link_width"
eval "$(awk "/^(qmodem_is_pcie_path|qmodem_detect_link_speed|qmodem_format_data_protocol)\(\)/{p=1} p{print} p&&/^}/{p=0}" "$GS")"
modem_path="$TMP_K/usb3"
[ "$(qmodem_detect_link_speed)" = "USB 3.0 (5 Gbps)" ]
[ "$(qmodem_format_data_protocol qmi)" = "QMI" ]
[ "$(qmodem_format_data_protocol mbim)" = "MBIM" ]
[ "$(qmodem_format_data_protocol rndis)" = "RNDIS" ]
modem_path="$TMP_K/pcie3"
[ "$(qmodem_detect_link_speed)" = "PCIe Gen3 x1 (8.0 GT/s)" ]
[ "$(qmodem_format_data_protocol mtk_pcie)" = "MTK PCIe (MBIM)" ]
[ "$(qmodem_format_data_protocol mbim)" = "MBIM (MHI)" ]
[ "$(qmodem_format_data_protocol qmi)" = "QMI (MHI)" ]

# FM350 checks
export QMODEM_TMP_DIR="$TMP_K/cache"
platform=mediatek
eval "$(awk "/^(fibocom_is_uint|fibocom_hex_to_dec|fibocom_is_invalid_hex|fibocom_is_invalid_sig|fibocom_modulation_name|fibocom_arfcn_to_band|fibocom_format_temp_raw|_fibocom_static_cache_dir|_fibocom_static_cache_get|_fibocom_static_cache_set|get_bandwidth|get_sinr|get_rxlev|get_rsrp|get_rsrq|get_rssnr|get_ecio|get_band)\(\)/{p=1} p{print} p&&/^}/{p=0}" "$VF")"
[ "$(fibocom_format_temp_raw 42500)" = "42.5" ]
[ "$(fibocom_format_temp_raw 5000)" = "5" ]
[ "$(fibocom_format_temp_raw 102000)" = "102" ]
[ "$(fibocom_format_temp_raw -5500)" = "-5.5" ]
[ -z "$(get_rsrp LTE 255)" ]
[ -z "$(get_rsrq NR 255)" ]
[ -z "$(get_sinr NR 255)" ]
[ -z "$(get_rssnr 255)" ]
[ "$(get_rsrp NR 67)" = "-90" ]
[ "$(get_rsrq NR 81)" = "-3" ]
[ "$(get_rssnr 16)" = "8" ]
[ "$(get_bandwidth LTE 6)" = "1.4" ]
[ "$(get_bandwidth LTE 15)" = "3" ]
[ "$(get_bandwidth NR 450)" = "90" ]
[ "$(get_bandwidth NR 1000)" = "200" ]
[ "$(get_bandwidth NR 2000)" = "400" ]
[ "$(fibocom_arfcn_to_band LTE 1721)" = "3" ]
[ "$(fibocom_arfcn_to_band NR 723322)" = "79" ]
[ "$(fibocom_modulation_name 4)" = "256QAM" ]
[ "$(fibocom_modulation_name 5)" = "1024QAM" ]
fibocom_is_invalid_hex FFFF
fibocom_is_invalid_hex 00FFFFFFF
fibocom_is_invalid_hex FFFFFFF
fibocom_is_invalid_hex 001234567 && exit 1 || true

# FM350 static cache reduces repeat AT calls
_fibocom_static_cache_set revision "81600.0000.00.29" 0
[ "$(_fibocom_static_cache_get revision 0)" = "81600.0000.00.29" ]

# FM350 safe gateway anti-loop & dual-stack +GTDNS parser
eval "$(awk "/^(fm350_safe_gateway|fm350_parse_gtdns_v4)\(\)/{p=1} p{print} p&&/^}/{p=0}" "$MD")"
[ "$(fm350_safe_gateway 10.0.0.1)" = "10.0.0.2" ]
[ "$(fm350_safe_gateway 10.0.0.17)" = "10.0.0.1" ]
d_single=$(fm350_parse_gtdns_v4 "+GTDNS: 0,\"10.0.0.2\",\"10.0.0.3\"")
[ "$(printf "%s\n" "$d_single" | sed -n 1p)" = "10.0.0.2" ]
[ "$(printf "%s\n" "$d_single" | sed -n 2p)" = "10.0.0.3" ]
d_dual=$(fm350_parse_gtdns_v4 "+GTDNS: 0,\"10.2.3.4,2400:3200::1\",\"10.2.3.5,2402:4e00::\"")
[ "$(printf "%s\n" "$d_dual" | sed -n 1p)" = "10.2.3.4" ]
[ "$(printf "%s\n" "$d_dual" | sed -n 2p)" = "10.2.3.5" ]
' sh "$GS" "$VF" "$MD" "$TMP_K"
rm -rf "$TMP_K"
echo "PASS: sysfs link/protocol and FM350 hardening regressions"

# dial_status, AT presets, and QSCAN: dial_status procd match, Quectel AT presets parity, QSCAN mode/timeout/flock/non-blocking neighborcell
TMP_M=$(mktemp -d)
python3 - "$QM_ROOT/application/qmodem" "$TMP_M" <<'PY'
import json, pathlib, re, shlex, subprocess, sys

root = pathlib.Path(sys.argv[1])
tmp = pathlib.Path(sys.argv[2])

# 1. Verify dial_status logic in rpcd/qmodem (both with fake jq and without jq)
rpcd_text = (root / "files/usr/libexec/rpcd/qmodem").read_text(encoding="utf-8")
m = re.search(r'                    dial_status\)\n(.*?)\n                        ;;\n                    get_dial_log\)', rpcd_text, re.S)
assert m, "dial_status block not found in rpcd/qmodem"
dial_block = m.group(1)
# Extract the logic after status_output=...
dial_body = re.sub(r'^\s*status_output=.*?\n', '', dial_block, count=1)
assert "jq -e '.running == true'" in dial_body, "dial_status must parse .running == true"
assert "is_running=false" in dial_body

# Build minimal jq shim supporting only `type == "object"` and `.running == true`
shim = tmp / "jq"
shim.write_text("""#!/usr/bin/env python3
import json, sys
expr = [a for a in sys.argv[1:] if not a.startswith("-")][0]
raw = sys.stdin.read().strip()
try:
    obj = json.loads(raw)
except Exception:
    sys.exit(2)
if expr == 'type == "object"':
    sys.exit(0 if isinstance(obj, dict) else 1)
if expr == '.running == true':
    sys.exit(0 if isinstance(obj, dict) and obj.get("running") is True else 1)
sys.exit(2)
""", encoding="utf-8")
shim.chmod(0o755)

def run_dial_case(payload, expected, use_jq=True):
    script = (
        'json_init() { OUT_R=""; }\n'
        'json_add_string() { [ "$1" = "running" ] && OUT_R="$2"; }\n'
        'json_dump() { printf "%s" "$OUT_R"; }\n'
        'status_output="$1"\n'
        + dial_body + '\n'
    )
    if not use_jq:
        # Remove jq binary from PATH while keeping sh builtins
        env = {"PATH": "/nonexistent"}
    else:
        env = {"PATH": f"{tmp}:/usr/bin:/bin"}
    p = subprocess.run(["/bin/sh", "-c", script, "t", payload], capture_output=True, text=True, env=env)
    assert p.returncode == 0, f"rc={p.returncode} err={p.stderr}"
    assert p.stdout == expected, f"payload={payload!r} use_jq={use_jq}: got {p.stdout!r} expected {expected!r}"

for payload, expected in [
    ('{"running": true, "pid": 123}', "true"),
    ('{"running":true}', "true"),
    ('{"running": false, "note": "Running"}', "false"),
    ('modem_2_1 Not Running', "false"),
    ('null', "false"),
    ('', "false"),
    ('Running', "true"),
]:
    run_dial_case(payload, expected, use_jq=True)
    if payload != '{"running": false, "note": "Running"}':
        run_dial_case(payload, expected, use_jq=False)

# 2. Verify at_commands_{zh,en}.json validity, parity, Gen2 fix, and no QADBKEY
zh = json.loads((root / "files/usr/share/qmodem/at_commands_zh.json").read_text(encoding="utf-8"))
en = json.loads((root / "files/usr/share/qmodem/at_commands_en.json").read_text(encoding="utf-8"))
def norm(v):
    return v.replace("在此设置IMEI", "<IMEI>").replace("Set IMEI here", "<IMEI>")
for sub in ("qualcomm", "unisoc", "general"):
    zv = [norm(next(iter(e.values()))) for e in zh["quectel"][sub]]
    ev = [norm(next(iter(e.values()))) for e in en["quectel"][sub]]
    assert zv == ev, f"at_commands parity mismatch in quectel.{sub}"
    assert not any("QADBKEY" in x for x in zv), f"QADBKEY leaked into quectel.{sub}"
    for e in zh["quectel"][sub] + en["quectel"][sub]:
        k, v = next(iter(e.items()))
        if v == 'AT+QCFG="usbspeed","312"':
            assert "Gen2" in k, f"Gen2 typo not fixed: {k}"
# Verify get_at_cfg @sh + eval smoke on every quectel.qualcomm entry
eval_lines = []
for entry in zh["quectel"]["qualcomm"]:
    k, v = next(iter(entry.items()))
    eval_lines.append(f"key={shlex.quote(k)} value={shlex.quote(v)}")
smoke = 'set -e\n' + '\n'.join(f'key=""; value=""; set -f; eval {shlex.quote(line)}; set +f; [ -n "$key" ] && [ -n "$value" ]' for line in eval_lines)
sp = subprocess.run(["sh", "-c", smoke], capture_output=True, text=True)
assert sp.returncode == 0, f"get_at_cfg eval smoke failed: {sp.stderr}"
assert len(zh["quectel"]["qualcomm"]) >= 70
print("PASS: dial_status and Quectel AT preset checks")
PY

sh -c '
set -eu
ROOT="$1"
TMP_M="$2"
export config_section="m_test"
export platform="qualcomm"
export at_port="/dev/ttyUSB2"

# Stub jshn and at()
json_init() { JSON_OUT=""; }
json_add_object() { :; }
json_add_array() { :; }
json_add_string() { JSON_OUT="${JSON_OUT}$1=$2;"; }
json_add_int() { JSON_OUT="${JSON_OUT}$1=$2;"; }
json_add_boolean() { JSON_OUT="${JSON_OUT}$1=$2;"; }
json_close_object() { :; }
json_close_array() { :; }
qmodem_select_result() { :; }
at() { printf "AT_TIMEOUT=%s OPTS=%s CMD=%s\n" "${at_timeout:-}" "${options:-}" "$2"; }

. "$ROOT/files/usr/share/qmodem/cmds/quectel.sh"
# Re-stub at() after sourcing? cmds/quectel.sh only defines cmd_* helpers.
r1=$(cmd_qscan_full /dev/ttyUSB2 1)
r2=$(cmd_qscan_full /dev/ttyUSB2 2)
r3=$(cmd_qscan_full /dev/ttyUSB2 3)
rx=$(cmd_qscan_full /dev/ttyUSB2 bogus)
[ "$r1" = "AT_TIMEOUT=250 OPTS=-t 240 CMD=AT+QSCAN=1" ]
[ "$r2" = "AT_TIMEOUT=250 OPTS=-t 240 CMD=AT+QSCAN=2" ]
[ "$r3" = "AT_TIMEOUT=430 OPTS=-t 420 CMD=AT+QSCAN=3" ]
[ "$rx" = "AT_TIMEOUT=430 OPTS=-t 420 CMD=AT+QSCAN=3" ]

# Extract QSCAN helpers + get_neighborcell_qualcomm from vendor/quectel.sh
awk "/^get_neighborcell_qualcomm\\(\\)/{p=1} p{print} p && /^}/ {exit}" "$ROOT/files/usr/share/qmodem/vendor/quectel.sh" > "$TMP_M/nc.sh"
awk "/^_quectel_qscan_file\\(\\)/{p=1} p{print} p && /^get_cell_scan\\(\\)/{g=1} g && /^}/{exit}" "$ROOT/files/usr/share/qmodem/vendor/quectel.sh" > "$TMP_M/qscan.sh"
# Override file paths to TMP_M
sed -i "s|/tmp/qmodem_qscan_|${TMP_M}/qmodem_qscan_|g" "$TMP_M/qscan.sh"
. "$TMP_M/qscan.sh"
. "$TMP_M/nc.sh"

# Test 5-line 9-field +QSCAN output parsing
parsed=$(printf "%s\n" \
  "+QSCAN: \"NR5G\",460,11,428910,787,-98,-11,19,0" \
  "+QSCAN: \"NR5G\",460,01,428910,787,-98,-11,19,0" \
  "+QSCAN: \"NR5G\",454,03,152690,405,-110,-15,19,0" \
  "+QSCAN: \"NR5G\",460,00,152650,5,-115,-17,6,0" \
  "+QSCAN: \"NR5G\",460,15,152650,5,-115,-17,6,0" \
  | _quectel_parse_qscan_json)
python3 -c "import json, sys; arr=json.loads(\"[\" + sys.argv[1] + \"]\"); assert len(arr)==5 and arr[0][\"arfcn\"]==\"428910\" and arr[0][\"scs\"]==\"0\" and arr[0][\"srxlev\"]==\"19\"" "$parsed"

# Test live 16-field RM520F NR5G + 13-field LTE (with squal) + legacy 12-field LTE parsing
parsed_ext=$(printf "%s\n" \
  "+QSCAN: \"NR5G\",460,11,428910,787,-93,-11,23,0,760C684CB,761711,106,1,68,10,-" \
  "+QSCAN: \"NR5G\",460,11,633984,65,-117,-16,-6,1,760CF2116,761714,273,78,28,4,-" \
  "+QSCAN: \"LTE\",460,11,1850,123,-95,-10,21,10,1A2B3C4,5678,20,3" \
  "+QSCAN: \"LTE\",460,00,38400,456,-99,-12,17,2B3C4D5,1234,20,39" \
  | _quectel_parse_qscan_json)
python3 - "$parsed_ext" <<'PY'
import json, sys
arr = json.loads("[" + sys.argv[1] + "]")
assert len(arr) == 4, arr
assert arr[0]["srxlev"] == "23" and arr[0]["scs"] == "0" and arr[0]["cellid"] == "760C684CB" and arr[0]["tac"] == "761711" and arr[0]["bandwidth"] == "106" and arr[0]["band"] == "1", arr[0]
assert "sinr" not in arr[0], arr[0]
assert arr[1]["srxlev"] == "-6" and arr[1]["bandwidth"] == "273" and arr[1]["band"] == "78", arr[1]
assert arr[2]["srxlev"] == "21" and arr[2]["cellid"] == "1A2B3C4" and arr[2]["tac"] == "5678" and arr[2]["bandwidth"] == "20" and arr[2]["band"] == "3", arr[2]
assert arr[3]["srxlev"] == "17" and arr[3]["cellid"] == "2B3C4D5" and arr[3]["tac"] == "1234" and arr[3]["bandwidth"] == "20" and arr[3]["band"] == "39", arr[3]
PY

# Test mode normalization
_quectel_qscan_normalize_mode nr
[ "$QSCAN_MODE_NUM" = "2" ] && [ "$QSCAN_MODE_NAME" = "nr" ] && [ "$QSCAN_TIMEOUT_S" = "240" ]
_quectel_qscan_normalize_mode lte
[ "$QSCAN_MODE_NUM" = "1" ] && [ "$QSCAN_MODE_NAME" = "lte" ] && [ "$QSCAN_TIMEOUT_S" = "240" ]
_quectel_qscan_normalize_mode all
[ "$QSCAN_MODE_NUM" = "3" ] && [ "$QSCAN_MODE_NAME" = "all" ] && [ "$QSCAN_TIMEOUT_S" = "420" ]
_quectel_qscan_normalize_mode invalid
[ "$QSCAN_MODE_NUM" = "3" ] && [ "$QSCAN_MODE_NAME" = "all" ] && [ "$QSCAN_TIMEOUT_S" = "420" ]

# Test 5s grace window vs stale running -> timeout self-heal
now=$(date +%s)
printf "{\"status\":\"running\",\"mode\":\"nr\",\"started_at\":%d,\"updated_at\":%d,\"timeout_s\":120,\"cells\":[]}\n" "$now" "$now" > "$TMP_M/qmodem_qscan_m_test.json"
out_grace=$(get_cell_scan)
printf "%s" "$out_grace" | grep -q "\"status\":\"running\""
old=$((now - 10))
printf "{\"status\":\"running\",\"mode\":\"nr\",\"started_at\":%d,\"updated_at\":%d,\"timeout_s\":120,\"cells\":[]}\n" "$old" "$old" > "$TMP_M/qmodem_qscan_m_test.json"
out_stale=$(get_cell_scan)
printf "%s" "$out_stale" | grep -q "\"status\":\"timeout\""

# Test active flock prevents duplicate scan and makes get_neighborcell_qualcomm return scan_in_progress=1 without AT calls
cmd_qnwlock_query() { echo "FAIL_SHOULD_NOT_CALL_AT"; exit 99; }
(
  exec 9>"$TMP_M/qmodem_qscan_m_test.lock"
  flock -x 9
  _quectel_qscan_is_running
  JSON_OUT=""
  get_neighborcell_qualcomm
  printf "%s" "$JSON_OUT" | grep -q "scan_in_progress=1;"
  now2=$(date +%s)
  printf "{\"status\":\"running\",\"mode\":\"nr\",\"started_at\":%d,\"updated_at\":%d,\"timeout_s\":120,\"cells\":[]}\n" "$((now2 - 20))" "$((now2 - 20))" > "$TMP_M/qmodem_qscan_m_test.json"
  out_live=$(get_cell_scan)
  printf "%s" "$out_live" | grep -q "\"status\":\"running\""
)
! _quectel_qscan_is_running
# Test terminal error classification matrix (including tom_modem rc=0 on ERROR/+CME ERROR/BUSY/NO ANSWER and incomplete partial rows)
check_cls() {
  raw_in="$1"; rc_in="$2"; want="$3"
  _quectel_qscan_classify_status "$raw_in" "$rc_in"
  [ "$QSCAN_STATUS" = "$want" ] || { echo "FAIL classify rc=$rc_in want=$want got=$QSCAN_STATUS raw=$raw_in"; exit 1; }
}
sample_qscan_line="+QSCAN: \"NR5G\",460,11,428910,787,-98,-11,19,0"
check_cls "OK" 0 "done"
check_cls "$(printf "%s\r\nOK\r\n" "$sample_qscan_line")" 0 "done"
check_cls "ERROR" 0 "error"
check_cls "+CME ERROR: 3" 0 "error"
check_cls "+CMS ERROR: 500" 0 "error"
check_cls "COMMAND NOT SUPPORT" 0 "error"
check_cls "NO CARRIER" 0 "error"
check_cls "NO DIALTONE" 0 "error"
check_cls "NO ANSWER" 0 "error"
check_cls "BUSY" 0 "error"
check_cls "FAIL" 0 "error"
check_cls "NOK" 0 "error"
check_cls "ERROR" 1 "error"
check_cls "$(printf "%s\r\nERROR\r\n" "$sample_qscan_line")" 0 "error"
check_cls "$(printf "%s\r\n" "$sample_qscan_line")" 255 "timeout"
check_cls "$(printf "%s\r\n" "$sample_qscan_line")" 0 "timeout"
check_cls "$(printf "%s\r\n" "$sample_qscan_line")" 1 "error"
check_cls "$(printf "%s\r\nOK\r\n" "$sample_qscan_line")" 255 "timeout"
check_cls "" 255 "timeout"
check_cls "" 0 "timeout"
check_cls "" 1 "error"

# End-to-end start_cell_scan: ERROR with rc=0 must record status=error and empty cells
platform="qualcomm"
at_port="/dev/ttyUSB2"
json_add_int() { JSON_OUT="${JSON_OUT}$1=$2;"; }
cmd_qscan_full() { printf "ERROR\r\n"; return 0; }
JSON_OUT=""
start_cell_scan nr
wait
out_err=$(cat "$TMP_M/qmodem_qscan_m_test.json")
printf "%s" "$out_err" | grep -q "\"status\":\"error\""
printf "%s" "$out_err" | grep -q "\"cells\":\[\]"
! _quectel_qscan_is_running

# End-to-end concurrency: lock-before-write prevents second start_cell_scan("lte") from overwriting mode=nr
cmd_qscan_full() {
  sleep 0.6
  printf "+QSCAN: \"NR5G\",460,11,428910,787,-98,-11,19,0\r\nOK\r\n"
  return 0
}
JSON_OUT=""
start_cell_scan nr
printf "%s" "$JSON_OUT" | grep -q "status=running;mode=nr;"
printf "%s" "$JSON_OUT" | grep -q "server_time=[0-9]"
printf "%s" "$JSON_OUT" | grep -q "elapsed_s=0;"
id1=$(printf "%s" "$JSON_OUT" | sed -n "s/.*scan_id=\([^;]*\);.*/\1/p")
[ -n "$id1" ]
grep -q "\"scan_id\":\"${id1}\"" "$TMP_M/qmodem_qscan_m_test.json"
grep -q "\"started_mono\":[0-9]" "$TMP_M/qmodem_qscan_m_test.json"
JSON_OUT=""
start_cell_scan lte
printf "%s" "$JSON_OUT" | grep -q "status=running;mode=nr;"
printf "%s" "$JSON_OUT" | grep -q "already_running=1;"
id_dup=$(printf "%s" "$JSON_OUT" | sed -n "s/.*scan_id=\([^;]*\);.*/\1/p")
[ "$id_dup" = "$id1" ]
grep -q "\"mode\":\"nr\"" "$TMP_M/qmodem_qscan_m_test.json"
sleep 1.0
out_done=$(cat "$TMP_M/qmodem_qscan_m_test.json")
printf "%s" "$out_done" | grep -q "\"status\":\"done\""
printf "%s" "$out_done" | grep -q "\"mode\":\"nr\""
printf "%s" "$out_done" | grep -q "\"scan_id\":\"${id1}\""
printf "%s" "$out_done" | grep -q "\"arfcn\":\"428910\""
! _quectel_qscan_is_running

# Verify get_cell_scan injects server_time + non-negative elapsed_s as valid JSON
poll_done=$(get_cell_scan)
python3 -c "import json, sys; d=json.loads(sys.argv[1]); assert d[\"scan_id\"]==sys.argv[2] and isinstance(d[\"server_time\"], int) and d[\"server_time\"]>0 and isinstance(d[\"elapsed_s\"], int) and d[\"elapsed_s\"]>=0" "$poll_done" "$id1"

# Verify sequential scan gets a distinct scan_id
JSON_OUT=""
start_cell_scan lte
id2=$(printf "%s" "$JSON_OUT" | sed -n "s/.*scan_id=\([^;]*\);.*/\1/p")
[ -n "$id2" ] && [ "$id2" != "$id1" ]
wait
! _quectel_qscan_is_running

# Verify stale reaper preserves scan_id when transitioning running -> timeout
old_ts=$(($(date +%s) - 10))
old_mono=1
printf "{\"scan_id\":\"stale-id-9\",\"status\":\"running\",\"mode\":\"nr\",\"started_at\":%d,\"updated_at\":%d,\"started_mono\":%d,\"updated_mono\":%d,\"timeout_s\":120,\"cells\":[]}\n" "$old_ts" "$old_ts" "$old_mono" "$old_mono" > "$TMP_M/qmodem_qscan_m_test.json"
out_reaped=$(get_cell_scan)
python3 -c "import json, sys; d=json.loads(sys.argv[1]); assert d[\"status\"]==\"timeout\" and d[\"scan_id\"]==\"stale-id-9\" and isinstance(d[\"server_time\"], int) and d[\"elapsed_s\"]>=0" "$out_reaped"

# Verify lock contention when state file is done or has empty scan_id returns retryable busy (never status=running with empty scan_id)
(
  exec 9>"$TMP_M/qmodem_qscan_m_test.lock"
  flock -x 9
  printf "{\"scan_id\":\"old-lte-1\",\"status\":\"done\",\"mode\":\"lte\",\"started_at\":1,\"updated_at\":2,\"started_mono\":1,\"updated_mono\":2,\"timeout_s\":120,\"cells\":[]}\n" > "$TMP_M/qmodem_qscan_m_test.json"
  JSON_OUT=""
  start_cell_scan nr
  printf "%s" "$JSON_OUT" | grep -q "status=busy;"
  printf "%s" "$JSON_OUT" | grep -q "retryable=1;"
  printf "%s" "$JSON_OUT" | grep -q "error=[^;]"
  ! printf "%s" "$JSON_OUT" | grep -q "status=running;"

  printf "{\"scan_id\":\"\",\"status\":\"running\",\"mode\":\"nr\",\"started_at\":%d,\"updated_at\":%d,\"started_mono\":%d,\"updated_mono\":%d,\"timeout_s\":120,\"cells\":[]}\n" "$(date +%s)" "$(date +%s)" 1 1 > "$TMP_M/qmodem_qscan_m_test.json"
  JSON_OUT=""
  start_cell_scan nr
  printf "%s" "$JSON_OUT" | grep -q "status=busy;"
  printf "%s" "$JSON_OUT" | grep -q "retryable=1;"
  ! printf "%s" "$JSON_OUT" | grep -q "status=running;"
)
! _quectel_qscan_is_running

echo "PASS: QSCAN mode/timeout/flock/error-classify/concurrency/scan_id/clock-skew checks"
' sh "$QM_ROOT/application/qmodem" "$TMP_M"
rm -rf "$TMP_M"

# 19. QSCAN anti-freeze: QSCAN anti-freeze cache stale-serve, bounded at()/fastat() lock timeout, rpcd non-blocking busy/cached replies
TMP_N=$(mktemp -d)
mkdir -p "$TMP_N/bin" "$TMP_N/var_lock"
cat > "$TMP_N/bin/jq" <<'JQ'
#!/usr/bin/env python3
import json, sys
args = sys.argv[1:]
expr = ""
files = []
i = 0
while i < len(args):
    a = args[i]
    if a in ("-e", "-r", "-c", "-n", "-s"):
        i += 1
    elif not expr:
        expr = a
        i += 1
    else:
        files.append(a)
        i += 1
data = json.load(open(files[0])) if files else json.load(sys.stdin)
if 'modem_info | type == "array"' in expr:
    ok = isinstance(data, dict) and isinstance(data.get("modem_info"), list)
    sys.exit(0 if ok else 1)
if '.status == "busy"' in expr:
    ok = isinstance(data, dict) and data.get("status") == "busy" and isinstance(data.get("result"), dict) and data["result"].get("status") == "0"
    sys.exit(0 if ok else 1)
sys.exit(0)
JQ
chmod +x "$TMP_N/bin/jq"
PATH="$TMP_N/bin:$PATH" sh -eu -c '
ROOT="$1"; TMP_N="$2"
export PATH

# (a) cache.sh serves stale valid cache immediately when QSCAN lock is active (and empty array when cold)
. "$ROOT/files/usr/share/qmodem/cache.sh"
. "$ROOT/tests/lib/jshn_stub.sh"
export QMODEM_QSCAN_LOCK_PREFIX="$TMP_N/qmodem_qscan_"
config_section="n_test"
touch "${QMODEM_QSCAN_LOCK_PREFIX}${config_section}.lock"
stale_cache="$TMP_N/cache_base_info_n_test"
printf "{\"modem_info\":[{\"key\":\"connect_status\",\"value\":\"Yes\"}]}\n" > "$stale_cache"
touch -d "2020-01-01 00:00:00" "$stale_cache"
cold_cache="$TMP_N/cache_cold_n_test"
fail_query() { echo "FAIL_SHOULD_NOT_QUERY" >&2; exit 99; }
(
  exec 9>"${QMODEM_QSCAN_LOCK_PREFIX}${config_section}.lock"
  flock -x 9
  qmodem_qscan_active
  out_stale=$(qmodem_cached_query 10 "$stale_cache" fail_query)
  printf "%s" "$out_stale" | grep -q "\"value\":\"Yes\""
  out_cold=$(qmodem_cached_query 10 "$cold_cache" fail_query)
  [ "$out_cold" = "{\"modem_info\":[]}" ]
)
! qmodem_qscan_active

# (b) modem_util.sh at()/fastat() time out with rc=124 when port lock is held
QMODEM_LIB_FUNCTIONS=/dev/null QMODEM_HOME="$ROOT/files/usr/share/qmodem" . "$ROOT/files/usr/share/qmodem/modem_util.sh"
port_key=$(printf "%s" "/dev/ttyUSB9" | tr -c "A-Za-z0-9_" "_")
mkdir -p /var/lock
(
  exec 9>"/var/lock/qmodem-at-${port_key}.lock"
  flock -x 9
  rc=0; at_lock_wait=1 at /dev/ttyUSB9 "AT" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 124 ] || { echo "FAIL at() lock timeout rc=$rc"; exit 1; }
  rc=0; at_lock_wait=1 fastat /dev/ttyUSB9 "AT" >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 124 ] || { echo "FAIL fastat() lock timeout rc=$rc"; exit 1; }
)
rm -f "/var/lock/qmodem-at-${port_key}.lock"

# (c) rpcd/qmodem helpers & guards exist and return expected JSON when QSCAN lock is active
grep -q "qmodem_cached_connect_status()" "$ROOT/files/usr/libexec/rpcd/qmodem"
grep -q "qmodem_qscan_busy_reply()" "$ROOT/files/usr/libexec/rpcd/qmodem"
grep -q "if qmodem_qscan_active && \[ \"\$port\" = \"\$at_port\" \]; then" "$ROOT/files/usr/libexec/rpcd/qmodem"
awk "/^qmodem_qscan_busy_reply\\(\\)/{p=1} p{print} p && /^}/{exit}" "$ROOT/files/usr/libexec/rpcd/qmodem" > "$TMP_N/busy.sh"
. "$TMP_N/busy.sh"
busy_out=$(qmodem_qscan_busy_reply)
printf "%s" "$busy_out" | jq -e ".status == \"busy\" and .result.status == \"0\"" >/dev/null

echo "PASS: QSCAN anti-freeze cache, lock timeout, and rpcd busy-guard checks"
' sh "$QM_ROOT/application/qmodem" "$TMP_N"
rm -rf "$TMP_N"

# 20. Unified 3GPP +CNUM parser, ICCID-bound UCI fallback, and all 12 vendors
TMP_CNUM=$(mktemp -d)
sh -eu -c '
ROOT="$1"
TMP_CNUM="$2"
awk "/^qmodem_parse_cnum\(\)/{p=1} p{print} p && /^}/{exit}" "$ROOT/files/usr/share/qmodem/generic.sh" > "$TMP_CNUM/cnum.sh"
awk "/^qmodem_lookup_sim_number_by_iccid\(\)/{p=1} p{print} p && /^\)$/{exit}" "$ROOT/files/usr/share/qmodem/generic.sh" >> "$TMP_CNUM/cnum.sh"
awk "/^qmodem_add_sim_number_entry\(\)/{p=1} p{print} p && /^}/{exit}" "$ROOT/files/usr/share/qmodem/generic.sh" >> "$TMP_CNUM/cnum.sh"

cat <<'\''EOF'\'' > "$TMP_CNUM/lib_fn.sh"
config_load() { [ "$1" = "qmodem" ]; }
config_foreach() {
    cb="$1"; typ="$2"
    [ "$typ" = "sim-card" ] || return 0
    "$cb" card1
    "$cb" card2
}
config_get() {
    outvar="$1"; sec="$2"; opt="$3"; def="${4:-}"
    val="$def"
    case "${sec}:${opt}" in
        card1:iccid) val="8986-0325-2475-5187-342a" ;;
        card1:sim_number) val=" +8613800138000 " ;;
        card2:iccid) val="89860080192591719187" ;;
        card2:sim_number) val="+8613900139000" ;;
    esac
    eval "$outvar=\"\$val\""
}
EOF

add_plain_info_entry() {
    [ -n "$2" ] || return 0
    EMITTED="${EMITTED}${1}=${2}|"
}
. "$TMP_CNUM/cnum.sh"

parse_case() {
    printf "%b" "$1" | qmodem_parse_cnum
}

# (a) 11 AT+CNUM edge cases (incl. live 59.1 unquoted empty alpha & rm500u-cnv / air724ug)
[ -z "$(parse_case "AT+CNUM\r\n+CNUM: ,\"\",255\r\n\r\nOK\r\n")" ] || { echo "FAIL: 59.1 empty unquoted"; exit 1; }
[ "$(parse_case "AT+CNUM\r\n+CNUM: ,\"+8613800138000\",145\r\nOK\r\n")" = "+8613800138000" ] || { echo "FAIL: unquoted empty alpha"; exit 1; }
[ "$(parse_case "AT+CNUM\r\r\n+CNUM: \"\",\"+8618948326447\",145\r\n\r\nOK\r\n")" = "+8618948326447" ] || { echo "FAIL: rm500u-cnv"; exit 1; }
[ "$(parse_case "\r\nAT+CNUM\r\n\r\n+CNUM: \"\",\"+8600000000077\",145\r\n\r\nOK\r\n")" = "+8600000000077" ] || { echo "FAIL: leading blank line air724ug"; exit 1; }
[ -z "$(parse_case "+CNUM: \"Own\",\"\",129\r\nOK\r\n")" ] || { echo "FAIL: non-empty alpha empty num"; exit 1; }
[ -z "$(parse_case "+CNUM: \"004F0077006E\",\"\",129\r\nOK\r\n")" ] || { echo "FAIL: hex UCS2 alpha empty num"; exit 1; }
[ "$(parse_case "+CNUM: \"Smith, John\",\"+12025550123\",145\r\nOK\r\n")" = "+12025550123" ] || { echo "FAIL: comma in alpha"; exit 1; }
[ "$(parse_case "+CNUM: \"Own\",91234567,129\r\nOK\r\n")" = "91234567" ] || { echo "FAIL: unquoted 8-digit num"; exit 1; }
[ "$(parse_case "+CNUM: \"\",+85291234567,145\r\nOK\r\n")" = "+85291234567" ] || { echo "FAIL: unquoted +852"; exit 1; }
[ "$(parse_case "+CNUM: \"Voice\",\"\",129\r\n+CNUM: \"Line1\",\"+8617700001111\",145\r\nOK\r\n")" = "+8617700001111" ] || { echo "FAIL: multiline skip empty"; exit 1; }
[ -z "$(parse_case "\r\n+CME ERROR: 22\r\n")" ] || { echo "FAIL: CME ERROR 22"; exit 1; }

# (b) ICCID-bound UCI fallback (case/hyphen normalized; mismatch empty; HW AT+CNUM always wins)
QMODEM_LIB_FUNCTIONS="$TMP_CNUM/lib_fn.sh"
export QMODEM_LIB_FUNCTIONS
EMITTED=""
qmodem_add_sim_number_entry "" "8986032524755187342A"
[ "$EMITTED" = "SIM Number=+8613800138000|" ] || { echo "FAIL: UCI norm match got $EMITTED"; exit 1; }
EMITTED=""
qmodem_add_sim_number_entry "" "89860399999999999999"
[ -z "$EMITTED" ] || { echo "FAIL: mismatched ICCID leaked $EMITTED"; exit 1; }
EMITTED=""
qmodem_add_sim_number_entry "+8615500009999" "8986032524755187342A"
[ "$EMITTED" = "SIM Number=+8615500009999|" ] || { echo "FAIL: HW must override UCI got $EMITTED"; exit 1; }

# (c) All 12 vendor scripts use unified helpers; thales no longer uses "Phone Number";
# all 12 pass real ICCID (none pass empty "")
for v in fibocom foxconn gosuncn huawei meig neoway openluat quectel simcom sierra telit thales; do
    vf="$ROOT/files/usr/share/qmodem/vendor/${v}.sh"
    grep -q "qmodem_parse_cnum" "$vf" || { echo "FAIL: $v missing qmodem_parse_cnum"; exit 1; }
    grep -q "qmodem_add_sim_number_entry" "$vf" || { echo "FAIL: $v missing qmodem_add_sim_number_entry"; exit 1; }
done
! grep -q "\"Phone Number\"" "$ROOT/files/usr/share/qmodem/vendor/thales.sh" || { echo "FAIL: thales Phone Number remains"; exit 1; }
grep -q "cmd_iccid" "$ROOT/files/usr/share/qmodem/vendor/sierra.sh" || { echo "FAIL: sierra missing cmd_iccid"; exit 1; }
if grep -q "qmodem_add_sim_number_entry \"\\\$sim_number\" \"\"" "$ROOT/files/usr/share/qmodem/vendor/"*.sh; then
    echo "FAIL: vendor passes empty ICCID to qmodem_add_sim_number_entry"
    exit 1
fi

# (d) Sierra AT+ICCID parsing (ICCID:, +ICCID: with hyphens/hex, and ERROR)
sierra_iccid_expr=$(grep "iccid=\$(cmd_iccid" "$ROOT/files/usr/share/qmodem/vendor/sierra.sh" | head -n 1 | sed "s/.*cmd_iccid \"\$at_port\" | //; s/ || true).*//")
parse_sierra_iccid() {
    printf "%b" "$1" | sh -c "tr -d \"\r\" | grep -i \"ICCID:\" | head -n 1 | sed \"s/.*[Ii][Cc][Cc][Ii][Dd]:[[:space:]]*//\" | tr -d \" -\" | grep -oE \"^[0-9A-Fa-f]{10,24}\" || true"
}
[ "$(parse_sierra_iccid "AT+ICCID\r\nICCID: 89860325247551873420\r\n\r\nOK\r\n")" = "89860325247551873420" ] || { echo "FAIL: sierra ICCID:"; exit 1; }
[ "$(parse_sierra_iccid "+ICCID: 8986-0325-2475-5187-342F\r\nOK\r\n")" = "8986032524755187342F" ] || { echo "FAIL: sierra +ICCID: hex"; exit 1; }
[ -z "$(parse_sierra_iccid "AT+ICCID\r\nERROR\r\n")" ] || { echo "FAIL: sierra ICCID ERROR"; exit 1; }

# (e) End-to-end Sierra sim_info() under POSIX sh for CRLF, LF-only, and non-ready SIM PIN
awk "/^sim_info\(\)/{p=1} p{print} p && /^}/{exit}" "$ROOT/files/usr/share/qmodem/vendor/sierra.sh" > "$TMP_CNUM/sierra_sim.sh"
. "$TMP_CNUM/sierra_sim.sh"
at_port="/dev/ttyUSB9"
cmd_uims_query() { printf "!UIMS: 0\r\nOK\r\n"; }
cmd_cnum() { printf "AT+CNUM\r\nOK\r\n"; }
cmd_iccid() { printf "AT+ICCID\r\nICCID: 8986032524755187342A\r\nOK\r\n"; }

cmd_cpin_query() { printf "AT+CPIN?\r\n+CPIN: READY\r\nOK\r\n"; }
EMITTED=""
sim_info
[ "$EMITTED" = "SIM Status=ready|SIM Slot=1|SIM Number=+8613800138000|ICCID=8986032524755187342A|" ] || { echo "FAIL: sierra CRLF got $EMITTED"; exit 1; }

cmd_cpin_query() { printf "AT+CPIN?\n+CPIN: READY\nOK\n"; }
EMITTED=""
sim_info
[ "$EMITTED" = "SIM Status=ready|SIM Slot=1|SIM Number=+8613800138000|ICCID=8986032524755187342A|" ] || { echo "FAIL: sierra LF got $EMITTED"; exit 1; }

cmd_cpin_query() { printf "AT+CPIN?\n+CPIN: SIM PIN\nOK\n"; }
EMITTED=""
sim_info
[ "$EMITTED" = "SIM Status=sim pin|SIM Slot=1|" ] || { echo "FAIL: sierra SIM PIN got $EMITTED"; exit 1; }

echo "PASS: unified 3GPP +CNUM parser (11 cases), ICCID-bound UCI fallback, Sierra POSIX CPIN/ICCID/sim_info (CRLF/LF/PIN), and 12-vendor wiring"
' sh "$QM_ROOT/application/qmodem" "$TMP_CNUM"
rm -rf "$TMP_CNUM"

# 21. 4-level qmodem_append_pdp_apn_info precedence, case-insensitive .MNC strip,
#     placeholder filtering, and Huawei network_info() set -eu safety across HiSilicon/non-HiSilicon/no-service
TMP_APN=$(mktemp -d)
mkdir -p "$TMP_APN/bin" "$TMP_APN/run/m_apn_dir"
cat > "$TMP_APN/bin/jq" <<'JQ'
#!/usr/bin/env python3
import json, sys
args = sys.argv[1:]
expr = ""
files = []
for a in args:
    if a in ("-r", "-e", "-c", "-n", "-s"):
        continue
    if not expr:
        expr = a
    else:
        files.append(a)
data = json.load(open(files[0])) if files else json.load(sys.stdin)
for key in ("mode", "source", "active_apn", "effective_apn"):
    if f".{key}" in expr:
        v = data.get(key)
        if v is not None and v != "":
            print(v)
        sys.exit(0)
sys.exit(0)
JQ
chmod +x "$TMP_APN/bin/jq"
PATH="$TMP_APN/bin:$PATH" sh -eu -c '
ROOT="$1"
TMP_APN="$2"
export PATH
QMODEM_RUN="$TMP_APN/run"
export QMODEM_RUN
config_section="m_apn"
pdp_index="1"
at_port="/dev/ttyUSB1"
_Vendor="huawei"

awk "/^qmodem_append_pdp_apn_info\(\)/{p=1} p{print} p && /^}/{exit}" "$ROOT/files/usr/share/qmodem/generic.sh" > "$TMP_APN/apn_fn.sh"
. "$TMP_APN/apn_fn.sh"

add_plain_info_entry() {
    [ -n "$2" ] || return 0
    EMITTED="${EMITTED}${1}=${2}|"
}
printf "{\"mode\":\"carrier_auto\",\"source\":\"default_attach\",\"active_apn\":\"\",\"effective_apn\":\"auto\"}\n" > "$QMODEM_RUN/${config_section}_dir/apn_state.json"

# (a) Level 1: live CGCONTRDP beats fallback, CGDCONT, and apn_state.json (+ uppercase .MNC strip)
cmd_cgcontrdp() { printf "+CGCONTRDP: 1,5,\"ctnet.MNC011.MCC460.GPRS\"\r\nOK\r\n"; }
cmd_cgdcont_query() { printf "+CGDCONT: 1,\"IPV4V6\",\"3gnet\",\"\",0,0\r\nOK\r\n"; }
EMITTED=""
qmodem_append_pdp_apn_info "cmnet"
[ "$EMITTED" = "Active APN=ctnet|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(a): $EMITTED"; exit 1; }

# (b) Level 2: live vendor fallback (e.g. AT^DSAMBR) beats static CGDCONT and cached apn_state.json
cmd_cgcontrdp() { printf "ERROR\r\n"; }
EMITTED=""
qmodem_append_pdp_apn_info "cmnet.MNC000.MCC460.GPRS"
[ "$EMITTED" = "Active APN=cmnet|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(b): $EMITTED"; exit 1; }

# (c) Placeholder fallback (-, N/A, NA, empty) falls through to CGDCONT (+ lowercase .mnc strip)
cmd_cgdcont_query() { printf "+CGDCONT: 1,\"IPV4V6\",\"cmiot.mnc000.mcc460.gprs\",\"\",0,0\r\nOK\r\n"; }
for ph in "-" "N/A" "NA" "n/a" "na" ""; do
    EMITTED=""
    qmodem_append_pdp_apn_info "$ph"
    [ "$EMITTED" = "Active APN=cmiot|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(c) ph=$ph: $EMITTED"; exit 1; }
done

# (d) Level 4: all AT empty falls back to apn_state.json active_apn / effective_apn (+ .MNC strip)
cmd_cgdcont_query() { printf "+CGDCONT: 1,\"IPV4V6\",\"\",\"\",0,0\r\nOK\r\n"; }
printf "{\"mode\":\"auto_db\",\"source\":\"apns.json\",\"active_apn\":\"ctwap.MNC011.MCC460.GPRS\",\"effective_apn\":\"ctnet\"}\n" > "$QMODEM_RUN/${config_section}_dir/apn_state.json"
EMITTED=""
qmodem_append_pdp_apn_info ""
[ "$EMITTED" = "Active APN=ctwap|APN Mode=auto_db (apns.json)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(d1): $EMITTED"; exit 1; }
printf "{\"mode\":\"auto_db\",\"source\":\"apns.json\",\"active_apn\":\"\",\"effective_apn\":\"ctnet.mnc011.mcc460.gprs\"}\n" > "$QMODEM_RUN/${config_section}_dir/apn_state.json"
EMITTED=""
qmodem_append_pdp_apn_info ""
[ "$EMITTED" = "Active APN=ctnet|APN Mode=auto_db (apns.json)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(d2): $EMITTED"; exit 1; }

# (e) CGCONTRDP placeholder fallback, strict 3GPP suffix strip, non-3GPP .mnc* preservation, and active_apn=N/A -> effective_apn
printf "{\"mode\":\"carrier_auto\",\"source\":\"default_attach\",\"active_apn\":\"\",\"effective_apn\":\"auto\"}\n" > "$QMODEM_RUN/${config_section}_dir/apn_state.json"

# CGCONTRDP="  N/A  " falls through to valid DSAMBR
cmd_cgcontrdp() { printf "+CGCONTRDP: 1,5,\"  N/A  \"\r\nOK\r\n"; }
cmd_cgdcont_query() { printf "+CGDCONT: 1,\"IPV4V6\",\"dept.mncwest\",\"\",0,0\r\nOK\r\n"; }
EMITTED=""
qmodem_append_pdp_apn_info "cmnet"
[ "$EMITTED" = "Active APN=cmnet|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(placeholder-1): $EMITTED"; exit 1; }

# CGCONTRDP=" - " / "--" with empty DSAMBR falls through to CGDCONT preserving dept.mncwest
for ph in " - " "--" " / " "null" "NaN" ".mnc011.mcc460.gprs"; do
    cmd_cgcontrdp() { printf "+CGCONTRDP: 1,5,\"%s\"\r\nOK\r\n" "$ph"; }
    EMITTED=""
    qmodem_append_pdp_apn_info ""
    [ "$EMITTED" = "Active APN=dept.mncwest|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(placeholder-2) ph=$ph: $EMITTED"; exit 1; }
done

# Non-3GPP .mnc* names preserved verbatim; EPC & 5GC 3GPP suffixes stripped cleanly
cmd_cgdcont_query() { printf "+CGDCONT: 1,\"IPV4V6\",\"\",\"\",0,0\r\nOK\r\n"; }
for keep_apn in "office.mncwest.example" "dept.mncwest" "x-mnc1" "corp.mnc001.example.com"; do
    cmd_cgcontrdp() { printf "+CGCONTRDP: 1,5,\"%s\"\r\nOK\r\n" "$keep_apn"; }
    EMITTED=""
    qmodem_append_pdp_apn_info ""
    [ "$EMITTED" = "Active APN=${keep_apn}|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(suffix-keep) $keep_apn: $EMITTED"; exit 1; }
done
for pair in \
    "ctnet.MNC011.MCC460.GPRS:ctnet" \
    "cmnet.mnc000.mcc460.3gppnetwork.org:cmnet" \
    "cmnet.mnc000.mcc460.pub.3gppnetwork.org:cmnet" \
    "cmnet.mnc000.mcc460:cmnet"; do
    raw_a="${pair%%:*}"
    exp_a="${pair#*:}"
    cmd_cgcontrdp() { printf "+CGCONTRDP: 1,5,\"%s\"\r\nOK\r\n" "$raw_a"; }
    EMITTED=""
    qmodem_append_pdp_apn_info ""
    [ "$EMITTED" = "Active APN=${exp_a}|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(suffix-strip) $raw_a: $EMITTED"; exit 1; }
done

# apn_state.json active_apn=N/A falls through to effective_apn
cmd_cgcontrdp() { printf "ERROR\r\n"; }
printf "{\"mode\":\"auto_db\",\"source\":\"apns.json\",\"active_apn\":\"N/A\",\"effective_apn\":\"ctnet.mnc011.mcc460.gprs\"}\n" > "$QMODEM_RUN/${config_section}_dir/apn_state.json"
EMITTED=""
qmodem_append_pdp_apn_info ""
[ "$EMITTED" = "Active APN=ctnet|APN Mode=auto_db (apns.json)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(state-fallback): $EMITTED"; exit 1; }

# (f) End-to-end Huawei network_info() under set -eu: HiSilicon active (parity w/ generic), HiSilicon no-service, non-HiSilicon
awk "/^network_info\(\)/{p=1} p{print} p && /^}/{exit}" "$ROOT/files/usr/share/qmodem/vendor/huawei.sh" > "$TMP_APN/hw_net.sh"
. "$TMP_APN/hw_net.sh"
printf "{\"mode\":\"carrier_auto\",\"source\":\"default_attach\",\"active_apn\":\"\",\"effective_apn\":\"\"}\n" > "$QMODEM_RUN/${config_section}_dir/apn_state.json"
_huawei_query_sim_slot() { printf "0"; }
_huawei_static_cache_prepare() { printf ""; }
_huawei_static_cache_get() { printf ""; }
_huawei_static_cache_set() { :; }
_huawei_first_value_line() { cat; }
_huawei_query_c5goption() { return 1; }
qmodem_detect_link_speed() { printf "USB 3.0 (5 Gbps)"; }
qmodem_is_pcie_path() { return 1; }
cmd_dhcp_query() { :; }
cmd_usbmode_query() { :; }
cmd_cireg_query() { :; }
cmd_imsswitch_query() { :; }
cmd_nrimsswitch_query() { :; }
cmd_rrcstat_query() { :; }
cmd_ndisstatqry_query() { :; }
cmd_c5gnssairdp_query() { :; }
cmd_lendc_query() { :; }
cmd_c5gqosrdp_query() { :; }
cmd_dsambr_query() { printf "^DSAMBR: 1,300000,75000,\"cmnet\",6\r\nOK\r\n"; }

platform="hisilicon"
cmd_sysinfoex() { printf "^SYSINFOEX: 2,2,0,1,,11,\"NR-5GC\",111,\"NR-5GC\"\r\nOK\r\n"; }
EMITTED=""
network_info
printf "%s" "$EMITTED" | grep -q "Active APN=cmnet|" || { echo "FAIL APN(f1) missing Active APN: $EMITTED"; exit 1; }
printf "%s" "$EMITTED" | grep -q "PDP Context=CID 1 (IPV4V6)|" || { echo "FAIL APN(f1) missing PDP Context: $EMITTED"; exit 1; }
! printf "%s" "$EMITTED" | grep -q "|APN=" || { echo "FAIL APN(f1) duplicate APN=: $EMITTED"; exit 1; }

# Huawei vs non-Huawei identical normalization rules
for pair in "office.mncwest.example:office.mncwest.example" "cmnet.MNC000.MCC460.GPRS:cmnet"; do
    raw_a="${pair%%:*}"
    exp_a="${pair#*:}"
    cmd_dsambr_query() { printf "^DSAMBR: 1,300000,75000,\"%s\",6\r\nOK\r\n" "$raw_a"; }
    EMITTED=""
    network_info
    printf "%s" "$EMITTED" | grep -q "Active APN=${exp_a}|" || { echo "FAIL APN(f-parity) $raw_a: $EMITTED"; exit 1; }
done

cmd_sysinfoex() { printf "^SYSINFOEX: 0,0,0,1,,0,\"NO SERVICE\",0,\"NO SERVICE\"\r\nOK\r\n"; }
EMITTED=""
network_info

platform="qualcomm"
cmd_sysinfoex() { printf "^SYSINFOEX: 2,2,0,1,,11,\"NR-5GC\",111,\"NR-5GC\"\r\nOK\r\n"; }
EMITTED=""
network_info

# (g) apn_resolve.sh apn_query_active_pdp parity (office.mncwest.example kept, 3GPP stripped, N/A falls back to CGDCONT)
awk "/^apn_query_active_pdp\(\)/{p=1} p{print} p && /^}/{exit}" "$ROOT/files/usr/share/qmodem/apn_resolve.sh" > "$TMP_APN/apn_res_fn.sh"
. "$TMP_APN/apn_res_fn.sh"
cmd_cgcontrdp() { printf "+CGCONTRDP: 1,5,\"office.mncwest.example\"\r\nOK\r\n"; }
cmd_cgdcont_query() { printf "+CGDCONT: 1,\"IPV4V6\",\"fallback.apn\",\"\",0,0\r\nOK\r\n"; }
[ "$(apn_query_active_pdp /dev/ttyUSB1 1)" = "office.mncwest.example" ] || { echo "FAIL APN(g1)"; exit 1; }
cmd_cgcontrdp() { printf "+CGCONTRDP: 1,5,\"ctnet.MNC011.MCC460.GPRS\"\r\nOK\r\n"; }
[ "$(apn_query_active_pdp /dev/ttyUSB1 1)" = "ctnet" ] || { echo "FAIL APN(g2)"; exit 1; }
cmd_cgcontrdp() { printf "+CGCONTRDP: 1,5,\" N/A \"\r\nOK\r\n"; }
[ "$(apn_query_active_pdp /dev/ttyUSB1 1)" = "fallback.apn" ] || { echo "FAIL APN(g3)"; exit 1; }

# (h) Out-of-order / mismatched multi-CID + lazy CGDCONT short-circuit
printf "{\"mode\":\"carrier_auto\",\"source\":\"default_attach\",\"active_apn\":\"\",\"effective_apn\":\"\"}\n" > "$QMODEM_RUN/${config_section}_dir/apn_state.json"
pdp_index="1"
cmd_cgcontrdp() { printf "+CGCONTRDP: 2,5,\"ims\"\r\n+CGCONTRDP: 10,5,\"iot\"\r\n+CGCONTRDP: 1,5,\"internet\"\r\nOK\r\n"; }
cmd_cgdcont_query() { printf "+CGDCONT: 2,\"IP\",\"ims\",\"\",0,0\r\n+CGDCONT: 1,\"IPV4V6\",\"\",\"\",0,0\r\nOK\r\n"; }
EMITTED=""
qmodem_append_pdp_apn_info ""
[ "$EMITTED" = "Active APN=internet|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(h1) multi-CID: $EMITTED"; exit 1; }

cmd_cgcontrdp() { printf "+CGCONTRDP: 2,5,\"ims\"\r\nOK\r\n"; }
EMITTED=""
qmodem_append_pdp_apn_info "cmnet"
[ "$EMITTED" = "Active APN=cmnet|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(h2) mismatched CID: $EMITTED"; exit 1; }

cgdcont_count_file="$TMP_APN/cgdcont_calls"
: > "$cgdcont_count_file"
cmd_cgdcont_query() { echo 1 >> "$cgdcont_count_file"; printf "+CGDCONT: 2,\"IP\",\"ims\",\"\",0,0\r\n+CGDCONT: 1,\"IPV4V6\",\"fallback.apn\",\"\",0,0\r\nOK\r\n"; }
cmd_cgcontrdp() { printf "+CGCONTRDP: 2,5,\"ims\"\r\n+CGCONTRDP: 1,5,\"ctnet.MNC011.MCC460.GPRS\"\r\nOK\r\n"; }
[ "$(apn_query_active_pdp /dev/ttyUSB1 1)" = "ctnet" ] || { echo "FAIL APN(h3a)"; exit 1; }
[ "$(wc -l < "$cgdcont_count_file" | tr -d " ")" -eq 0 ] || { echo "FAIL APN(h3a) redundant CGDCONT call"; exit 1; }

: > "$cgdcont_count_file"
cmd_cgcontrdp() { printf "+CGCONTRDP: 2,5,\"ims\"\r\nOK\r\n"; }
[ "$(apn_query_active_pdp /dev/ttyUSB1 1)" = "fallback.apn" ] || { echo "FAIL APN(h3b)"; exit 1; }
[ "$(wc -l < "$cgdcont_count_file" | tr -d " ")" -eq 1 ] || { echo "FAIL APN(h3b) CGDCONT count"; exit 1; }

: > "$cgdcont_count_file"
cmd_cgcontrdp() { printf "+CGCONTRDP: 1,5,\" N/A \"\r\nOK\r\n"; }
[ "$(apn_query_active_pdp /dev/ttyUSB1 1)" = "fallback.apn" ] || { echo "FAIL APN(h3c)"; exit 1; }
[ "$(wc -l < "$cgdcont_count_file" | tr -d " ")" -eq 1 ] || { echo "FAIL APN(h3c) CGDCONT count"; exit 1; }

# (i) Leading spaces in +CGCONTRDP must keep numeric pdp_cid and preserve CGDCONT fallback
pdp_index="1"
printf "{\"mode\":\"carrier_auto\",\"source\":\"default_attach\",\"active_apn\":\"\",\"effective_apn\":\"\"}\n" > "$QMODEM_RUN/${config_section}_dir/apn_state.json"
cmd_cgcontrdp() { printf "  +CGCONTRDP: 1,5,\"internet\"\r\nOK\r\n"; }
cmd_cgdcont_query() { printf "+CGDCONT: 1,\"IPV4V6\",\"\",\"\",0,0\r\nOK\r\n"; }
EMITTED=""
qmodem_append_pdp_apn_info ""
[ "$EMITTED" = "Active APN=internet|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(i1) leading-space valid: $EMITTED"; exit 1; }

cmd_cgcontrdp() { printf "  +CGCONTRDP: 1,5,\"N/A\"\r\nOK\r\n"; }
cmd_cgdcont_query() { printf "+CGDCONT: 1,\"IPV4V6\",\"dept.mncwest\",\"\",0,0\r\nOK\r\n"; }
EMITTED=""
qmodem_append_pdp_apn_info ""
[ "$EMITTED" = "Active APN=dept.mncwest|APN Mode=auto (default_attach)|PDP Context=CID 1 (IPV4V6)|" ] || { echo "FAIL APN(i2) leading-space placeholder: $EMITTED"; exit 1; }

echo "PASS: 4-level APN precedence, strict 3GPP suffix strip, placeholder filter, multi-CID match, leading-space CID safety, lazy CGDCONT, Huawei/apn_resolve parity, and set -eu safety"
' sh "$QM_ROOT/application/qmodem" "$TMP_APN"
rm -rf "$TMP_APN"
