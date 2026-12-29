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

_wh_json_get() {
    printf '%s' "$1" | awk -v key="$2" '
    BEGIN { RS = "\001"; ORS = "" }
    {
        pat = "\"" key "\""
        pos = index($0, pat)
        if (pos == 0) exit
        s = substr($0, pos + length(pat))
        sub(/^[ \t\r\n]*:[ \t\r\n]*/, "", s)
        if (substr(s, 1, 1) != "\"") exit
        s = substr(s, 2)
        out = ""; i = 1; n = length(s)
        while (i <= n) {
            ch = substr(s, i, 1)
            if (ch == "\\") {
                i++
                if (i > n) break
                nx = substr(s, i, 1)
                if (nx == "n") out = out "\n"
                else if (nx == "r") out = out "\r"
                else if (nx == "t") out = out "\t"
                else out = out nx
            } else if (ch == "\"") {
                break
            } else {
                out = out ch
            }
            i++
        }
        printf "%s", out
    }'
}

# Extract configuration using jq or manual parsing
WEBHOOK_URL=$(printf '%s\n' "$API_CONFIG" | jq -r '.webhook_url' 2>/dev/null)
HEADERS=$(printf '%s\n' "$API_CONFIG" | jq -r '.headers' 2>/dev/null)
FORMAT=$(printf '%s\n' "$API_CONFIG" | jq -r '.format' 2>/dev/null)
REQUEST_METHOD=$(printf '%s\n' "$API_CONFIG" | jq -r '.request_method' 2>/dev/null)
# Fallback to manual parsing if jq fails (supports \", \\, \n, \r, \t)
if [ -z "$WEBHOOK_URL" ] || [ "$WEBHOOK_URL" = "null" ]; then
    WEBHOOK_URL=$(_wh_json_get "$API_CONFIG" webhook_url)
fi

if [ -z "$HEADERS" ] || [ "$HEADERS" = "null" ]; then
    HEADERS=$(_wh_json_get "$API_CONFIG" headers)
fi

if [ -z "$FORMAT" ] || [ "$FORMAT" = "null" ]; then
    FORMAT=$(_wh_json_get "$API_CONFIG" format)
fi

if [ -z "$REQUEST_METHOD" ] || [ "$REQUEST_METHOD" = "null" ]; then
    REQUEST_METHOD=$(_wh_json_get "$API_CONFIG" request_method)
fi

if [ -z "$WEBHOOK_URL" ]; then
    fail 'missing webhook URL'
fi

# Single-pass left-to-right literal placeholder substitution via ENVIRON
# (immune to backslashes, trailing \, and chained placeholder re-expansion)
_wh_replace_env() {
    printf '%sX' "$1" | awk '
    function repl_once_pass(s, s_val, t_val, c_val, out, i_s, i_t, i_c, best, best_len, best_val) {
        out = ""
        while (length(s) > 0) {
            i_s = index(s, "{SENDER}")
            i_t = index(s, "{TIME}")
            i_c = index(s, "{CONTENT}")
            best = 0
            best_len = 0
            best_val = ""
            if (i_s > 0 && (best == 0 || i_s < best)) { best = i_s; best_len = 8; best_val = s_val }
            if (i_t > 0 && (best == 0 || i_t < best)) { best = i_t; best_len = 6; best_val = t_val }
            if (i_c > 0 && (best == 0 || i_c < best)) { best = i_c; best_len = 9; best_val = c_val }
            if (best == 0) {
                out = out s
                break
            }
            out = out substr(s, 1, best - 1) best_val
            s = substr(s, best + best_len)
        }
        return out
    }
    BEGIN {
        ORS = ""
        RS = "\001"
        s_val = ENVIRON["WH_SENDER"]
        t_val = ENVIRON["WH_TIME"]
        c_val = ENVIRON["WH_CONTENT"]
        data = ""
    }
    {
        if (NR > 1) data = data RS
        data = data $0
    }
    END {
        if (length(data) > 0) data = substr(data, 1, length(data) - 1)
        printf "%s", repl_once_pass(data, s_val, t_val, c_val)
    }'
}

_wh_json_escape() {
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$1" | jq -Rrs '@json | .[1:-1]'
    else
        printf '%sX' "$1" | LC_ALL=C awk '
        BEGIN { ORS = ""; RS = "\001"; data = "" }
        {
            if (NR > 1) data = data RS
            data = data $0
        }
        END {
            if (length(data) > 0) data = substr(data, 1, length(data) - 1)
            gsub(/\\/, "\\\\", data)
            gsub(/"/, "\\\"", data)
            gsub(/\t/, "\\t", data)
            gsub(/\r/, "\\r", data)
            gsub(/\n/, "\\n", data)
            printf "%s", data
        }'
    fi
}

_wh_url_encode() {
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$1" | jq -sRr @uri
    else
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
    fi
}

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

# Always replace URL placeholders with URL-encoded values
if ! _wh_valid_http_url "$WEBHOOK_URL"; then
    fail 'invalid webhook URL scheme'
fi
WH_SENDER=$(_wh_url_encode "$SMS_SENDER") || fail 'cannot encode sender'
WH_TIME=$(_wh_url_encode "$SMS_TIME") || fail 'cannot encode time'
WH_CONTENT=$(_wh_url_encode "$SMS_CONTENT") || fail 'cannot encode content'
WEBHOOK_URL=$(WH_SENDER="$WH_SENDER" WH_TIME="$WH_TIME" WH_CONTENT="$WH_CONTENT" _wh_replace_env "$WEBHOOK_URL") || fail 'cannot format URL'

# Prepare payload based on format (strip leading whitespace before JSON detection)
if [ -z "$FORMAT" ] || [ "$FORMAT" = "null" ]; then
    payload="$SMS_SENDER/$SMS_CONTENT($SMS_TIME)"
else
    fmt_trimmed=$(printf '%s' "$FORMAT" | awk '{ sub(/^[ \t\r]+/, ""); if (length($0) > 0) { print; exit } }')
    case "$fmt_trimmed" in
        \{*|\[*)
            WH_SENDER=$(_wh_json_escape "$SMS_SENDER") || fail 'cannot escape sender'
            WH_TIME=$(_wh_json_escape "$SMS_TIME") || fail 'cannot escape time'
            WH_CONTENT=$(_wh_json_escape "$SMS_CONTENT") || fail 'cannot escape content'
            ;;
        *)
            WH_SENDER="$SMS_SENDER"
            WH_TIME="$SMS_TIME"
            WH_CONTENT="$SMS_CONTENT"
            ;;
    esac
    payload=$(WH_SENDER="$WH_SENDER" WH_TIME="$WH_TIME" WH_CONTENT="$WH_CONTENT" _wh_replace_env "$FORMAT") || fail 'cannot format message'
fi

# Prepare curl command
if [ -z "$REQUEST_METHOD" ] || [ "$REQUEST_METHOD" = "null" ]; then
    REQUEST_METHOD="GET"
fi

if [ "$REQUEST_METHOD" = "POST" ]; then
    target_url="$WEBHOOK_URL"
    set -- -X POST --data-raw "$payload"
else
    encoded_payload=$(_wh_url_encode "$payload") || fail 'cannot encode message'
    target_url="${WEBHOOK_URL}/${encoded_payload}"
    set --
fi

if ! _wh_valid_http_url "$target_url"; then
    fail 'invalid expanded webhook URL'
fi

has_ct=0
if [ -n "$HEADERS" ] && [ "$HEADERS" != "null" ]; then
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
