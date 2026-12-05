#!/bin/sh

# ServerChan SMS Forward Script (Turbo / SC3 / Max)
# Environment variables available:
# SMS_SENDER - sender phone number
# SMS_TIME - timestamp string
# SMS_CONTENT - SMS content

# Trim leading and trailing whitespace around sendkey
trim_sendkey() {
    _val="$1"
    _tab=$(printf '\t')
    _cr=$(printf '\r')
    _nl='
'
    while [ -n "$_val" ]; do
        case "$_val" in
            " "*|"$_tab"*|"$_cr"*|"$_nl"*) _val="${_val#?}" ;;
            *) break ;;
        esac
    done
    while [ -n "$_val" ]; do
        case "$_val" in
            *" "|*"$_tab"|*"$_cr"|*"$_nl") _val="${_val%?}" ;;
            *) break ;;
        esac
    done
    printf '%s' "$_val"
}

# Resolve API endpoint from SendKey without leaking raw credentials
build_serverchan_url() {
    _key=$(trim_sendkey "$1")
    _nl='
'

    if [ -z "$_key" ]; then
        echo "Error: Missing required ServerChan token" >&2
        return 1
    fi

    case "$_key" in
        scx-*)
            # ServerChan Max (strictly case-sensitive: ^scx-([1-9][0-9]{0,19})-(.+)$)
            _rest="${_key#scx-}"
            case "$_rest" in
                *-*)
                    _uid="${_rest%%-*}"
                    _secret="${_rest#*-}"
                    ;;
                *)
                    echo "Error: Invalid ServerChan Max token format" >&2
                    return 1
                    ;;
            esac
            case "$_uid" in
                ''|0*|*[!0-9]*)
                    echo "Error: Invalid ServerChan Max token format" >&2
                    return 1
                    ;;
            esac
            if [ "${#_uid}" -lt 1 ] || [ "${#_uid}" -gt 20 ] || [ -z "$_secret" ]; then
                echo "Error: Invalid ServerChan Max token format" >&2
                return 1
            fi
            case "$_secret" in
                *"$_nl"*)
                    echo "Error: Invalid ServerChan Max token format" >&2
                    return 1
                    ;;
            esac
            printf 'https://%s.max.ft07.com/%s.send' "$_uid" "$_key"
            ;;
        sctp*)
            # ServerChan3 (strictly case-sensitive: ^sctp([0-9]+)t)
            _rest="${_key#sctp}"
            case "$_rest" in
                *t*)
                    _uid="${_rest%%t*}"
                    ;;
                *)
                    echo "Error: Invalid ServerChan3 token format" >&2
                    return 1
                    ;;
            esac
            case "$_uid" in
                ''|*[!0-9]*)
                    echo "Error: Invalid ServerChan3 token format" >&2
                    return 1
                    ;;
            esac
            printf 'https://%s.push.ft07.com/send/%s.send' "$_uid" "$_key"
            ;;
        *)
            # ServerChan Turbo
            printf 'https://sctapi.ftqq.com/%s.send' "$_key"
            ;;
    esac
}

# Parse API config from environment or config file
API_CONFIG="$1"

if [ -z "$API_CONFIG" ]; then
    echo "Error: API config not provided" >&2
    exit 1
fi

# Extract configuration using jq
TOKEN=$(printf '%s\n' "$API_CONFIG" | jq -r '.token // empty' 2>/dev/null)
CHANNEL=$(printf '%s\n' "$API_CONFIG" | jq -r '.channel // empty' 2>/dev/null)
NOIP=$(printf '%s\n' "$API_CONFIG" | jq -r '.noip // empty' 2>/dev/null)
OPENID=$(printf '%s\n' "$API_CONFIG" | jq -r '.openid // empty' 2>/dev/null)

# Build API URL with token routing (Max / SC3 / Turbo)
API_URL=$(build_serverchan_url "$TOKEN") || exit 1

# Prepare message content
TITLE="QModem SMS: ($SMS_SENDER)"
DESP="**Time:** $SMS_TIME

**Sender:** $SMS_SENDER

**Content:** 
$SMS_CONTENT"

# URL encode function for GET method
url_encode() {
    echo "$1" | sed 's/ /%20/g;s/!/%21/g;s/"/%22/g;s/#/%23/g;s/\$/%24/g;s/&/%26/g;s/'\''/%27/g;s/(/%28/g;s/)/%29/g;s/\*/%2A/g;s/+/%2B/g;s/,/%2C/g;s/-/%2D/g;s/\./%2E/g;s/\//%2F/g;s/:/%3A/g;s/;/%3B/g;s/</%3C/g;s/=/%3D/g;s/>/%3E/g;s/?/%3F/g;s/@/%40/g;s/\[/%5B/g;s/\\/%5C/g;s/\]/%5D/g;s/\^/%5E/g;s/_/%5F/g;s/`/%60/g;s/{/%7B/g;s/|/%7C/g;s/}/%7D/g;s/~/%7E/g'
}

# Try curl first, then wget
if command -v curl >/dev/null 2>&1; then
    #使用jq生成JSON_DATA
    JSON_DATA=$(jq -n --arg title "$TITLE" --arg desp "$DESP" '
        {
            title: $title,
            desp: $desp
        }')
    [ -n "$CHANNEL" ] && JSON_DATA=$(printf '%s\n' "$JSON_DATA" | jq --arg channel "$CHANNEL" '. + {channel: $channel}')
    [ -n "$NOIP" ] && JSON_DATA=$(printf '%s\n' "$JSON_DATA" | jq --arg noip "$NOIP" '. + {noip: $noip}')
    [ -n "$OPENID" ] && JSON_DATA=$(printf '%s\n' "$JSON_DATA" | jq --arg openid "$OPENID" '. + {openid: $openid}')


    curl -X POST "$API_URL" \
        -H "Content-Type: application/json;charset=utf-8" \
        -d "$JSON_DATA" \
        --connect-timeout 10 \
        --max-time 30
elif command -v wget >/dev/null 2>&1; then
    # Use GET method with URL encoding for wget
    ENCODED_TITLE=$(url_encode "$TITLE")
    ENCODED_DESP=$(url_encode "$DESP")
    
    # Build query string
    QUERY="title=$ENCODED_TITLE&desp=$ENCODED_DESP"
    [ -n "$CHANNEL" ] && QUERY="${QUERY}&channel=$CHANNEL"
    [ -n "$NOIP" ] && QUERY="${QUERY}&noip=$NOIP"
    [ -n "$OPENID" ] && QUERY="${QUERY}&openid=$(url_encode "$OPENID")"
    
    wget -O- \
        --timeout=30 \
        "${API_URL}?${QUERY}"
else
    echo "Error: Neither curl nor wget available" >&2
    exit 1
fi

exit $?
