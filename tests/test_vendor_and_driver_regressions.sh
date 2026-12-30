#!/bin/sh
# Pure synthetic regression tests for vendor and driver hardening (zero live device data).
set -eu

QM_ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() {
    printf 'FAIL: %s\n' "$1" >&2
    exit 1
}

echo "=== 1. libqmodem-sms pdu.c & tom_modem JSON/UDH ==="
(cd "$QM_ROOT/application/libqmodem-sms/tests" && make >/dev/null && make clean >/dev/null)
SAN=""
if gcc -fsanitize=address,undefined -x c - -o "$TMP/san_probe" <<'EOF' 2>/dev/null
int main(void) { return 0; }
EOF
then
    SAN="-fsanitize=address,undefined -fno-omit-frame-pointer"
fi
cat > "$TMP/test_tom_synth.c" <<'EOF'
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "utils.c"
PROFILE_T s_profile;
int ucs2_to_utf8(int ucs2, unsigned char *utf8) { (void)ucs2; (void)utf8; return 0; }

int main(void) {
    char out[256] = {0};
    FILE *fp = tmpfile();
    assert(fp != NULL);
    fprint_json_escaped(fp, "a\"b\\c\n\r\t\x01");
    fflush(fp);
    fseek(fp, 0, SEEK_SET);
    size_t n = fread(out, 1, sizeof(out) - 1, fp);
    fclose(fp);
    out[n] = '\0';
    assert(strcmp(out, "a\\\"b\\\\c\\n\\r\\t\\u0001") == 0);
    puts("PASS: tom_modem synthetic JSON escaping");
    return 0;
}
EOF
gcc -std=gnu17 -Wall -Wextra $SAN \
    -I"$QM_ROOT/application/libqmodem-sms/src" \
    -I"$QM_ROOT/application/tom_modem/src" \
    -I"$QM_ROOT/tests" \
    "$TMP/test_tom_synth.c" \
    "$QM_ROOT/application/libqmodem-sms/src/pdu.c" \
    -o "$TMP/test_tom_synth"
"$TMP/test_tom_synth"
if [ -f "$QM_ROOT/application/tom_modem/tests/test_turkish_udh.c" ]; then
    gcc -std=gnu17 -Wall -Wextra $SAN \
        -I"$QM_ROOT/application/libqmodem-sms/src" \
        -I"$QM_ROOT/application/tom_modem/src" \
        "$QM_ROOT/application/tom_modem/tests/test_turkish_udh.c" \
        -o "$TMP/test_turkish_udh"
    "$TMP/test_turkish_udh"
fi

echo "=== 2. qfirehose archive member & argv helpers ==="
cat > "$TMP/test_qf_helpers.c" <<'EOF'
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "usb_linux.h"

int main(void) {
    /* Reject unsafe archive member names */
    assert(qfirehose_is_safe_archive_member(NULL) == 0);
    assert(qfirehose_is_safe_archive_member("") == 0);
    assert(qfirehose_is_safe_archive_member("../etc/passwd") == 0);
    assert(qfirehose_is_safe_archive_member("a/../../b") == 0);
    assert(qfirehose_is_safe_archive_member("/etc/passwd") == 0);
    assert(qfirehose_is_safe_archive_member("-o/tmp/x") == 0);
    assert(qfirehose_is_safe_archive_member("update/firehose/*.mbn") == 0);
    assert(qfirehose_is_safe_archive_member("update/firehose/a?b.mbn") == 0);
    assert(qfirehose_is_safe_archive_member("update/firehose/[a].mbn") == 0);
    assert(qfirehose_is_safe_archive_member("C:foo.mbn") == 0);
    assert(qfirehose_is_safe_archive_member("update\\firehose\\a.mbn") == 0);
    assert(qfirehose_is_safe_archive_member("update/firehose/") == 0);
    assert(qfirehose_is_safe_archive_member("update/firehose/prog_firehose_ddr.elf") == 1);
    assert(qfirehose_is_safe_archive_member("PKG_TEST/update/firehose/rawprogram_unsparse0.xml") == 1);

    /* Ensure argv execution does not invoke a shell */
    const char *marker = getenv("QF_MARKER");
    assert(marker && marker[0]);
    char payload[256];
    snprintf(payload, sizeof(payload), "ok;touch %s", marker);
    char *argv_echo[] = { "printf", "%s", payload, NULL };
    pid_t pid = -1;
    FILE *fp = qfirehose_popen_argv(argv_echo, &pid);
    assert(fp != NULL);
    char buf[256] = {0};
    assert(fgets(buf, sizeof(buf), fp) != NULL);
    assert(qfirehose_pclose_argv(fp, pid) == 0);
    assert(strcmp(buf, payload) == 0);
    assert(access(marker, F_OK) != 0);

    char *argv_true[] = { "true", NULL };
    assert(qfirehose_run_cmd_argv(argv_true) == 0);
    char *argv_false[] = { "false", NULL };
    assert(qfirehose_run_cmd_argv(argv_false) == -1);

    puts("PASS: qfirehose helpers reject traversal/globs/options and avoid shell");
    return 0;
}
EOF
gcc -std=gnu17 -Wall -Wextra -Werror -Wno-error=incompatible-pointer-types -Wno-error=unused-result \
    -Wno-error=stringop-overflow -Wno-error=stringop-truncation $SAN \
    -Dmain=qfirehose_orig_main -I"$QM_ROOT/application/qfirehose/src" \
    -c "$QM_ROOT/application/qfirehose/src/qfirehose.c" -o "$TMP/qf_main.o"
gcc -std=gnu17 -Wall -Wextra -Werror -Wno-error=incompatible-pointer-types -Wno-error=unused-result \
    -Wno-error=stringop-overflow -Wno-error=stringop-truncation $SAN \
    -I"$QM_ROOT/application/qfirehose/src" \
    "$TMP/test_qf_helpers.c" \
    "$TMP/qf_main.o" \
    "$QM_ROOT/application/qfirehose/src/firehose_protocol.c" \
    "$QM_ROOT/application/qfirehose/src/sahara.c" \
    "$QM_ROOT/application/qfirehose/src/usb_linux.c" \
    "$QM_ROOT/application/qfirehose/src/stream_download_protocol.c" \
    "$QM_ROOT/application/qfirehose/src/md5.c" \
    "$QM_ROOT/application/qfirehose/src/usb2tcp.c" \
    -lpthread -ldl -o "$TMP/test_qf_helpers"
QF_MARKER="$TMP/qf_pwn" "$TMP/test_qf_helpers"

echo "=== 3. foxconn.sh set_imei pre-NV-clear validation ==="
cat > "$TMP/test_foxconn.sh" <<'EOF'
#!/bin/sh
set -eu
VENDOR="$1"
TMPD="$2"
NV_CLEAR_LOG="$TMPD/nv_clear.log"
: > "$NV_CLEAR_LOG"
# Minimal stubs
m_debug() { :; }
qmodem_select_result() { :; }
json_add_string() { :; }
json_add_int() { :; }
json_add_boolean() { printf 'BOOL:%s=%s\n' "$1" "$2" >> "$TMPD/json.log"; }
json_close_object() { :; }
cmd_ati() { printf 'IMEI: 000000000000000\n'; }
cmd_nv_550_clear() { printf 'CALLED\n' >> "$NV_CLEAR_LOG"; }
cmd_nv_550_set() { printf '%s\n' "$3" > "$TMPD/nv_set.log"; printf 'OK\n'; }
at_port="/dev/null"
at_pre="AT^"
# Source only set_imei/get_imei definitions safely
. /dev/null
eval "$(sed -n '/^get_imei(){/,/^}/p;/^set_imei(){/,/^}/p' "$VENDOR")"
for bad in "12345" "12345678901234a" "000000000000000;id" "0000000000000000"; do
    if set_imei "$bad"; then
        echo "FAIL: accepted bad IMEI $bad" >&2
        exit 1
    fi
done
[ ! -s "$NV_CLEAR_LOG" ] || { echo "FAIL: cmd_nv_550_clear ran for invalid IMEI" >&2; exit 1; }
set_imei "861234567890123"
[ -s "$NV_CLEAR_LOG" ] || { echo "FAIL: cmd_nv_550_clear did not run for valid IMEI" >&2; exit 1; }
BCD=$(cat "$TMPD/nv_set.log")
[ "$BCD" = "08,8a,16,32,54,76,98,10,32" ] || { echo "FAIL: foxconn BCD mismatch: $BCD" >&2; exit 1; }
echo "PASS: foxconn set_imei rejects invalid IMEI and encodes exact BCD"
EOF
sh "$TMP/test_foxconn.sh" "$QM_ROOT/application/qmodem/files/usr/share/qmodem/vendor/foxconn.sh" "$TMP"

echo "=== 4. modem_hook.sh ordering, delay option & quoting ==="
mkdir -p "$TMP/hook_bin"
cat > "$TMP/hook_lib_util.sh" <<'EOF'
m_debug() { printf 'DEBUG:%s\n' "$*" >> "$HOOK_LOG"; }
qmodem_bool_enabled() { [ "$1" = "1" ]; }
at() { printf 'AT|%s|%s\n' "$1" "$2" >> "$HOOK_LOG"; printf 'OK\n'; }
EOF
cat > "$TMP/hook_lib_func.sh" <<'EOF'
config_load() { :; }
config_get() {
    local __var="$1" __sec="$2" __opt="$3"
    case "$__opt" in
        post_init_delay) eval "$__var=0" ;;
        at_port) eval "$__var=/dev/ttyUSB0" ;;
        lockcell_boot_hook_enabled) eval "$__var=0" ;;
        *) eval "$__var=" ;;
    esac
}
config_list_foreach() {
    local __sec="$1" __opt="$2" __cb="$3"
    [ "$__opt" = "post_init_at_cmds" ] && "$__cb" "AT+TEST=1"
}
EOF
sed -e "s|/lib/functions.sh|$TMP/hook_lib_func.sh|" \
    -e "s|/usr/share/qmodem/modem_util.sh|$TMP/hook_lib_util.sh|" \
    -e "s|/usr/sbin/qmodem-settings|/nonexistent/qmodem-settings|" \
    "$QM_ROOT/application/qmodem/files/usr/share/qmodem/modem_hook.sh" > "$TMP/modem_hook_test.sh"
HOOK_LOG="$TMP/hook.log" sh "$TMP/modem_hook_test.sh" test_sec post_init
grep -q 'AT|/dev/ttyUSB0|AT+TEST=1' "$TMP/hook.log" || fail "modem_hook did not run quoted AT command"
! HOOK_LOG="$TMP/hook_bad.log" sh "$TMP/modem_hook_test.sh" test_sec bogus_mode || fail "modem_hook should fail on invalid mode"
grep -q 'DEBUG:init_type error' "$TMP/hook_bad.log" || fail "modem_hook called m_debug before sourcing modem_util.sh"
echo "PASS: modem_hook ordering, delay, quoting"

echo "=== 5. All 11 vendors set_lockband validation and explicit empty unlock ==="
cat > "$TMP/test_lockband.sh" <<'EOF'
#!/bin/sh
set -eu
VDIR="$1"
TMPD="$2"
LOG="$TMPD/at_lb.log"
# Minimal jq shim if jq absent (isolated to lb_bin)
if ! command -v jq >/dev/null 2>&1; then
    mkdir -p "$TMPD/lb_bin"
    cat > "$TMPD/lb_bin/jq" <<'JQ'
#!/usr/bin/python3
import sys, json
raw_args = sys.argv[1:]
use_e = any(a.startswith("-") and "e" in a[1:] for a in raw_args if a != "--")
args = [a for a in raw_args if not (a.startswith("-") and len(a) > 1 and all(c in "recn" for c in a[1:]))]
expr = args[0] if args else ""
raw = sys.stdin.read().strip()
try:
    obj = json.loads(raw, strict=False) if raw else None
except Exception:
    sys.exit(5 if use_e else 0)
if 'has("lock_band")' in expr:
    if not isinstance(obj, dict) or "lock_band" not in obj:
        sys.exit(5)
    v = obj["lock_band"]
    allow_arr = 'type == "array"' in expr
    if isinstance(v, str):
        out = v
    elif allow_arr and isinstance(v, list):
        parts = []
        for x in v:
            if isinstance(x, bool) or not isinstance(x, (str, int, float)):
                sys.exit(5)
            parts.append(str(x))
        out = ",".join(parts)
    else:
        sys.exit(5)
    if '+ "x"' in expr:
        out = out + "x"
    print(out)
elif ".band_class" in expr:
    if isinstance(obj, dict) and isinstance(obj.get("band_class"), str):
        print(obj["band_class"])
    elif 'type == "string"' in expr:
        pass
    elif isinstance(obj, dict):
        v = obj.get("band_class", "")
        print("" if v is None else str(v))
elif ".lock_band" in expr:
    if not isinstance(obj, dict):
        sys.exit(5 if use_e else 0)
    v = obj.get("lock_band", "")
    if isinstance(v, list):
        print(",".join(str(x) for x in v))
    elif isinstance(v, bool):
        print("true" if v else "false")
    elif v is None:
        print("")
    else:
        print(str(v))
JQ
    chmod +x "$TMPD/lb_bin/jq"
    PATH="$TMPD/lb_bin:$PATH"
fi
export PATH

m_debug() { :; }
qmodem_select_result() { printf 'SEL\n' >> "$TMPD/json.log"; }
json_add_string() { printf '%s=%s\n' "$1" "$2" >> "$TMPD/json.log"; }
json_add_boolean() { printf 'BOOL:%s=%s\n' "$1" "$2" >> "$TMPD/json.log"; }
json_close_object() { printf 'CLOSE\n' >> "$TMPD/json.log"; }
uci() { echo ""; }
convert2hex() { [ -n "$1" ] && [ "$1" != "0" ] && echo "1E0000000D5" || echo "0"; }
convert2hex_lte() { [ -n "$1" ] && [ "$1" != "0" ] && echo "0x7F" || echo "0x0"; }
convert2hex_lte_ext() { [ -n "$1" ] && [ "$1" != "0" ] && echo "0x1" || echo "0x0"; }
normalize_hex_width() { echo "$1"; }
at_port="/dev/null"
at_pre="AT^"
config_section="synth0"

check_no_bad() {
    local name="$1"
    [ -s "$LOG" ] || { echo "FAIL: $name sent no AT command on empty unlock" >&2; exit 1; }
    if grep -qE '0000000000000000|7FFFFFFFFFFFFFFF|"band",0,0,0|AT\+GTACT=[0-9]+,,,$|AT#BND=0,22,0,0|AT\+CNBP=[^,]*,0x0,0x0|AT\+BAND_PREF=[^,]+,2,$|AT\^BAND_PREF=[^,]+,2,$|nr5g_band",0$|w_band",0$|lte_band",0$|nsa_nr5g_band",0$' "$LOG"; then
        echo "FAIL: $name emitted bad unlock command:" >&2
        cat "$LOG" >&2
        exit 1
    fi
}

# Run each vendor in a clean subshell with stubs
run_case() {
    local name="$1" plat="$2" payload="$3" body="$4"
    : > "$LOG"
    (
        platform="$plat"
        set_lockband_command=""
        eval "$(awk '
            /^(qmodem_at_ok|qmodem_parse_lockband_param)\(\)/ { p=1 }
            p { print }
            p && /^}/ { p=0 }
        ' "$VDIR/../generic.sh")"
        eval "$body"
        eval "$(awk '
            /^(set_lockband|_set_lockband_nr|set_lockband_nr|set_lockband_lte|set_lockband_qualcomm|restore_default_bands|fibocom_gtact_encode_list|fibocom_gtact_lock_params|fibocom_gtact_parse_current_bands|fibocom_gtact_load_available_bands|fibocom_gtact_network_prefer_from_bands|fibocom_gtact_params|fibocom_uses_empty_gtact_fields|fibocom_normalize_band_list|fibocom_is_uint|fibocom_gtact_extract_available_group|openluat_band_values|openluat_available_lte_bands|openluat_normalize_lte_bands|openluat_lte_masks_from_bands|openluat_at_response_ok|lte_bands_to_hex|nr_bands_to_hex|lte_hex_to_bands|nr_hex_to_bands|_telit_bnd_extract_group|_telit_bnd_range_union_hex|_telit_clean_hex|_telit_validate_bands|_q_sanitize_bands|_q_validate_lock_bands|_sc_sanitize_bands|_sc_validate_lock_bands|_foxconn_hex_mask_to_bands|_sierra_hex_mask_to_bands|_band_list_to_mask|get_wcdma_band_name_lte|_huawei_at_ok|convert2band|convert2hex|convert2hex_lte|convert2hex_lte_ext|normalize_hex_width)\(\)/ { p=1 }
            p { print }
            p && /^}/ { p=0 }
        ' "$VDIR/$name.sh")"
        set +e
        set_lockband "$payload"
        set -e
    )
    check_no_bad "$name/$plat"; echo "  OK: $name/$plat -> $(cat "$LOG" | tr "\n" " ")"
}

run_case_raw() {
    local name="$1" plat="$2" payload="$3" body="$4"
    : > "$LOG"
    (
        platform="$plat"
        set_lockband_command=""
        eval "$(awk '
            /^(qmodem_at_ok|qmodem_parse_lockband_param)\(\)/ { p=1 }
            p { print }
            p && /^}/ { p=0 }
        ' "$VDIR/../generic.sh")"
        eval "$body"
        eval "$(awk '
            /^(set_lockband|_set_lockband_nr|set_lockband_nr|set_lockband_lte|set_lockband_qualcomm|restore_default_bands|openluat_band_values|openluat_available_lte_bands|openluat_normalize_lte_bands|openluat_lte_masks_from_bands|openluat_at_response_ok|lte_bands_to_hex|nr_bands_to_hex|lte_hex_to_bands|nr_hex_to_bands|_telit_bnd_extract_group|_telit_bnd_range_union_hex|_telit_clean_hex|_telit_validate_bands|_q_sanitize_bands|_q_validate_lock_bands|_sc_sanitize_bands|_sc_validate_lock_bands|_foxconn_hex_mask_to_bands|_sierra_hex_mask_to_bands|_band_list_to_mask|get_wcdma_band_name_lte|_huawei_at_ok|convert2band|convert2hex|convert2hex_lte|convert2hex_lte_ext|normalize_hex_width)\(\)/ { p=1 }
            p { print }
            p && /^}/ { p=0 }
        ' "$VDIR/$name.sh")"
        set +e
        set_lockband "$payload"
        set -e
    )
}

run_case quectel lte '{"band_class":"LTE","lock_band":""}' \
    'cmd_qcfg_band_reset() { echo "AT+QCFG=\"band\",0,$2,0" >> "'"$LOG"'"; echo OK; }'
run_case quectel qualcomm '{"band_class":"NR","lock_band":""}' \
    'cmd_qnwprefcfg_restore_band() { echo "AT+QNWPREFCFG=\"restore_band\"" >> "'"$LOG"'"; echo OK; }; cmd_qnwprefcfg_band_set() { echo "AT+QNWPREFCFG=\"$2\",$3" >> "'"$LOG"'"; echo OK; }'
run_case sierra qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_band_reset() { echo "AT!BAND=$2" >> "'"$LOG"'"; echo OK; }; cmd_band_set_custom() { echo "AT!BAND=0F,$2,$3" >> "'"$LOG"'"; echo OK; }'
run_case huawei qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_band_reset() { echo "AT!BAND=$2" >> "'"$LOG"'"; echo OK; }; cmd_band_set_custom() { echo "AT!BAND=0F,$2,$3" >> "'"$LOG"'"; echo OK; }'
run_case simcom qualcomm '{"band_class":"NR","lock_band":""}' \
    'cmd_csyssel_set() { echo "AT+CSYSSEL=\"$2\",$3" >> "'"$LOG"'"; echo OK; }'
run_case simcom lte '{"band_class":"LTE","lock_band":""}' \
    'cmd_cnbp_query() { echo "+CNBP: 0x0040000000000000,0x1,0x0,0"; }; cmd_cnbp_set() { echo "AT+CNBP=$2" >> "'"$LOG"'"; echo OK; }'
run_case foxconn qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_band_pref_query() { printf "LTE,Enable Bands : 1\nLTE,Disable Bands : 3,7\n"; }; cmd_band_pref_lock() { echo "AT^BAND_PREF=$3,2,$4" >> "'"$LOG"'"; echo OK; }'
run_case thales qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_band_pref_query() { printf "LTE,Enable Bands : 1\nLTE,Disable Bands : 3,7\n"; }; cmd_band_pref_lock() { echo "AT+BAND_PREF=$2,2,$3" >> "'"$LOG"'"; echo OK; }'
run_case telit qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_bnd_list_query() { echo "#BND: (0),(0),(7F),(5),(1F),(0),(1F),(0)"; }; cmd_bnd_query() { echo "#BND: 0,22,1,0,1,0,1,0"; }; cmd_bnd_set() { echo "AT#BND=0,22,$2" >> "'"$LOG"'"; echo OK; }'
run_case fibocom lte '{"band_class":"LTE","lock_band":""}' \
    'cmd_gtact_query() { echo "+GTACT: 2,6,3,101"; }; cmd_gtact_set() { echo "AT+GTACT=$2" >> "'"$LOG"'"; echo OK; }'
run_case fibocom qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_gtact_query() { echo "+GTACT: 17,6,3,101,5078"; }; cmd_gtact_list_query() { echo "+GTACT: (1),(2),(3),(4),(1,5),(101,103),(7),(8),(5078)"; }; cmd_gtact_set() { echo "AT+GTACT=$2" >> "'"$LOG"'"; echo OK; }'

# targeted vendor lockband checks
# 1. telit multi-line AT#BND? + range (0-1A08A0E00D5) for NR_NSA and NR
run_case telit qualcomm '{"band_class":"NR_NSA","lock_band":""}' \
    'cmd_bnd_list_query() { printf "AT#BND=?\r\n#BND: (0),(0),(0-1A08A0E00D5),(0-5),(0-1F),(0-0),(0-3F),(0-0)\r\n\r\nOK\r\n"; }; cmd_bnd_query() { printf "AT#BND?\r\n#BND: 0,22,1,2,3,4,5,6 OK\r\n\r\nOK\r\n"; }; cmd_bnd_set() { echo "AT#BND=0,22,$2" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = "AT#BND=0,22,1,2,1F,0,5,6" ] || { echo "FAIL: telit NR_NSA multiline unlock: $(cat "$LOG")" >&2; exit 1; }
run_case telit qualcomm '{"band_class":"NR","lock_band":"78"}' \
    'cmd_bnd_query() { printf "AT#BND?\r\n#BND: 0,22,1,2,3,4,5,6\r\n\r\nOK\r\n"; }; cmd_bnd_set() { echo "AT#BND=0,22,$2" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = "AT#BND=0,22,1,2,3,4,0,2000" ] || { echo "FAIL: telit NR multiline lock: $(cat "$LOG")" >&2; exit 1; }

# 2. quectel qualcomm per-RAT unlock (does not wipe other RATs via restore_band) and UCI "0" sentinel
run_case quectel qualcomm '{"band_class":"NR","lock_band":""}' \
    'uci() { echo "1/28/41/78/79"; }; cmd_qnwprefcfg_restore_band() { echo "BAD_RESTORE" >> "'"$LOG"'"; echo OK; }; cmd_qnwprefcfg_band_set() { echo "AT+QNWPREFCFG=\"$2\",$3" >> "'"$LOG"'"; echo OK; }'
grep -q 'nr5g_band",1:28:41:78:79' "$LOG" || { echo "FAIL: quectel per-RAT unlock mismatch: $(cat "$LOG")" >&2; exit 1; }
run_case quectel lte '{"band_class":"LTE","lock_band":""}' \
    'uci() { echo "0"; }; cmd_qcfg_band_reset() { echo "AT+QCFG=\"band\",0,$2,0" >> "'"$LOG"'"; echo OK; }'
run_case_raw simcom qualcomm '{"band_class":"NR","lock_band":""}' \
    'uci() { echo "0"; }; cmd_csyssel_set() { echo "AT+CSYSSEL=\"$2\",$3" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: simcom NR uci=0 sent AT: $(cat "$LOG")" >&2; exit 1; }
run_case_raw simcom lte '{"band_class":"LTE","lock_band":""}' \
    'uci() { echo "0"; }; cmd_cnbp_query() { echo "+CNBP: 0x0040000000000000,0x1,0x0,0"; }; cmd_cnbp_set() { echo "AT+CNBP=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: simcom LTE uci=0 sent AT: $(cat "$LOG")" >&2; exit 1; }

# targeted lockband boundary regressions
# E1. quectel lte em05 B66/B71 clamped to <= 16 hex digits (1..64)
run_case quectel lte '{"band_class":"LTE","lock_band":""}' \
    'uci() { echo "1/2/3/4/5/7/8/12/13/14/18/19/20/25/26/28/38/39/40/41/66/71"; }; cmd_qcfg_band_reset() { echo "AT+QCFG=\"band\",0,$2,0" >> "'"$LOG"'"; echo OK; }'
q_hex=$(sed -n 's/.*,"band",0,\([0-9A-Fa-f]*\),0/\1/p; s/.*band",0,\([0-9A-Fa-f]*\),0/\1/p' "$LOG" | head -n1)
[ -n "$q_hex" ] && [ "${#q_hex}" -le 16 ] || { echo "FAIL: quectel lte em05 hex overflow: $(cat "$LOG")" >&2; exit 1; }

# E2. quectel qualcomm wcdma_band=0 refuses AT; valid UCI failure does NOT call restore_band
run_case_raw quectel qualcomm '{"band_class":"UMTS","lock_band":""}' \
    'uci() { echo "0"; }; cmd_qnwprefcfg_restore_band() { echo "BAD_RESTORE" >> "'"$LOG"'"; echo OK; }; cmd_qnwprefcfg_band_set() { echo "BAD_SET" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: quectel UMTS uci=0 sent AT: $(cat "$LOG")" >&2; exit 1; }

run_case_raw quectel qualcomm '{"band_class":"NR","lock_band":""}' \
    'uci() { echo "1/78/257"; }; cmd_qnwprefcfg_restore_band() { echo "BAD_RESTORE" >> "'"$LOG"'"; echo OK; }; cmd_qnwprefcfg_band_set() { echo "AT+QNWPREFCFG=\"$2\",$3" >> "'"$LOG"'"; echo ERROR; }'
! grep -q 'BAD_RESTORE' "$LOG" || { echo "FAIL: quectel valid UCI failure wiped all RATs via restore_band: $(cat "$LOG")" >&2; exit 1; }
grep -q 'nr5g_band",1:78$' "$LOG" || { echo "FAIL: quectel NR mmWave failure did not retry Sub-6: $(cat "$LOG")" >&2; exit 1; }

# E3. sierra/huawei strict AT OK check (NOK / OK+ERROR -> 00; standalone OK -> 0F)
for v in sierra huawei; do
    : > "$TMPD/json.log"
    run_case_raw "$v" qualcomm '{"band_class":"LTE","lock_band":"1,3"}' \
        '_band_list_to_mask() { echo "0000000000000005"; }; cmd_band_set_custom() { printf "NOK\r\nERROR\r\n"; }; cmd_band_reset() { echo "AT!BAND=$2" >> "'"$LOG"'"; echo OK; }'
    [ "$(cat "$LOG")" = "AT!BAND=00" ] || { echo "FAIL: $v NOK false-matched OK: $(cat "$LOG")" >&2; exit 1; }
    : > "$TMPD/json.log"
    run_case_raw "$v" qualcomm '{"band_class":"LTE","lock_band":"1,3"}' \
        '_band_list_to_mask() { echo "0000000000000005"; }; cmd_band_set_custom() { printf "OK\r\nERROR\r\n"; }; cmd_band_reset() { echo "AT!BAND=$2" >> "'"$LOG"'"; echo OK; }'
    [ "$(cat "$LOG")" = "AT!BAND=00" ] || { echo "FAIL: $v OK+ERROR false-matched OK: $(cat "$LOG")" >&2; exit 1; }
    : > "$TMPD/json.log"
    run_case_raw "$v" qualcomm '{"band_class":"LTE","lock_band":"1,3"}' \
        '_band_list_to_mask() { echo "0000000000000005"; }; cmd_band_set_custom() { printf "AT!BAND=0F\r\nOK\r\n"; }; cmd_band_reset() { echo "AT!BAND=$2" >> "'"$LOG"'"; echo OK; }'
    [ "$(cat "$LOG")" = "AT!BAND=0F" ] || { echo "FAIL: $v standalone OK did not activate 0F: $(cat "$LOG")" >&2; exit 1; }
done

# E4. telit lte_hex_to_bands range + empty input + NR/NR_NSA lock fail-closed on truncated AT#BND?
t_bands=$( (
    eval "$(awk '/^(lte_hex_to_bands|nr_hex_to_bands)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/telit.sh")"
    lte_hex_to_bands "(0-1A08A0E00D5)"
    lte_hex_to_bands ""
    nr_hex_to_bands "not-hex" "1_64"
) )
printf '%s' "$t_bands" | grep -q 'B1' || { echo "FAIL: telit lte_hex_to_bands range failed: $t_bands" >&2; exit 1; }
run_case_raw telit qualcomm '{"band_class":"NR","lock_band":"78"}' \
    'cmd_bnd_query() { printf ""; }; cmd_bnd_set() { echo "BAD_BND=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: telit NR lock sent malformed AT#BND on empty query: $(cat "$LOG")" >&2; exit 1; }
run_case_raw telit qualcomm '{"band_class":"NR_NSA","lock_band":"78"}' \
    'cmd_bnd_query() { printf "#BND: 0,22,1,2\r\nOK\r\n"; }; cmd_bnd_set() { echo "BAD_BND=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: telit NR_NSA lock sent malformed AT#BND on truncated query: $(cat "$LOG")" >&2; exit 1; }

# E5. simcom lte query-failure fail-closed + 4-digit lte_ext_hex + UMTS UCI "0"
run_case_raw simcom lte '{"band_class":"LTE","lock_band":""}' \
    'uci() { echo "1/3/41/48/66/71"; }; cmd_cnbp_query() { echo "ERROR"; }; cmd_cnbp_set() { echo "BAD_CNBP=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: simcom lte wiped WCDMA on failed query: $(cat "$LOG")" >&2; exit 1; }
# Pure-LTE modem returning valid +CNBP: 0x0,... must still succeed cleanly
run_case_raw simcom lte '{"band_class":"LTE","lock_band":""}' \
    'uci() { echo "1/3/41/48/66/71"; }; cmd_cnbp_query() { echo "+CNBP: 0x0,0x1,0x0,0"; }; cmd_cnbp_set() { echo "AT+CNBP=$2" >> "'"$LOG"'"; echo OK; }'
sc_ext=$(awk -F',' '{print $3}' "$LOG" | sed 's/^0x//')
[ "${#sc_ext}" -eq 4 ] || { echo "FAIL: simcom lte_ext_hex length != 4: $(cat "$LOG")" >&2; exit 1; }
grep -q '^AT+CNBP=0x0000000000000000,' "$LOG" || { echo "FAIL: simcom valid 0x0 WCDMA rejected: $(cat "$LOG")" >&2; exit 1; }
run_case_raw simcom lte '{"band_class":"UMTS","lock_band":""}' \
    'uci() { echo "0"; }; cmd_cnbp_set() { echo "AT+CNBP=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: simcom UMTS uci=0 sent AT: $(cat "$LOG")" >&2; exit 1; }

# driver and vendor regressions
# SIMCom LTE 66,71 / 0 / UCI 66/71 fail-closed + exact 0x8100 (B41+B48) + get_lockband_lte clamp
for sc_case in '{"band_class":"LTE","lock_band":"66,71"}' '{"band_class":"LTE","lock_band":"0"}'; do
    run_case_raw simcom lte "$sc_case" \
        'cmd_cnbp_query() { echo "+CNBP: 0x0,0x1,0x0,0"; }; cmd_cnbp_set() { echo "BAD_CNBP=$2" >> "'"$LOG"'"; echo OK; }'
    [ ! -s "$LOG" ] || { echo "FAIL: simcom $sc_case emitted AT: $(cat "$LOG")" >&2; exit 1; }
done
run_case_raw simcom lte '{"band_class":"LTE","lock_band":""}' \
    'uci() { echo "66/71"; }; cmd_cnbp_query() { echo "+CNBP: 0x0,0x1,0x0,0"; }; cmd_cnbp_set() { echo "BAD_CNBP=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: simcom uci=66/71 emitted AT: $(cat "$LOG")" >&2; exit 1; }
run_case_raw simcom lte '{"band_class":"LTE","lock_band":""}' \
    'uci() { echo "1/3/41/48/66/71"; }; cmd_cnbp_query() { echo "+CNBP: 0x0,0x1,0x0,0"; }; cmd_cnbp_set() { echo "AT+CNBP=$2" >> "'"$LOG"'"; echo OK; }'
sc_ext_exact=$(awk -F',' '{print $3}' "$LOG")
[ "$sc_ext_exact" = "0x8100" ] || { echo "FAIL: simcom expected lte_ext_hex=0x8100, got $sc_ext_exact ($(cat "$LOG"))" >&2; exit 1; }
sc_avail_out=$( (
    uci() { case "$*" in *lte_band*) echo "1/3/66/71" ;; *) echo "" ;; esac; }
    cmd_cnbp_query() { echo "+CNBP: 0x0,0x1,0x0,0"; }
    get_wcdma_band_name_lte() { printf 'W%s\n' "$1"; }
    add_avalible_band_entry() { printf '%s\n' "$1"; }
    json_add_object() { :; }; json_add_array() { :; }; json_close_array() { :; }; json_close_object() { :; }; json_add_string() { :; }
    eval "$(awk '/^(convert2band|_sc_sanitize_bands|get_lockband_lte)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/simcom.sh")"
    get_lockband_lte /dev/null
) )
! printf '%s\n' "$sc_avail_out" | grep -qE '^(66|71)$' || { echo "FAIL: simcom get_lockband_lte did not clamp 66/71: $sc_avail_out" >&2; exit 1; }
printf '%s\n' "$sc_avail_out" | grep -q '^3$' || { echo "FAIL: simcom get_lockband_lte missing B3: $sc_avail_out" >&2; exit 1; }

# F2. Telit 65_128, comma-space #BND:, multi-range (1-3,10-20), abc fail-closed, exact empty stdout
t_f2_b66=$( (
    eval "$(awk '/^(lte_hex_to_bands|nr_hex_to_bands)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/telit.sh")"
    lte_hex_to_bands "42" "65_128"
) )
[ "$t_f2_b66" = "B66 B71" ] || { echo "FAIL: telit 65_128 expected B66 B71, got '$t_f2_b66'" >&2; exit 1; }
t_f2_multi=$( (
    eval "$(awk '/^(lte_hex_to_bands|nr_hex_to_bands)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/telit.sh")"
    lte_hex_to_bands "(1-3,10-20)"
) )
[ "$t_f2_multi" = "B1 B2 B6" ] || { echo "FAIL: telit multi-range expected B1 B2 B6, got '$t_f2_multi'" >&2; exit 1; }
for t_empty in "" "0" "not-hex"; do
    t_out_bytes=$( (
        eval "$(awk '/^(lte_hex_to_bands|nr_hex_to_bands)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/telit.sh")"
        lte_hex_to_bands "$t_empty" "1_64"
        nr_hex_to_bands "$t_empty" "65_128"
    ) | wc -c | tr -d ' ')
    [ "$t_out_bytes" = "0" ] || { echo "FAIL: telit empty/invalid '$t_empty' produced $t_out_bytes bytes" >&2; exit 1; }
done
run_case telit qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_bnd_list_query() { echo "#BND: (0), (0), (7F), (42), (1F), (0), (1F), (0)"; }; cmd_bnd_query() { echo "#BND: 0,22,1,2,1,0,1,0"; }; cmd_bnd_set() { echo "AT#BND=0,22,$2" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = "AT#BND=0,22,7F,42,1,0,1,0" ] || { echo "FAIL: telit comma-space 5G #BND: unlock mismatch: $(cat "$LOG")" >&2; exit 1; }
run_case telit qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_bnd_list_query() { echo "#BND: (0), (0), (7F), (42)"; }; cmd_bnd_query() { echo "#BND: 0,22,1,2"; }; cmd_bnd_set() { echo "AT#BND=0,22,$2" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = "AT#BND=0,22,7F,42" ] || { echo "FAIL: telit 4G #BND: unlock mismatch: $(cat "$LOG")" >&2; exit 1; }
t_get_lb=$( (
    cmd_bnd_list_query() { echo "#BND: (0), (0), (1), (42), (0), (0), (0), (0)"; }
    cmd_bnd_query() { echo "#BND: 0,22,1,42,0,0,0,0"; }
    add_avalible_band_entry() { printf 'AV:%s\n' "$1"; }
    json_add_object() { :; }; json_add_array() { :; }; json_close_array() { :; }; json_close_object() { :; }; json_select() { :; }
    json_add_string() { printf 'LK:%s\n' "$2"; }
    eval "$(awk '/^(lte_hex_to_bands|nr_hex_to_bands|_telit_bnd_extract_group|get_lockband)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/telit.sh")"
    get_lockband
) )
printf '%s\n' "$t_get_lb" | grep -q '^AV:B66$' && printf '%s\n' "$t_get_lb" | grep -q '^LK:B71$' || { echo "FAIL: telit get_lockband missing B66/B71: $t_get_lb" >&2; exit 1; }
run_case_raw telit qualcomm '{"band_class":"LTE","lock_band":"abc"}' \
    'cmd_bnd_query() { echo "#BND: 0,22,1,2,1,0,1,0"; }; cmd_bnd_set() { echo "BAD_BND=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: telit lock_band=abc sent 0,0: $(cat "$LOG")" >&2; exit 1; }

# F3. sierra/huawei standalone NOK (no ERROR line) fails strict qmodem_at_ok -> 00
for v in sierra huawei; do
    : > "$TMPD/json.log"
    run_case_raw "$v" qualcomm '{"band_class":"LTE","lock_band":"1,3"}' \
        '_band_list_to_mask() { echo "0000000000000005"; }; cmd_band_set_custom() { printf "NOK\r\n"; }; cmd_band_reset() { echo "AT!BAND=$2" >> "'"$LOG"'"; echo OK; }'
    [ "$(cat "$LOG")" = "AT!BAND=00" ] || { echo "FAIL: $v standalone NOK false-matched OK: $(cat "$LOG")" >&2; exit 1; }
done

# F4. quectel lte 66,71 fail-closed, NR FR1 n101/n104 preserved (n257 dropped), raw_uci=0/0 and invalid band_class fail-closed
run_case_raw quectel lte '{"band_class":"LTE","lock_band":"66,71"}' \
    'cmd_qcfg_band_reset() { echo "BAD_QCFG=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: quectel lte 66,71 emitted AT: $(cat "$LOG")" >&2; exit 1; }
run_case_raw quectel qualcomm '{"band_class":"NR","lock_band":""}' \
    'uci() { echo "1/78/101/104/257"; }; cmd_qnwprefcfg_restore_band() { echo "BAD_RESTORE" >> "'"$LOG"'"; echo OK; }; cmd_qnwprefcfg_band_set() { echo "AT+QNWPREFCFG=\"$2\",$3" >> "'"$LOG"'"; echo ERROR; }'
grep -q 'nr5g_band",1:78:101:104$' "$LOG" || { echo "FAIL: quectel FR1 n101/n104 not preserved: $(cat "$LOG")" >&2; exit 1; }
run_case_raw quectel qualcomm '{"band_class":"NR","lock_band":""}' \
    'uci() { echo "0/0"; }; cmd_qnwprefcfg_restore_band() { echo "BAD_RESTORE" >> "'"$LOG"'"; echo OK; }; cmd_qnwprefcfg_band_set() { echo "BAD_SET" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: quectel raw_uci=0/0 emitted AT: $(cat "$LOG")" >&2; exit 1; }
run_case_raw quectel qualcomm '{"band_class":"BOGUS","lock_band":""}' \
    'cmd_qnwprefcfg_restore_band() { echo "BAD_RESTORE" >> "'"$LOG"'"; echo OK; }; cmd_qnwprefcfg_band_set() { echo "BAD_SET" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: quectel invalid band_class emitted AT: $(cat "$LOG")" >&2; exit 1; }

# bitmask and lockband edge-case regressions (POSIX awk nibble bitmasks, lockband edge cases, octal/glob/space guards)
# G1. Quectel helpers, BOGUS LTE, NR empty-UCI no restore_band + FR1 retry, NR "0"/"abc"/"*"/"1 3", get_lockband_nr "0/0"
q_g1=$( (
    eval "$(awk '/^(convert2band|convert2hex)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/quectel.sh")"
    printf '%s|%s|%s\n' "$(convert2band "0x1E0000000D5")" "$(convert2hex "01,1")" "$(convert2band "0x0" | wc -c | tr -d ' ')"
) )
[ "$q_g1" = "1 3 5 7 8 38 39 40 41|1|0" ] || { echo "FAIL: quectel G1 helpers: $q_g1" >&2; exit 1; }
run_case_raw quectel lte '{"band_class":"BOGUS","lock_band":"1,3"}' \
    'cmd_qcfg_band_reset() { echo "BAD_QCFG=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: quectel lte BOGUS emitted AT: $(cat "$LOG")" >&2; exit 1; }
run_case_raw quectel qualcomm '{"band_class":"NR_NSA","lock_band":""}' \
    'cmd_qnwprefcfg_restore_band() { echo "BAD_RESTORE" >> "'"$LOG"'"; echo OK; }; cmd_qnwprefcfg_band_set() { echo "AT+QNWPREFCFG=\"$2\",$3" >> "'"$LOG"'"; echo ERROR; }'
! grep -q 'BAD_RESTORE' "$LOG" || { echo "FAIL: quectel NR_NSA empty-UCI called restore_band: $(cat "$LOG")" >&2; exit 1; }
grep -q 'nsa_nr5g_band",.*257:258:260:261$' "$LOG" || { echo "FAIL: quectel NR_NSA defaults missing mmWave: $(cat "$LOG")" >&2; exit 1; }
grep -q 'nsa_nr5g_band",1:2:3:5:7:8:12:20:25:28:38:40:41:48:66:71:77:78:79$' "$LOG" || { echo "FAIL: quectel NR_NSA empty-UCI did not retry FR1: $(cat "$LOG")" >&2; exit 1; }
for q_bad in "0" "abc" "*"; do
    run_case_raw quectel qualcomm "{\"band_class\":\"NR\",\"lock_band\":\"$q_bad\"}" \
        'cmd_qnwprefcfg_band_set() { echo "BAD_SET=$3" >> "'"$LOG"'"; echo OK; }'
    [ ! -s "$LOG" ] || { echo "FAIL: quectel NR lock_band='$q_bad' emitted AT: $(cat "$LOG")" >&2; exit 1; }
done
run_case_raw quectel qualcomm '{"band_class":"NR","lock_band":"1 3"}' \
    'cmd_qnwprefcfg_band_set() { echo "AT+QNWPREFCFG=\"$2\",$3" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = 'AT+QNWPREFCFG="nr5g_band",1:3' ] || { echo "FAIL: quectel NR '1 3' mismatch: $(cat "$LOG")" >&2; exit 1; }
q_g1_nr_zero=$( (
    set +e
    uci() { echo "0/0"; }
    cmd_qnwprefcfg_band_query() { echo ""; }
    add_avalible_band_entry() { printf 'AV:%s\n' "$1"; }
    json_add_object() { :; }; json_add_array() { :; }; json_close_array() { :; }; json_close_object() { :; }; json_select() { :; }; json_add_string() { :; }
    eval "$(awk '/^(_q_sanitize_bands|get_lockband_nr)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/quectel.sh")"
    get_lockband_nr /dev/null
) )
[ -z "$q_g1_nr_zero" ] || { echo "FAIL: quectel get_lockband_nr UCI=0/0 emitted bands: $q_g1_nr_zero" >&2; exit 1; }

# G2. SIMCom helpers, octal "08", 0x0 0 bytes, BOGUS both platforms, NR "0"/"abc", LTE "1/3"
sc_g2=$( (
    eval "$(awk '/^(convert2band|convert2hex_lte|convert2hex_lte_ext|get_wcdma_band_name_lte)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/simcom.sh")"
    printf '%s|%s|%s|%s|%s\n' \
        "$(convert2hex_lte "01,1")" \
        "$(convert2hex_lte_ext "041,41,48")" \
        "$(convert2hex_lte_ext "038")" \
        "$(get_wcdma_band_name_lte "08")" \
        "$(convert2band "0x0" | wc -c | tr -d ' ')"
) )
[ "$sc_g2" = "0x1|0x8100|0x20|GSM_DCS_1800|0" ] || { echo "FAIL: simcom G2 helpers: $sc_g2" >&2; exit 1; }
for sc_plat in qualcomm lte; do
    run_case_raw simcom "$sc_plat" '{"band_class":"BOGUS","lock_band":"1,3"}' \
        'cmd_csyssel_set() { echo "BAD=$2" >> "'"$LOG"'"; echo OK; }; cmd_cnbp_set() { echo "BAD=$2" >> "'"$LOG"'"; echo OK; }'
    [ ! -s "$LOG" ] || { echo "FAIL: simcom/$sc_plat BOGUS emitted AT: $(cat "$LOG")" >&2; exit 1; }
done
for sc_bad in "0" "abc"; do
    run_case_raw simcom qualcomm "{\"band_class\":\"NR\",\"lock_band\":\"$sc_bad\"}" \
        'cmd_csyssel_set() { echo "BAD=$3" >> "'"$LOG"'"; echo OK; }'
    [ ! -s "$LOG" ] || { echo "FAIL: simcom NR lock_band='$sc_bad' emitted AT: $(cat "$LOG")" >&2; exit 1; }
done
run_case_raw simcom lte '{"band_class":"LTE","lock_band":"1/3"}' \
    'cmd_cnbp_query() { echo "+CNBP: 0x0,0x1,0x0,0"; }; cmd_cnbp_set() { echo "AT+CNBP=$2" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = "AT+CNBP=0x0000000000000000,0x0000000000000005,0x0000,0" ] || { echo "FAIL: simcom LTE '1/3' mismatch: $(cat "$LOG")" >&2; exit 1; }

# G3. Telit POSIX awk helpers, range union (1-3,10-20) -> 23 and (0-0x7F) -> 7F, 6-field #BND=?, BOGUS
t_g3=$( (
    eval "$(awk '/^(lte_bands_to_hex|nr_bands_to_hex)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/telit.sh")"
    printf '%s|%s|%s\n' "$(lte_bands_to_hex "1 1")" "$(lte_bands_to_hex "B1 b01 (")" "$(nr_bands_to_hex "78 78")"
) )
[ "$t_g3" = "1,0|1,0|0,2000" ] || { echo "FAIL: telit G3 helpers: $t_g3" >&2; exit 1; }
run_case telit qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_bnd_list_query() { echo "#BND: (0),(0),(1-3,10-20),(0-0),(0),(0),(0),(0)"; }; cmd_bnd_query() { echo "#BND: 0,22,1,0,5,0,6,0"; }; cmd_bnd_set() { echo "AT#BND=0,22,$2" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = "AT#BND=0,22,23,0,5,0,6,0" ] || { echo "FAIL: telit (1-3,10-20) unlock mismatch: $(cat "$LOG")" >&2; exit 1; }
run_case telit qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_bnd_list_query() { echo "#BND: (0),(0),(0-0x7F),(0-0)"; }; cmd_bnd_query() { echo "#BND: 0,22,1,0"; }; cmd_bnd_set() { echo "AT#BND=0,22,$2" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = "AT#BND=0,22,7F,0" ] || { echo "FAIL: telit (0-0x7F) unlock mismatch: $(cat "$LOG")" >&2; exit 1; }
t_g3_6f=$( (
    cmd_bnd_list_query() { echo "#BND: (0), (0), (1), (42), (0), (0)"; }
    cmd_bnd_query() { echo "#BND: 0,22,1,42"; }
    add_avalible_band_entry() { printf 'AV:%s\n' "$1"; }
    json_add_object() { :; }; json_add_array() { :; }; json_close_array() { :; }; json_close_object() { :; }; json_select() { :; }
    json_add_string() { printf 'LK:%s\n' "$2"; }
    eval "$(awk '/^(lte_hex_to_bands|nr_hex_to_bands|_telit_bnd_extract_group|get_lockband)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/telit.sh")"
    get_lockband
) )
printf '%s\n' "$t_g3_6f" | grep -q '^AV:B66$' && printf '%s\n' "$t_g3_6f" | grep -q '^LK:B71$' || { echo "FAIL: telit 6-field get_lockband missing B66/B71: $t_g3_6f" >&2; exit 1; }
run_case_raw telit qualcomm '{"band_class":"BOGUS","lock_band":"1,3"}' \
    'cmd_bnd_set() { echo "BAD_BND=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: telit BOGUS emitted AT: $(cat "$LOG")" >&2; exit 1; }

# 3. sierra/huawei ERROR newline preservation and sierra qmodem_select_result framing
: > "$TMPD/json.log"
run_case sierra qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_band_reset() { echo "AT!BAND=$2" >> "'"$LOG"'"; printf "AT!BAND=00\r\nERROR\r\n"; }'
grep -q '^SEL$' "$TMPD/json.log" || { echo "FAIL: sierra missing qmodem_select_result" >&2; exit 1; }
grep -q '^CLOSE$' "$TMPD/json.log" || { echo "FAIL: sierra missing json_close_object" >&2; exit 1; }
grep -q '^ERROR$' "$TMPD/json.log" || { echo "FAIL: sierra flattened ERROR line: $(cat "$TMPD/json.log")" >&2; exit 1; }

: > "$TMPD/json.log"
run_case huawei qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_band_reset() { echo "AT!BAND=$2" >> "'"$LOG"'"; printf "AT!BAND=00\r\nERROR\r\n"; }'
grep -q '^ERROR$' "$TMPD/json.log" || { echo "FAIL: huawei flattened ERROR line: $(cat "$TMPD/json.log")" >&2; exit 1; }

# vendor AT/lockband regressions
# Telit LTE query fail-closed + 6-field preserves NR tail
run_case_raw telit qualcomm '{"band_class":"LTE","lock_band":"1,3"}' \
    'cmd_bnd_query() { echo "ERROR"; }; cmd_bnd_set() { echo "BAD_BND=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: telit LTE failed query sent AT: $(cat "$LOG")" >&2; exit 1; }
run_case_raw telit qualcomm '{"band_class":"LTE","lock_band":"1,3"}' \
    'cmd_bnd_query() { echo "#BND: 0,22,1,2,1F,0"; }; cmd_bnd_set() { echo "AT#BND=0,22,$2" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = "AT#BND=0,22,5,0,1F,0" ] || { echo "FAIL: telit 6-field dropped NR tail: $(cat "$LOG")" >&2; exit 1; }

# Telit comma-only and whitespace-only rejected (only explicit "" unlocks)
run_case_raw telit qualcomm '{"band_class":"LTE","lock_band":","}' \
    'cmd_bnd_query() { echo "#BND: 0,22,1,2,1F,0"; }; cmd_bnd_set() { echo "BAD_BND=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: telit comma-only emitted AT: $(cat "$LOG")" >&2; exit 1; }
: > "$TMPD/json.log"
run_case_raw telit qualcomm '{"band_class":"LTE","lock_band":"\t"}' \
    'cmd_bnd_list_query() { echo "#BND: (0),(0),(7F),(0),(1F),(0)"; }; cmd_bnd_query() { echo "#BND: 0,22,1,0,1F,0"; }; cmd_bnd_set() { echo "BAD_BND=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: telit tab-only unlocked: $(cat "$LOG")" >&2; exit 1; }
grep -q '^BOOL:success=0$' "$TMPD/json.log" || { echo "FAIL: telit tab-only missing success=0" >&2; exit 1; }

# Quectel & SIMCom space-separated UCI bands ("1 3 78" -> 1,3,78, not 1378)
for v_sb in quectel simcom; do
    sb_out=$( (
        fn="_q_sanitize_bands"; [ "$v_sb" = "simcom" ] && fn="_sc_sanitize_bands"
        eval "$(awk -v f="$fn" '$0 ~ "^" f "\\(\\)" { p=1 } p { print } p && /^}/ { p=0 }' "$VDIR/$v_sb.sh")"
        "$fn" "1 3 78" 512 ","
    ) )
    [ "$sb_out" = "1,3,78" ] || { echo "FAIL: $v_sb UCI '1 3 78' -> '$sb_out'" >&2; exit 1; }
done

# Quectel get_lockband_lte uses +QCFG: "band" line on multi-line output
q_qcfg_out=$( (
    uci() { echo ""; }
    cmd_qcfg_band_query() { printf '+QCFG: "nwscanmode",0\r\n+QCFG: "band",0,5,0\r\nOK\r\n'; }
    add_avalible_band_entry() { :; }
    json_add_object() { :; }; json_add_array() { :; }; json_close_array() { :; }; json_close_object() { :; }
    json_add_string() { printf 'LK:%s\n' "$2"; }
    eval "$(awk '/^(_q_sanitize_bands|convert2band|get_lockband_lte)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/quectel.sh")"
    get_lockband_lte /dev/null
) | tr '\n' ' ' )
[ "$q_qcfg_out" = "LK:1 LK:3 " ] || { echo "FAIL: quectel multi-line +QCFG mismatch: '$q_qcfg_out'" >&2; exit 1; }

# SIMCom normalize_hex_width under set -e + single-field +CNBP does not clone WCDMA to LTE
sc_hex=$( (
    set -eu
    eval "$(awk '/^(normalize_hex_width)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/simcom.sh")"
    printf '%s|%s|%s\n' "$(normalize_hex_width "5" 16)" "$(normalize_hex_width "xyz" 4)" "$(normalize_hex_width "" 4)"
) )
[ "$sc_hex" = "0x0000000000000005|0x0000|0x0000" ] || { echo "FAIL: normalize_hex_width: '$sc_hex'" >&2; exit 1; }
sc_cnbp_lte=$( (
    uci() { echo ""; }
    cmd_cnbp_query() { printf '+CNBP: 0x0040000000000000\r\nOK\r\n'; }
    get_wcdma_band_name_lte() { printf 'W%s\n' "$1"; }
    add_avalible_band_entry() { :; }
    json_add_object() { printf 'OBJ:%s\n' "$1"; }; json_add_array() { printf 'ARR:%s\n' "$1"; }; json_close_array() { :; }; json_close_object() { :; }
    json_add_string() { printf 'LK:%s\n' "$2"; }
    eval "$(awk '/^(_sc_sanitize_bands|convert2band|get_lockband_lte)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/simcom.sh")"
    get_lockband_lte /dev/null
) | awk '/OBJ:LTE/{f=1} f && /LK:/{print}' )
[ -z "$sc_cnbp_lte" ] || { echo "FAIL: single-field CNBP cloned WCDMA to LTE: $sc_cnbp_lte" >&2; exit 1; }

# Gosuncn/Foxconn/Sierra POSIX awk helpers & strict checks
g_hlp=$( (
    eval "$(awk '/^(convert2hex|convert2band)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/gosuncn.sh")"
    printf '%s|%s\n' "$(convert2hex "01,1")" "$(convert2band "0x5")"
) )
[ "$g_hlp" = "1|1 3" ] || { echo "FAIL: gosuncn helpers: '$g_hlp'" >&2; exit 1; }
run_case_raw gosuncn lte '{"band_class":"NR","lock_band":"78"}' \
    'cmd_zband_set_lte() { echo "BAD=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: gosuncn LTE accepted NR: $(cat "$LOG")" >&2; exit 1; }
run_case_raw gosuncn qualcomm '{"band_class":"NR","lock_band":"01,1"}' \
    'cmd_zband_set_qualcomm() { echo "CNT=$3,B=$4" >> "'"$LOG"'"; echo OK; }'
[ "$(cat "$LOG")" = "CNT=1,B=1" ] || { echo "FAIL: gosuncn qualcomm dedup: $(cat "$LOG")" >&2; exit 1; }
for v_mask in foxconn sierra; do
    m_dedup=$( (
        eval "$(awk '/^(_band_list_to_mask)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/$v_mask.sh")"
        _band_list_to_mask "1,1"
    ) )
    [ "$m_dedup" = "0000000000000001,0000000000000000" ] || { echo "FAIL: $v_mask mask dedup: '$m_dedup'" >&2; exit 1; }
done
run_case_raw sierra qualcomm '{"band_class":"BOGUS","lock_band":"1,3"}' \
    'cmd_band_set_custom() { echo "BAD=$2" >> "'"$LOG"'"; echo OK; }; cmd_band_reset() { echo "BAD=$2" >> "'"$LOG"'"; echo OK; }'
[ ! -s "$LOG" ] || { echo "FAIL: sierra BOGUS emitted AT: $(cat "$LOG")" >&2; exit 1; }

# all-or-nothing lock_band: Quectel & SIMCom all-or-nothing reject mixed/out-of-range lock_band
for qm03_bad in "41,abc,78" "999" ","; do
    run_case_raw quectel qualcomm "{\"band_class\":\"NR\",\"lock_band\":\"$qm03_bad\"}" \
        'cmd_qnwprefcfg_band_set() { echo "BAD=$3" >> "'"$LOG"'"; echo OK; }'
    [ ! -s "$LOG" ] || { echo "FAIL: lock_band quectel NR '$qm03_bad' emitted AT: $(cat "$LOG")" >&2; exit 1; }
    run_case_raw simcom qualcomm "{\"band_class\":\"NR\",\"lock_band\":\"$qm03_bad\"}" \
        'cmd_csyssel_set() { echo "BAD=$3" >> "'"$LOG"'"; echo OK; }'
    [ ! -s "$LOG" ] || { echo "FAIL: lock_band simcom NR '$qm03_bad' emitted AT: $(cat "$LOG")" >&2; exit 1; }
done

# explicit lock_band: all 11 vendors reject missing/null/wrong-type/whitespace-only/newline-only lock_band with 0 AT writes
for v_l in quectel simcom fibocom foxconn gosuncn huawei neoway openluat sierra telit thales; do
    for bad_lb in \
        '{"band_class":"LTE"}' \
        '{"band_class":"LTE","lock_band":null}' \
        '{"band_class":"LTE","lock_band":123}' \
        '{"band_class":"LTE","lock_band":true}' \
        '{"band_class":"LTE","lock_band":"   "}' \
        '{"band_class":"LTE","lock_band":"\n"}'; do
        : > "$TMPD/json.log"
        : > "$LOG"
        (
            platform="qualcomm"
            set_lockband_command=""
            eval "$(awk '/^(qmodem_at_ok|qmodem_parse_lockband_param)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/../generic.sh")"
            cmd_qcfg_band_reset() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_qnwprefcfg_band_set() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_qnwprefcfg_restore_band() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_csyssel_set() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_cnbp_set() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_gtact_set() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_band_pref_lock() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_zband_reset_all_lte() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_zband_reset_all_qualcomm() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_zband_set_lte() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_zband_set_qualcomm() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_band_reset() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_band_set_custom() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_nwsetband_reset() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_nwsetband_set() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_openluat_band_set() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_openluat_band_query() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_bnd_set() { echo "BAD_AT" >> "$LOG"; echo OK; }
            cmd_bnd_query() { echo "BAD_AT" >> "$LOG"; echo OK; }
            eval "$(awk '/^set_lockband\(\)/{p=1} p{print} p&&/^}/{p=0}' "$VDIR/$v_l.sh")"
            rc=0
            set_lockband "$bad_lb" || rc=$?
            [ "$rc" -ne 0 ] || { echo "FAIL: explicit lock_band $v_l returned 0 for $bad_lb" >&2; exit 1; }
        )
        [ ! -s "$LOG" ] || { echo "FAIL: explicit lock_band $v_l sent AT for $bad_lb" >&2; exit 1; }
        grep -q '^BOOL:success=0$' "$TMPD/json.log" || { echo "FAIL: explicit lock_band $v_l missing success=0 for $bad_lb: $(cat "$TMPD/json.log")" >&2; exit 1; }
        grep -q 'ERROR: missing or invalid lock_band parameter' "$TMPD/json.log" || { echo "FAIL: explicit lock_band $v_l missing error text for $bad_lb" >&2; exit 1; }
    done
done
# Positive explicit "" unlock coverage for neoway & openluat (all others already covered above)
run_case neoway qualcomm '{"band_class":"LTE","lock_band":""}' \
    'cmd_nwsetband_reset() { echo "AT+NWSETBAND=0" >> "'"$LOG"'"; echo OK; }'
run_case openluat lte '{"band_class":"LTE","lock_band":""}' \
    'cmd_openluat_band_query() { echo "*BAND: 5,0,0,0,1,0,0,0"; }; cmd_openluat_band_set() { echo "AT*BAND=$2" >> "'"$LOG"'"; echo OK; }'
grep -q 'AT\*BAND=' "$LOG" || { echo "FAIL: openluat explicit empty unlock emitted no AT" >&2; exit 1; }

echo "PASS: all 11 vendors reject missing/invalid lock_band and handle explicit empty unlock properly"
EOF
sh "$TMP/test_lockband.sh" "$QM_ROOT/application/qmodem/files/usr/share/qmodem/vendor" "$TMP"

echo "=== 6. modem_monitor.sh _run_script / _curl / _ping_target ==="
cat > "$TMP/test_mon.sh" <<'EOF'
#!/bin/sh
set -eu
MON="$1"
TMPD="$2"
# Extract helper functions without running main loop
eval "$(awk '/^_is_valid_ping_target\(\)/{p=1} /^_run_script\(\)/{p=1} /^_curl\(\)/{p=1} /^_ping_target\(\)/{p=1} p{print} p&&/^}/{p=0}' "$MON")"
log() { :; }
NET_DEV="eth0"
curl() { printf 'CURL:%s\n' "$*" >> "$TMPD/curl.log"; }
ping() { printf 'PING:%s\n' "$*" >> "$TMPD/ping.log"; }
if _run_script "$TMPD/evil.sh"; then exit 1; fi
if _run_script "/usr/share/qmodem/user_scripts/../../etc/passwd"; then exit 1; fi
if _curl "file:///etc/passwd"; then exit 1; fi
if _curl "$(printf 'https://example.invalid/\rfoo')"; then exit 1; fi
if _curl "-o /tmp/x http://example.com"; then exit 1; fi
if _ping_target "-f"; then exit 1; fi
_curl "https://example.invalid/ping"
grep -q -- '--proto =http,https --proto-redir =http,https' "$TMPD/curl.log"
grep -q -- '-- https://example.invalid/ping' "$TMPD/curl.log"
_ping_target "192.0.2.1"
grep -q -- '-- 192.0.2.1' "$TMPD/ping.log"
echo "PASS: modem_monitor validates scripts, URLs, and ping targets"
EOF
sh "$TMP/test_mon.sh" "$QM_ROOT/application/qmodem_monitor/files/usr/share/qmodem/modem_monitor.sh" "$TMP"

echo "=== 7. Both sms_forward_webhook.sh reject file:// and put -- URL last ==="
mkdir -p "$TMP/wh_bin"
cat > "$TMP/wh_bin/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$WH_ARGV"
printf '%s' "${WH_HTTP_CODE:-200}"
EOF
chmod +x "$TMP/wh_bin/curl"
if ! command -v jq >/dev/null 2>&1; then
    cat > "$TMP/wh_bin/jq" <<'EOF'
#!/usr/bin/python3
import json, re, sys, urllib.parse
args = sys.argv[1:]
raw_out = False
raw_in = False
null_in = False
compact = False
exit_st = False
slurp = False
kv = {}
i = 0
while i < len(args):
    a = args[i]
    if a == "--arg":
        kv[args[i+1]] = args[i+2]; i += 2
    elif a.startswith("-") and len(a) > 1 and all(ch in "rRsnce" for ch in a[1:]):
        for ch in a[1:]:
            if ch == "r": raw_out = True
            elif ch == "R": raw_in = True
            elif ch == "s": slurp = True
            elif ch == "n": null_in = True
            elif ch == "c": compact = True
            elif ch == "e": exit_st = True
    else:
        expr = a
        i += 1
        break
    i += 1
else:
    expr = "."
inp = "" if null_in else sys.stdin.read()
if expr == ".":
    try:
        obj = json.loads(inp)
        if not exit_st: print(inp)
        sys.exit(0 if (not exit_st or (obj is not False and obj is not None)) else 1)
    except Exception:
        sys.exit(1)
if "@json | .[1:-1]" in expr:
    sys.stdout.write(json.dumps(inp, ensure_ascii=False)[1:-1])
    sys.exit(0)
m = re.fullmatch(r"\.([A-Za-z0-9_]+)(?:\s*//\s*empty)?", expr.strip())
if m:
    key = m.group(1)
    has_empty = "//" in expr
    try:
        obj = json.loads(inp)
        if key not in obj or obj[key] is None or (has_empty and obj[key] is False):
            if has_empty:
                sys.exit(1 if exit_st else 0)
            v = None
        else:
            v = obj[key]
        if exit_st and (v is False or v is None):
            sys.exit(1)
        if isinstance(v, str) and raw_out:
            print(v)
        elif v is None and raw_out:
            print("null")
        else:
            print(json.dumps(v, ensure_ascii=False, separators=(",", ":") if compact else None))
    except Exception:
        sys.exit(1)
    sys.exit(0)
if "@uri" in expr and slurp:
    sys.stdout.write(urllib.parse.quote(inp, safe=""))
    sys.exit(0)
def single_pass_replace(s, mapping):
    return re.sub(r"\{(?:SENDER|TIME|CONTENT)\}", lambda mo: mapping[mo.group(0)], s)
if 'split("{SENDER}")' in expr and "$url" in expr:
    mapping = {
        "{SENDER}": urllib.parse.quote(kv["s"], safe=""),
        "{TIME}": urllib.parse.quote(kv["t"], safe=""),
        "{CONTENT}": urllib.parse.quote(kv["c"], safe=""),
    }
    print(single_pass_replace(kv["url"], mapping))
    sys.exit(0)
if 'split("{SENDER}")' in expr and "$fmt" in expr:
    mapping = {"{SENDER}": kv["s"], "{TIME}": kv["t"], "{CONTENT}": kv["c"]}
    print(single_pass_replace(kv["fmt"], mapping))
    sys.exit(0)
if "def repl:" in expr:
    mapping = {"{SENDER}": kv["s"], "{TIME}": kv["t"], "{CONTENT}": kv["c"]}
    def repl(o):
        if isinstance(o, str):
            return single_pass_replace(o, mapping)
        if isinstance(o, list): return [repl(x) for x in o]
        if isinstance(o, dict): return {k: repl(v) for k, v in o.items()}
        return o
    print(json.dumps(repl(json.loads(inp)), ensure_ascii=False, separators=(",", ":")))
    sys.exit(0)
sys.exit(2)
EOF
    chmod +x "$TMP/wh_bin/jq"
    # Direct jq shim self-checks (0 truthy with -e, false dropped by // empty, UTF-8 @json)
    printf '0\n' | "$TMP/wh_bin/jq" -e '.' >/dev/null || fail "jq shim rejected 0 with -e"
    [ -z "$(printf '{"foo":false}\n' | "$TMP/wh_bin/jq" -r '.foo // empty')" ] || fail "jq shim kept false for // empty"
    [ "$(printf '中文' | "$TMP/wh_bin/jq" -Rrs '@json | .[1:-1]')" = "中文" ] || fail "jq shim escaped UTF-8 in @json"
fi
for wh in \
    "$QM_ROOT/application/sms_forwarder_next/files/scripts/sms_forward_webhook.sh" \
    "$QM_ROOT/application/sms_forwarder/files/usr/bin/sms_forward_webhook.sh"
do
    if PATH="$TMP/wh_bin:$PATH" WH_ARGV="$TMP/wh.argv" SMS_SENDER="000" SMS_TIME="2026-01-01" SMS_CONTENT="hi" \
        sh "$wh" '{"webhook_url":"file:///etc/passwd","request_method":"GET"}' >/dev/null 2>&1; then
        fail "$wh accepted file://"
    fi
    : > "$TMP/wh.argv"
    PATH="$TMP/wh_bin:$PATH" WH_ARGV="$TMP/wh.argv" SMS_SENDER="000" SMS_TIME="2026-01-01" SMS_CONTENT="hi" \
        sh "$wh" '{"webhook_url":"https://example.invalid/hook","request_method":"POST","headers":"X-Test: 1"}' >/dev/null 2>&1
    [ -s "$TMP/wh.argv" ] || fail "$wh did not invoke curl for valid https URL"
    tail -n 2 "$TMP/wh.argv" | tr '\n' ' ' | grep -q '^-- https://example.invalid/hook $' || fail "$wh did not place -- URL strictly last"
    grep -q -- '-H' "$TMP/wh.argv" || fail "$wh missing -H header before --"
    grep -q -- '=http,https' "$TMP/wh.argv" || fail "$wh missing --proto restriction"
    # GET + empty HEADERS + @file header rejection (NO silent skip!)
    : > "$TMP/wh.argv"
    PATH="$TMP/wh_bin:$PATH" WH_ARGV="$TMP/wh.argv" SMS_SENDER="000" SMS_TIME="2026-01-01" SMS_CONTENT="hi" \
        sh "$wh" '{"webhook_url":"https://example.invalid/hook","request_method":"GET","headers":"@/etc/passwd:x"}' >/dev/null 2>&1
    [ -s "$TMP/wh.argv" ] || fail "$wh did not invoke curl for GET @file-header test"
    ! grep -q '@/etc/passwd' "$TMP/wh.argv" || fail "$wh passed @file header to curl"
    grep -q '^https://example.invalid/hook/' "$TMP/wh.argv" || fail "$wh GET URL missing encoded payload"
    # Custom format POST and GET tests
    : > "$TMP/wh.argv"
    PATH="$TMP/wh_bin:$PATH" WH_ARGV="$TMP/wh.argv" SMS_SENDER="10086" SMS_TIME="2026-01-01" SMS_CONTENT="hello" \
        sh "$wh" '{"webhook_url":"https://example.invalid/hook","request_method":"POST","format":"{\"msg\":\"{SENDER}:{CONTENT}\"}"}' >/dev/null 2>&1
    [ -s "$TMP/wh.argv" ] || fail "$wh did not invoke curl for format POST test"
    grep -q '10086:hello' "$TMP/wh.argv" || fail "$wh format POST missing formatted payload"
    : > "$TMP/wh.argv"
    PATH="$TMP/wh_bin:$PATH" WH_ARGV="$TMP/wh.argv" SMS_SENDER="10086" SMS_TIME="2026-01-01" SMS_CONTENT="hello" \
        sh "$wh" '{"webhook_url":"https://example.invalid/hook","request_method":"GET","format":"{SENDER}-{CONTENT}"}' >/dev/null 2>&1
    [ -s "$TMP/wh.argv" ] || fail "$wh did not invoke curl for format GET test"
    grep -q '10086-hello' "$TMP/wh.argv" || fail "$wh format GET missing formatted payload"
    # Negative HTTP 500 check: must fail cleanly with zero stdout and zero URL/header/body leak
    : > "$TMP/wh.argv"
    : > "$TMP/wh.out"
    : > "$TMP/wh.err"
    if PATH="$TMP/wh_bin:$PATH" WH_HTTP_CODE=500 WH_ARGV="$TMP/wh.argv" \
        SMS_SENDER="SECRET_SENDER_10086" SMS_TIME="2026-01-01" SMS_CONTENT="SECRET_BODY_42" \
        sh "$wh" '{"webhook_url":"https://secret.example.invalid/hook?tok=SECRET_TOK","request_method":"POST","headers":"Authorization: Bearer SECRET_HDR"}' \
        >"$TMP/wh.out" 2>"$TMP/wh.err"; then
        fail "$wh succeeded on HTTP 500"
    fi
    [ ! -s "$TMP/wh.out" ] || fail "$wh wrote to stdout on HTTP 500"
    grep -q 'HTTP 500' "$TMP/wh.err" || fail "$wh did not report HTTP 500 on stderr"
    if grep -qE 'secret\.example\.invalid|SECRET_TOK|SECRET_HDR|SECRET_SENDER_10086|SECRET_BODY_42' "$TMP/wh.out" "$TMP/wh.err"; then
        fail "$wh leaked sensitive data on HTTP 500"
    fi
done
echo "PASS: webhook scripts reject file://, @file headers, and place -- URL last"

echo "=== 8. luci-app-qmodem-hc modem_sim.sh ==="
cat > "$TMP/test_hc.sh" <<'EOF'
#!/bin/sh
set -eu
SIM="$1"
TMPD="$2"
eval "$(awk '/^load_detect_config\(\)/{p=1} /^_get_netdev\(\)/{p=1} /^ping_monitor\(\)/{p=1} p{print} p&&/^}/{p=0}' "$SIM")"
debug_log() { :; }
get_first_avalible_config() { modem_config="modem0"; }
config_get() {
    local __var="$1" __sec="$2" __opt="$3"
    case "${__sec}.${__opt}" in
        main.judge_time) eval "$__var=00" ;;
        main.detect_interval) eval "$__var=00" ;;
        wan1.modem_config) eval "$__var=modem0" ;;
        wan1.ifname) eval "$__var=@alias" ;;
        wan1.device) eval "$__var=wwan0" ;;
        *) eval "$__var=" ;;
    esac
}
config_load() { [ "$1" = "qmodem_hc_sim" ] && return 0; echo "UNEXPECTED config_load $*" >&2; exit 1; }
ping() { printf '%s\n' "$*" >> "$TMPD/hc_ping.log"; return 0; }
load_detect_config
[ "$judge_time" = "5" ] || { echo "FAIL: judge_time 00 -> $judge_time" >&2; exit 1; }
[ "$detect_interval" = "10" ] || { echo "FAIL: detect_interval 00 -> $detect_interval" >&2; exit 1; }
target_modemconfig="modem0"
netdev=""
_get_netdev wan1
[ "$netdev" = "wwan0" ] || { echo "FAIL: expected wwan0, got $netdev" >&2; exit 1; }
ping_dest="-f * 192.0.2.1"
: > "$TMPD/hc_ping.log"
ping_monitor && exit 1 || true
case "$-" in *f*) echo "FAIL: set -f leaked after ping_monitor" >&2; exit 1 ;; esac
! grep -q -- '-f' "$TMPD/hc_ping.log" || { echo "FAIL: -f passed to ping" >&2; exit 1; }
grep -q -- '-I wwan0 -- 192.0.2.1' "$TMPD/hc_ping.log"
for bad_jt in 08 09 000 -5; do
    config_get() {
        local __var="$1" __sec="$2" __opt="$3"
        case "${__sec}.${__opt}" in
            main.judge_time) eval "$__var=$bad_jt" ;;
            main.detect_interval) eval "$__var=$bad_jt" ;;
            *) eval "$__var=" ;;
        esac
    }
    load_detect_config
    case "$bad_jt" in
        08) [ "$judge_time" = "8" ] && [ "$detect_interval" = "8" ] || { echo "FAIL: 08 -> $judge_time/$detect_interval" >&2; exit 1; } ;;
        09) [ "$judge_time" = "9" ] && [ "$detect_interval" = "9" ] || { echo "FAIL: 09 -> $judge_time/$detect_interval" >&2; exit 1; } ;;
        000|-5) [ "$judge_time" = "5" ] && [ "$detect_interval" = "10" ] || { echo "FAIL: $bad_jt -> $judge_time/$detect_interval" >&2; exit 1; } ;;
    esac
done
echo "PASS: modem_sim.sh judge_time=00/08/09/000/-5, noglob restore, _get_netdev, and ping_monitor hardened"
EOF
sh "$TMP/test_hc.sh" "$QM_ROOT/luci/luci-app-qmodem-hc/root/usr/share/qmodem/modem_sim.sh" "$TMP"

echo "ALL vendor and driver synthetic regression tests PASSED!"
