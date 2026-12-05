#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
SCRIPT_LEGACY="$ROOT/application/sms_forwarder/files/usr/bin/sms_forward_serverchan.sh"
SCRIPT_NEXT="$ROOT/application/sms_forwarder_next/files/scripts/sms_forward_serverchan.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT INT TERM

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# Create isolated tool directories for curl-only and wget-only test environments.
CURL_BIN="$TMP/bin_curl"
WGET_BIN="$TMP/bin_wget"
mkdir -p "$CURL_BIN" "$WGET_BIN"

for tool in sh jq sed tr printf cat rm mktemp; do
    tool_path=$(command -v "$tool" || true)
    if [ -n "$tool_path" ]; then
        ln -sf "$tool_path" "$CURL_BIN/$tool"
        ln -sf "$tool_path" "$WGET_BIN/$tool"
    fi
done

cat > "$CURL_BIN/curl" <<'EOF'
#!/bin/sh
set -eu
METHOD=""
URL=""
CONTENT_TYPE=""
DATA=""
while [ $# -gt 0 ]; do
    case "$1" in
        -X)
            METHOD="$2"
            shift 2
            ;;
        -H)
            case "$2" in
                Content-Type:*|content-type:*)
                    CONTENT_TYPE="${2#*: }"
                    ;;
            esac
            shift 2
            ;;
        -d)
            DATA="$2"
            shift 2
            ;;
        --connect-timeout|--max-time)
            shift 2
            ;;
        -*)
            shift
            ;;
        *)
            URL="$1"
            shift
            ;;
    esac
done
printf '%s\n' "$METHOD" > "$MOCK_CAPTURE_DIR/method"
printf '%s\n' "$URL" > "$MOCK_CAPTURE_DIR/url"
printf '%s\n' "$CONTENT_TYPE" > "$MOCK_CAPTURE_DIR/content_type"
printf '%s' "$DATA" > "$MOCK_CAPTURE_DIR/data"
echo '{"code":0,"message":"","data":{"pushid":"1","error":"SUCCESS","errno":0}}'
EOF
chmod +x "$CURL_BIN/curl"

cat > "$WGET_BIN/wget" <<'EOF'
#!/bin/sh
set -eu
URL=""
for arg in "$@"; do
    case "$arg" in
        http://*|https://*)
            URL="$arg"
            ;;
    esac
done
printf '%s\n' "$URL" > "$MOCK_CAPTURE_DIR/wget_url"
echo '{"code":0,"message":"","data":{"pushid":"1","error":"SUCCESS","errno":0}}'
EOF
chmod +x "$WGET_BIN/wget"

run_curl_case() {
    script="$1"
    config_json="$2"
    expected_url="$3"

    capture="$TMP/cap"
    rm -rf "$capture"
    mkdir -p "$capture"

    output=$(
        PATH="$CURL_BIN" \
        MOCK_CAPTURE_DIR="$capture" \
        SMS_SENDER="+8613800138000" \
        SMS_TIME="2026-12-05 16:00:00" \
        SMS_CONTENT="Verification code: 123456" \
        sh "$script" "$config_json" 2>&1
    ) || fail "$script failed unexpectedly for expected URL $expected_url: $output"

    [ -f "$capture/url" ] || fail "$script did not invoke curl"
    actual_url=$(cat "$capture/url")
    [ "$actual_url" = "$expected_url" ] || fail "$script URL mismatch: got '$actual_url', want '$expected_url'"

    actual_method=$(cat "$capture/method")
    [ "$actual_method" = "POST" ] || fail "$script method mismatch: got '$actual_method', want 'POST'"

    actual_ct=$(cat "$capture/content_type")
    [ "$actual_ct" = "application/json;charset=utf-8" ] || fail "$script Content-Type mismatch: got '$actual_ct'"

    jq -e '.title == "QModem SMS: (+8613800138000)"' "$capture/data" >/dev/null || fail "$script JSON title mismatch"
    jq -e '.desp | contains("Verification code: 123456")' "$capture/data" >/dev/null || fail "$script JSON desp mismatch"
}

run_invalid_case() {
    script="$1"
    token="$2"
    config_json=$(jq -n --arg token "$token" '{token: $token}')

    capture="$TMP/cap_invalid"
    rm -rf "$capture"
    mkdir -p "$capture"

    set +e
    output=$(
        PATH="$CURL_BIN" \
        MOCK_CAPTURE_DIR="$capture" \
        SMS_SENDER="+8613800138000" \
        SMS_TIME="2026-12-05 16:00:00" \
        SMS_CONTENT="Test" \
        sh "$script" "$config_json" 2>&1
    )
    rc=$?
    set -e

    [ "$rc" -ne 0 ] || fail "$script accepted invalid token (rc=0)"
    [ ! -f "$capture/url" ] || fail "$script invoked curl for invalid token (url=$(cat "$capture/url"))"

    if [ -n "$token" ]; then
        trimmed=$(printf '%s' "$token" | tr -d ' \t\r\n')
        if [ -n "$trimmed" ]; then
            case "$output" in
                *"$trimmed"*)
                    fail "$script leaked raw token in error output: $output"
                    ;;
            esac
        fi
    fi
}

run_wget_case() {
    script="$1"
    token="$2"
    expected_prefix="$3"
    config_json=$(jq -n --arg token "$token" '{token: $token}')

    capture="$TMP/cap_wget"
    rm -rf "$capture"
    mkdir -p "$capture"

    output=$(
        PATH="$WGET_BIN" \
        MOCK_CAPTURE_DIR="$capture" \
        SMS_SENDER="+8613800138000" \
        SMS_TIME="2026-12-05 16:00:00" \
        SMS_CONTENT="Hello" \
        sh "$script" "$config_json" 2>&1
    ) || fail "$script wget failed for $expected_prefix: $output"

    [ -f "$capture/wget_url" ] || fail "$script did not invoke wget"
    actual_url=$(cat "$capture/wget_url")
    case "$actual_url" in
        "${expected_prefix}?"*) ;;
        *) fail "$script wget URL mismatch: got '$actual_url', want prefix '${expected_prefix}?'" ;;
    esac
}

# Syntax check both scripts
sh -n "$SCRIPT_LEGACY" || fail "syntax check failed for $SCRIPT_LEGACY"
sh -n "$SCRIPT_NEXT" || fail "syntax check failed for $SCRIPT_NEXT"

# Verify both copies stay in sync
cmp "$SCRIPT_LEGACY" "$SCRIPT_NEXT" || fail "legacy and next ServerChan scripts diverged"

for script in "$SCRIPT_LEGACY" "$SCRIPT_NEXT"; do
    # 1. ServerChan Max (scx-) routing & strict case preservation
    run_curl_case "$script" \
        '{"token":"scx-12345-AbCdEfGhIjKlMnOpQrStUvWx"}' \
        'https://12345.max.ft07.com/scx-12345-AbCdEfGhIjKlMnOpQrStUvWx.send'

    # Whitespace trimming around sendkey
    run_curl_case "$script" \
        '{"token":"  \t scx-12345-AbCdEfGhIjKlMnOpQrStUvWx \r\n "}' \
        'https://12345.max.ft07.com/scx-12345-AbCdEfGhIjKlMnOpQrStUvWx.send'

    # Boundary UID lengths (1 digit and 20 digits) and hyphens inside secret
    run_curl_case "$script" \
        '{"token":"scx-1-a-b-C"}' \
        'https://1.max.ft07.com/scx-1-a-b-C.send'
    run_curl_case "$script" \
        '{"token":"scx-12345678901234567890-AbC"}' \
        'https://12345678901234567890.max.ft07.com/scx-12345678901234567890-AbC.send'

    # 2. ServerChan3 (sctp) routing
    run_curl_case "$script" \
        '{"token":"sctp12345tAbCdEf"}' \
        'https://12345.push.ft07.com/send/sctp12345tAbCdEf.send'
    run_curl_case "$script" \
        '{"token":"  sctp12345tAbCdEf  "}' \
        'https://12345.push.ft07.com/send/sctp12345tAbCdEf.send'

    # 3. ServerChan Turbo (SCT...) default routing + case sensitivity for uppercase SCX-
    run_curl_case "$script" \
        '{"token":"SCT12345TAbCdEf"}' \
        'https://sctapi.ftqq.com/SCT12345TAbCdEf.send'
    run_curl_case "$script" \
        '{"token":"  SCT12345TAbCdEf  "}' \
        'https://sctapi.ftqq.com/SCT12345TAbCdEf.send'
    run_curl_case "$script" \
        '{"token":"SCX-12345-AbCdEf"}' \
        'https://sctapi.ftqq.com/SCX-12345-AbCdEf.send'

    # Optional fields: omitted keys must not serialize as literal "null"
    run_curl_case "$script" \
        '{"token":"scx-12345-AbCdEfGhIjKlMnOpQrStUvWx"}' \
        'https://12345.max.ft07.com/scx-12345-AbCdEfGhIjKlMnOpQrStUvWx.send'
    jq -e 'has("channel") | not' "$TMP/cap/data" >/dev/null || fail "$script serialized omitted channel"
    jq -e 'has("noip") | not' "$TMP/cap/data" >/dev/null || fail "$script serialized omitted noip"
    jq -e 'has("openid") | not' "$TMP/cap/data" >/dev/null || fail "$script serialized omitted openid"

    # Optional fields: provided keys are forwarded
    run_curl_case "$script" \
        '{"token":"SCT12345TAbCdEf","channel":"9|66","noip":"1","openid":"oid1"}' \
        'https://sctapi.ftqq.com/SCT12345TAbCdEf.send'
    jq -e '.channel == "9|66" and .noip == "1" and .openid == "oid1"' "$TMP/cap/data" >/dev/null || fail "$script failed to forward optional fields"

    # 4. Invalid scx- keys: explicit error, no fallback to sctapi.ftqq.com, no token leak
    for bad_scx in \
        'scx-0-abc' \
        'scx-0123-abc' \
        'scx-abc-def' \
        'scx-1-' \
        'scx-1' \
        'scx-' \
        'scx-123456789012345678901-abc' \
        "$(printf 'scx-12345-abc\ndef')"; do
        run_invalid_case "$script" "$bad_scx"
    done

    # 5. Invalid sctp keys: explicit error, no fallback to sctapi.ftqq.com, no token leak
    for bad_sctp in \
        'sctp' \
        'sctptAbCdEf' \
        'sctpabc' \
        'sctp12345' \
        'sctp12345TAbCdEf'; do
        run_invalid_case "$script" "$bad_sctp"
    done

    # 6. Missing / null / whitespace-only token
    run_invalid_case "$script" ""
    run_invalid_case "$script" "   "
    capture="$TMP/cap_null"
    rm -rf "$capture"
    mkdir -p "$capture"
    set +e
    PATH="$CURL_BIN" MOCK_CAPTURE_DIR="$capture" sh "$script" '{}' >/dev/null 2>&1
    rc=$?
    set -e
    [ "$rc" -ne 0 ] || fail "$script accepted missing token"
    [ ! -f "$capture/url" ] || fail "$script invoked curl for missing token"

    # 7. wget fallback routing
    run_wget_case "$script" \
        'scx-12345-AbCdEfGhIjKlMnOpQrStUvWx' \
        'https://12345.max.ft07.com/scx-12345-AbCdEfGhIjKlMnOpQrStUvWx.send'
    run_wget_case "$script" \
        'sctp12345tAbCdEf' \
        'https://12345.push.ft07.com/send/sctp12345tAbCdEf.send'
    run_wget_case "$script" \
        'SCT12345TAbCdEf' \
        'https://sctapi.ftqq.com/SCT12345TAbCdEf.send'

    # Invalid scx- under wget-only environment must not invoke wget
    capture="$TMP/cap_wget_invalid"
    rm -rf "$capture"
    mkdir -p "$capture"
    set +e
    PATH="$WGET_BIN" MOCK_CAPTURE_DIR="$capture" sh "$script" '{"token":"scx-0-abc"}' >/dev/null 2>&1
    rc=$?
    set -e
    [ "$rc" -ne 0 ] || fail "$script wget accepted invalid scx- token"
    [ ! -f "$capture/wget_url" ] || fail "$script invoked wget for invalid scx- token"
done

echo "serverchan sms forwarder tests passed"
