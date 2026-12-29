#!/bin/sh

# Webhook SMS Forward Script
# SMS_SENDER, SMS_TIME and SMS_CONTENT are supplied by the forwarder.
API_CONFIG="$1"

fail() {
    printf 'Webhook delivery failed: %s\n' "$1" >&2
    exit 1
}

config_value() {
    printf '%s' "$API_CONFIG" | jq -er --arg key "$1" '.[$key] // "" | strings' 2>/dev/null
}

# Treat SMS text literally, including ampersands and backslashes.
render_template() {
    printf '%s' "$1" | jq -Rrs '
        split("{SENDER}") | join(env.SMS_SENDER) |
        split("{TIME}") | join(env.SMS_TIME) |
        split("{CONTENT}") | join(env.SMS_CONTENT)
    ' 2>/dev/null
}

WEBHOOK_URL=$(config_value webhook_url) || fail 'invalid configuration'
[ -n "$WEBHOOK_URL" ] || fail 'missing webhook URL'
HEADERS=$(config_value headers) || fail 'invalid headers'
FORMAT=$(config_value format) || fail 'invalid format'
REQUEST_METHOD=$(config_value request_method) || fail 'invalid request method'

if [ -z "$FORMAT" ] || [ "$FORMAT" = "null" ]; then
    payload="$SMS_SENDER/$SMS_CONTENT($SMS_TIME)"
else
    payload=$(render_template "$FORMAT") || fail 'cannot format message'
    WEBHOOK_URL=$(render_template "$WEBHOOK_URL") || fail 'cannot format URL'
fi

set --
if [ "$REQUEST_METHOD" = "POST" ]; then
    set -- --data-raw "$payload" -H 'Content-Type: application/json'
else
    encoded_payload=$(printf '%s' "$payload" | jq -sRr @uri 2>/dev/null) || fail 'cannot encode message'
    WEBHOOK_URL="${WEBHOOK_URL}/${encoded_payload}"
fi
if [ -n "$HEADERS" ]; then
    set -- "$@" -H "$HEADERS"
fi

# A transfer can fail even after receiving a 2xx status. Never log the URL,
# headers, response body or curl diagnostics, which may contain private data.
http_code=$(curl -q -s --globoff --proto '=http,https' --connect-timeout 5 --max-time 20 \
    -o /dev/null -w '%{http_code}' "$@" --url "$WEBHOOK_URL" 2>/dev/null) || fail "curl error $?"

case "$http_code" in
    2[0-9][0-9]) exit 0 ;;
    [0-9][0-9][0-9]) fail "HTTP $http_code" ;;
    *) fail 'invalid HTTP status' ;;
esac
