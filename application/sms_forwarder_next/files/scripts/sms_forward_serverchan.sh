#!/bin/sh

# ServerChan SMS Forward Script (Turbo / SC3 / Max)
# Environment variables available:
# SMS_SENDER - sender phone number
# SMS_TIME - timestamp string
# SMS_CONTENT - SMS content

API_CONFIG="$1"

if [ -z "$API_CONFIG" ]; then
    echo "Error: API config not provided" >&2
    exit 1
fi

invalid_token() {
    echo "Error: Missing or invalid ServerChan token" >&2
    exit 1
}

TOKEN=$(printf '%s\n' "$API_CONFIG" | jq -er '.token | strings' 2>/dev/null) || invalid_token
# Strip only surrounding whitespace and preserve the SendKey's case.
TOKEN=${TOKEN#"${TOKEN%%[![:space:]]*}"}
TOKEN=${TOKEN%"${TOKEN##*[![:space:]]}"}

case "$TOKEN" in
    ''|*[[:space:]]*) invalid_token ;;
    scx-*-?*)
        # Max requires a positive UID of up to 20 digits and a nonempty secret.
        rest=${TOKEN#scx-}
        uid=${rest%%-*}
        case "$uid" in
            ''|0*|*[!0-9]*) invalid_token ;;
        esac
        [ "${#uid}" -le 20 ] || invalid_token
        API_URL="https://${uid}.max.ft07.com/${TOKEN}.send"
        ;;
    sctp*t*)
        rest=${TOKEN#sctp}
        uid=${rest%%t*}
        case "$uid" in
            ''|*[!0-9]*) invalid_token ;;
        esac
        API_URL="https://${uid}.push.ft07.com/send/${TOKEN}.send"
        ;;
    scx-*|sctp*) invalid_token ;;
    *) API_URL="https://sctapi.ftqq.com/${TOKEN}.send" ;;
esac

CHANNEL=$(printf '%s\n' "$API_CONFIG" | jq -r '.channel // empty' 2>/dev/null)
NOIP=$(printf '%s\n' "$API_CONFIG" | jq -r '.noip // empty' 2>/dev/null)
OPENID=$(printf '%s\n' "$API_CONFIG" | jq -r '.openid // empty' 2>/dev/null)

TITLE="QModem SMS: ($SMS_SENDER)"
DESP="**Time:** $SMS_TIME

**Sender:** $SMS_SENDER

**Content:** 
$SMS_CONTENT"

url_encode() {
    echo "$1" | sed 's/ /%20/g;s/!/%21/g;s/"/%22/g;s/#/%23/g;s/\$/%24/g;s/&/%26/g;s/'\''/%27/g;s/(/%28/g;s/)/%29/g;s/\*/%2A/g;s/+/%2B/g;s/,/%2C/g;s/-/%2D/g;s/\./%2E/g;s/\//%2F/g;s/:/%3A/g;s/;/%3B/g;s/</%3C/g;s/=/%3D/g;s/>/%3E/g;s/?/%3F/g;s/@/%40/g;s/\[/%5B/g;s/\\/%5C/g;s/\]/%5D/g;s/\^/%5E/g;s/_/%5F/g;s/`/%60/g;s/{/%7B/g;s/|/%7C/g;s/}/%7D/g;s/~/%7E/g'
}

if command -v curl >/dev/null 2>&1; then
    JSON_DATA=$(jq -n --arg title "$TITLE" --arg desp "$DESP" '
        {
            title: $title,
            desp: $desp
        }')
    [ -n "$CHANNEL" ] && JSON_DATA=$(printf '%s\n' "$JSON_DATA" | jq --arg channel "$CHANNEL" '. + {channel: $channel}')
    [ -n "$NOIP" ] && JSON_DATA=$(printf '%s\n' "$JSON_DATA" | jq --arg noip "$NOIP" '. + {noip: $noip}')
    [ -n "$OPENID" ] && JSON_DATA=$(printf '%s\n' "$JSON_DATA" | jq --arg openid "$OPENID" '. + {openid: $openid}')

    RESP=$(curl -q -s -f -X POST --proto '=http,https' --proto-redir '=http,https' \
        -H "Content-Type: application/json;charset=utf-8" \
        --data-raw "$JSON_DATA" \
        --connect-timeout 10 \
        --max-time 30 \
        -- "$API_URL" 2>/dev/null) || {
        echo "Error: ServerChan delivery failed" >&2
        exit 1
    }
    printf '%s' "$RESP" | jq -e 'type == "object" and .code == 0' >/dev/null 2>&1 || {
        echo "Error: ServerChan API rejected request" >&2
        exit 1
    }
elif command -v wget >/dev/null 2>&1; then
    ENCODED_TITLE=$(url_encode "$TITLE")
    ENCODED_DESP=$(url_encode "$DESP")

    QUERY="title=$ENCODED_TITLE&desp=$ENCODED_DESP"
    [ -n "$CHANNEL" ] && QUERY="${QUERY}&channel=$CHANNEL"
    [ -n "$NOIP" ] && QUERY="${QUERY}&noip=$NOIP"
    [ -n "$OPENID" ] && QUERY="${QUERY}&openid=$(url_encode "$OPENID")"

    RESP=$(wget -q -O- \
        --timeout=30 \
        "${API_URL}?${QUERY}" 2>/dev/null) || {
        echo "Error: ServerChan delivery failed" >&2
        exit 1
    }
    printf '%s' "$RESP" | jq -e 'type == "object" and .code == 0' >/dev/null 2>&1 || {
        echo "Error: ServerChan API rejected request" >&2
        exit 1
    }
else
    echo "Error: Neither curl nor wget available" >&2
    exit 1
fi

exit 0
