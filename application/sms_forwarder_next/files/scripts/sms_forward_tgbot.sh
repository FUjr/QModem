#!/bin/sh

# Telegram Bot SMS Forward Script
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

# Extract configuration using jq or manual parsing
BOT_TOKEN=$(echo "$API_CONFIG" | jq -r '.bot_token' 2>/dev/null)
CHAT_ID=$(echo "$API_CONFIG" | jq -r '.chat_id' 2>/dev/null)

# Fallback to manual parsing if jq fails
if [ -z "$BOT_TOKEN" ] || [ "$BOT_TOKEN" = "null" ]; then
    BOT_TOKEN=$(echo "$API_CONFIG" | grep -o '"bot_token":"[^"]*"' | cut -d'"' -f4)
fi

if [ -z "$CHAT_ID" ] || [ "$CHAT_ID" = "null" ]; then
    CHAT_ID=$(echo "$API_CONFIG" | grep -o '"chat_id":"[^"]*"' | cut -d'"' -f4)
fi

if [ -z "$BOT_TOKEN" ] || [ -z "$CHAT_ID" ]; then
    echo "Error: Missing required Telegram Bot configuration"
    exit 1
fi

html_escape() {
    printf '%s' "$1" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g'
}

# Prepare HTML-escaped message
ESC_SENDER=$(html_escape "$SMS_SENDER")
ESC_TIME=$(html_escape "$SMS_TIME")
ESC_CONTENT=$(html_escape "$SMS_CONTENT")
MESSAGE="QModem SMS: ($ESC_SENDER)

🕒 Time: $ESC_TIME
💬 Content: $ESC_CONTENT"

_tg_url_encode() {
    printf '%sX' "$1" | LC_ALL=C awk '
    BEGIN {
        ORS = ""
        RS = "\001"
        for (i = 0; i < 256; i++) ord[sprintf("%c", i)] = i
        data = ""
    }
    {
        if (NR > 1) data = data RS
        data = data $0
    }
    END {
        if (length(data) > 0) data = substr(data, 1, length(data) - 1)
        for (i = 1; i <= length(data); i++) {
            ch = substr(data, i, 1)
            if (ch ~ /[A-Za-z0-9._~-]/) printf "%s", ch
            else printf "%%%02X", ord[ch]
        }
    }'
}

_tg_check_ok() {
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$1" | jq -e 'type == "object" and .ok == true' >/dev/null 2>&1
    else
        printf '%s' "$1" | grep -Eq '^[[:space:]]*\{[[:space:]]*"ok"[[:space:]]*:[[:space:]]*true([[:space:]]*,|[[:space:]]*\})'
    fi
}

# Telegram API URL
TG_URL="https://api.telegram.org/bot$BOT_TOKEN/sendMessage"

# Try curl first, then wget
if command -v curl >/dev/null 2>&1; then
    # Use jq to generate JSON payload
    if command -v jq >/dev/null 2>&1; then
        JSON_PAYLOAD=$(jq -n \
            --arg chat_id "$CHAT_ID" \
            --arg text "$MESSAGE" \
            --arg parse_mode "HTML" \
            '{
                chat_id: $chat_id,
                text: $text,
                parse_mode: $parse_mode
            }')
        
        RESP=$(curl -fsS -X POST "$TG_URL" \
            -H "Content-Type: application/json" \
            --data-raw "$JSON_PAYLOAD" \
            --connect-timeout 10 \
            --max-time 30) || exit 1
        printf '%s' "$RESP"
        _tg_check_ok "$RESP" || exit 1
    else
        # Fallback to form data if jq not available (full RFC 3986 byte-level encoding)
        CHAT_ID_ENC=$(_tg_url_encode "$CHAT_ID")
        MESSAGE_ENCODED=$(_tg_url_encode "$MESSAGE")
        RESP=$(curl -fsS -X POST "$TG_URL" \
            -d "chat_id=$CHAT_ID_ENC" \
            -d "text=$MESSAGE_ENCODED" \
            -d "parse_mode=HTML" \
            --connect-timeout 10 \
            --max-time 30) || exit 1
        printf '%s' "$RESP"
        _tg_check_ok "$RESP" || exit 1
    fi
elif command -v wget >/dev/null 2>&1; then
    CHAT_ID_ENC=$(_tg_url_encode "$CHAT_ID")
    MESSAGE_ENCODED=$(_tg_url_encode "$MESSAGE")
    RESP=$(wget -qO- \
        --post-data="chat_id=$CHAT_ID_ENC&text=$MESSAGE_ENCODED&parse_mode=HTML" \
        --timeout=30 \
        "$TG_URL") || exit 1
    printf '%s' "$RESP"
    _tg_check_ok "$RESP" || exit 1
else
    echo "Error: Neither curl nor wget available"
    exit 1
fi

exit $?
