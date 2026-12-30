#!/bin/sh
# Shared by rpcd and modem_ctrl.sh; keep the existing cache names and JSON shape.
qmodem_info_cache_ttl()
{
    local _cfg="${config_section:-}" _v="${vendor:-${manufacturer:-}}" _p="${platform:-}" _ttl=""
    if [ -n "$_cfg" ] && command -v uci >/dev/null 2>&1; then
        _ttl=$(uci -q get "qmodem.${_cfg}.info_cache_ttl" 2>/dev/null || true)
    fi
    case "$_ttl" in
        ''|*[!0-9]*|0)
            if [ "$_v" = "fibocom" ] && [ "$_p" = "mediatek" ]; then
                printf '30'
            else
                printf '10'
            fi
            ;;
        *)
            printf '%s' "$_ttl"
            ;;
    esac
}

qmodem_cache_fresh()
{
    local qcache_file="$1" qcache_ttl="$2" qcache_mtime qcache_age
    [ -s "$qcache_file" ] || return 1
    qcache_mtime=$(stat -c %Y "$qcache_file" 2>/dev/null) || return 1
    qcache_age=$(( $(date +%s) - qcache_mtime ))
    [ "$qcache_age" -ge 0 ] && [ "$qcache_age" -le "$qcache_ttl" ] || return 1
    jq -e 'type == "object" and (.modem_info | type == "array")' "$qcache_file" >/dev/null 2>&1
}

qmodem_qscan_active()
{
    local _cfg="${config_section:-}" _lock
    [ -n "$_cfg" ] || return 1
    _lock="${QMODEM_QSCAN_LOCK_PREFIX:-/tmp/qmodem_qscan_}${_cfg}.lock"
    [ -e "$_lock" ] || return 1
    if ( exec 8>>"$_lock" && flock -n 8 ) 2>/dev/null; then
        return 1
    fi
    return 0
}

qmodem_cache_valid_file()
{
    local qcache_file="$1"
    [ -s "$qcache_file" ] || return 1
    jq -e 'type == "object" and (.modem_info | type == "array")' "$qcache_file" >/dev/null 2>&1
}

qmodem_serve_qscan_cache()
{
    local qcache_file="$1"
    if qmodem_cache_valid_file "$qcache_file"; then
        cat "$qcache_file"
        exit $?
    fi
    printf '%s\n' '{"modem_info":[]}'
    exit 0
}

qmodem_cached_query()
(
    local qcache_ttl="$1" qcache_file="$2" qcache_function="$3" qcache_tmp=
    if qmodem_cache_fresh "$qcache_file" "$qcache_ttl"; then
        cat "$qcache_file"
        exit $?
    fi
    if qmodem_qscan_active; then
        qmodem_serve_qscan_cache "$qcache_file"
    fi

    # Never unlink this lock: waiters must continue to use the same inode.
    # FD 7 is separate from the AT transport lock on FD 6.
    exec 7>"${qcache_file}.lock" || exit 1
    if ! flock -w 15 -x 7; then
        if qmodem_cache_valid_file "$qcache_file"; then
            cat "$qcache_file"
            exit 0
        fi
        exit 1
    fi
    # Another CLI/rpcd request may already have completed the refresh.
    if qmodem_cache_fresh "$qcache_file" "$qcache_ttl"; then
        cat "$qcache_file"
        exit $?
    fi
    if qmodem_qscan_active; then
        qmodem_serve_qscan_cache "$qcache_file"
    fi

    qcache_tmp=$(mktemp "${qcache_file}.XXXXXX") || exit 1
    trap '[ -z "$qcache_tmp" ] || rm -f "$qcache_tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    json_add_array modem_info
    "$qcache_function"
    json_close_array
    if ! json_dump > "$qcache_tmp" ||
       ! jq -e 'type == "object" and (.modem_info | type == "array")' "$qcache_tmp" >/dev/null 2>&1; then
        printf '%s\n' '{"error":"invalid modem query result"}'
        exit 1
    fi
    # Same-directory rename publishes only a complete result. Failed writes
    # leave the previous cache and its timestamp untouched.
    mv -f "$qcache_tmp" "$qcache_file" || exit 1
    qcache_tmp=
    cat "$qcache_file"
)
