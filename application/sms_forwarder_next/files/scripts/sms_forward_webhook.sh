#!/bin/sh

# Webhook SMS Forward Script
# SMS_SENDER, SMS_TIME and SMS_CONTENT are supplied by the forwarder.
API_CONFIG="$1"

fail() {
    printf 'Webhook delivery failed: %s\n' "$1" >&2
    exit 1
}

if [ -z "$API_CONFIG" ]; then
    fail 'missing API config'
fi

WEBHOOK_URL=$(printf '%s\n' "$API_CONFIG" | jq -r '.webhook_url // empty' 2>/dev/null)
HEADERS=$(printf '%s\n' "$API_CONFIG" | jq -r '.headers // empty' 2>/dev/null)
FORMAT=$(printf '%s\n' "$API_CONFIG" | jq -r '.format // empty' 2>/dev/null)
REQUEST_METHOD=$(printf '%s\n' "$API_CONFIG" | jq -r '.request_method // empty' 2>/dev/null)

# Fallback to manual parsing if jq fails
if [ -z "$WEBHOOK_URL" ]; then
    WEBHOOK_URL=$(printf '%s\n' "$API_CONFIG" | grep -o '"webhook_url":"[^"]*"' | cut -d'"' -f4)
fi

if [ -z "$WEBHOOK_URL" ]; then
    fail 'missing webhook URL'
fi

_wh_valid_http_url() {
    case "$1" in
        http://*|https://*) ;;
        *) return 1 ;;
    esac
    case "$1" in
        *[[:cntrl:]]*|*[[:space:]]*) return 1 ;;
    esac
    return 0
}

if ! _wh_valid_http_url "$WEBHOOK_URL"; then
    fail 'invalid webhook URL scheme'
fi

# Unconditionally replace URL placeholders with URI-encoded values via single-pass jq (no regex, no chained re-expansion)
WEBHOOK_URL=$(jq -rn \
    --arg url "$WEBHOOK_URL" \
    --arg s "$SMS_SENDER" \
    --arg t "$SMS_TIME" \
    --arg c "$SMS_CONTENT" \
    '$url | split("{SENDER}") | map(split("{TIME}") | map(split("{CONTENT}") | join($c | @uri)) | join($t | @uri)) | join($s | @uri)' 2>/dev/null) || fail 'cannot format URL'

# Prepare payload based on format (safe JSON-aware single-pass replacement for JSON templates)
if [ -z "$FORMAT" ]; then
    payload="$SMS_SENDER/$SMS_CONTENT($SMS_TIME)"
elif printf '%s' "$FORMAT" | jq -e . >/dev/null 2>&1; then
    payload=$(printf '%s' "$FORMAT" | jq -c \
        --arg s "$SMS_SENDER" \
        --arg t "$SMS_TIME" \
        --arg c "$SMS_CONTENT" \
        'def repl: if type == "string" then split("{SENDER}") | map(split("{TIME}") | map(split("{CONTENT}") | join($c)) | join($t)) | join($s)
                   elif type == "array" then map(repl)
                   elif type == "object" then with_entries(.value |= repl)
                   else . end;
         repl' 2>/dev/null) || fail 'cannot format message'
else
    payload=$(jq -rn \
        --arg fmt "$FORMAT" \
        --arg s "$SMS_SENDER" \
        --arg t "$SMS_TIME" \
        --arg c "$SMS_CONTENT" \
        '$fmt | split("{SENDER}") | map(split("{TIME}") | map(split("{CONTENT}") | join($c)) | join($t)) | join($s)' 2>/dev/null) || fail 'cannot format message'
fi

if [ -z "$REQUEST_METHOD" ]; then
    REQUEST_METHOD="GET"
fi

# Build POSIX-safe curl argv preserving whitespace and special chars in headers;
# --data-raw prevents @/path local file disclosure; URL is strictly last after --.
has_ct=0
if [ "$REQUEST_METHOD" = "POST" ]; then
    target_url="$WEBHOOK_URL"
    set -- -X POST --data-raw "$payload"
else
    encoded_payload=$(printf '%s' "$payload" | jq -sRr @uri 2>/dev/null) || fail 'cannot encode message'
    target_url="${WEBHOOK_URL}/${encoded_payload}"
    set --
fi

if ! _wh_valid_http_url "$target_url"; then
    fail 'invalid expanded webhook URL'
fi

if [ -n "$HEADERS" ]; then
    hdr_tmp=$(mktemp) || fail 'cannot allocate header temp file'
    printf '%s\n' "$HEADERS" > "$hdr_tmp"
    while IFS= read -r hdr_line || [ -n "$hdr_line" ]; do
        hdr_line=$(printf '%s' "$hdr_line" | tr -d '\r')
        case "$hdr_line" in
            *:*) ;;
            *) continue ;;
        esac
        hdr_trim=$(printf '%s' "$hdr_line" | sed 's/^[ \t]*//')
        case "$hdr_trim" in
            @*) continue ;;
        esac
        hdr_lower=$(printf '%s' "$hdr_trim" | tr 'A-Z' 'a-z')
        case "$hdr_lower" in
            content-type:*) has_ct=1 ;;
        esac
        set -- "$@" -H "$hdr_trim"
    done < "$hdr_tmp"
    rm -f "$hdr_tmp"
fi

if [ "$REQUEST_METHOD" = "POST" ] && [ "$has_ct" -eq 0 ]; then
    set -- "$@" -H "Content-Type: application/json"
fi

# A transfer can fail even after receiving a 2xx status. Never log the URL,
# headers, response body or curl diagnostics, which may contain private data.
http_code=$(curl -q -s --globoff --proto '=http,https' --proto-redir '=http,https' \
    --connect-timeout 5 --max-time 20 -o /dev/null -w '%{http_code}' "$@" -- "$target_url" 2>/dev/null) || fail "curl error $?"

case "$http_code" in
    2[0-9][0-9]) exit 0 ;;
    [0-9][0-9][0-9]) fail "HTTP $http_code" ;;
    *) fail 'invalid HTTP status' ;;
esac
