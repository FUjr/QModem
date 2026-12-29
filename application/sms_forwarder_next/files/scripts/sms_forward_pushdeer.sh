#!/bin/sh

# PushDeer SMS Forward Script
# Environment variables available:
# SMS_SENDER - sender phone number
# SMS_TIME - timestamp string
# SMS_CONTENT - SMS content

# Parse API config from environment or config file
API_CONFIG="$1"

if [ -z "$API_CONFIG" ]; then
    echo "Error: API config not provided"
    exit 1
fi

# Extract configuration using jq with non-empty dual-key fallback
PUSH_KEY=$(printf '%s' "$API_CONFIG" | jq -r '([.pushkey, .push_key] | map(select(type == "string" and length > 0)) | first) // empty' 2>/dev/null)
ENDPOINT=$(printf '%s' "$API_CONFIG" | jq -r '([.server, .endpoint] | map(select(type == "string" and length > 0)) | first) // empty' 2>/dev/null)
ENDPOINT="${ENDPOINT%/}"

if [ -z "$PUSH_KEY" ]; then
    echo "Error: Missing required PushDeer push_key"
    exit 1
fi

# Set default endpoint if not provided
if [ -z "$ENDPOINT" ]; then
    ENDPOINT="https://api2.pushdeer.com"
fi
case "$ENDPOINT" in
    http://*|https://*) ;;
    *)
        echo "Error: Invalid PushDeer server URL"
        exit 1
        ;;
esac

# Build API URL
API_URL="${ENDPOINT}/message/push"

# Prepare message content
TEXT="QModem SMS: ($SMS_SENDER)

Time: $SMS_TIME
Content: $SMS_CONTENT"

# Try curl first (--data-urlencode handles %, newlines, and UTF-8), then wget
if command -v curl >/dev/null 2>&1; then
    RESPONSE=$(curl -sS -f -X POST "$API_URL" \
        --data-urlencode "pushkey=$PUSH_KEY" \
        --data-urlencode "text=$TEXT" \
        --data-urlencode "type=text" \
        --connect-timeout 10 \
        --max-time 30 2>&1)
    STATUS=$?
elif command -v wget >/dev/null 2>&1; then
    TEMP_FILE=$(mktemp)
    PUSH_KEY_ENC=$(printf '%s' "$PUSH_KEY" | jq -sRr @uri)
    TEXT_ENC=$(printf '%s' "$TEXT" | jq -sRr @uri)
    printf 'pushkey=%s&text=%s&type=text' "$PUSH_KEY_ENC" "$TEXT_ENC" > "$TEMP_FILE"
    RESPONSE=$(wget -q -O- \
        --post-file="$TEMP_FILE" \
        --header="Content-Type: application/x-www-form-urlencoded" \
        --timeout=30 \
        "$API_URL" 2>&1)
    STATUS=$?
    rm -f "$TEMP_FILE"
else
    echo "Error: Neither curl nor wget available"
    exit 1
fi

if [ "$STATUS" -ne 0 ]; then
    echo "Error: PushDeer HTTP request failed (rc=$STATUS): $RESPONSE"
    exit 1
fi
if ! printf '%s' "$RESPONSE" | jq -e 'type == "object" and .code == 0' >/dev/null 2>&1; then
    echo "Error: PushDeer API error: $RESPONSE"
    exit 1
fi
printf '%s\n' "$RESPONSE"
exit 0
