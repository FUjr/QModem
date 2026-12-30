#!/bin/sh
# APN discovery and lookup helper (zero AT+COPS= writes, cmds/*.sh wrapped).
# Keeps carrier/modem empty default attach untouched on AT/NCM/ECM/RNDIS/QMI
# unless the user selects auto_db or the driver requires a non-empty APN.

QMODEM_HOME="${QMODEM_HOME:-/usr/share/qmodem}"
. "${QMODEM_HOME}/cmds/generic.sh"

APN_DB_FILE="${QMODEM_APN_DB:-${QMODEM_HOME}/apns.json}"
APN_OVERRIDE_FILE="${QMODEM_APN_OVERRIDE:-/etc/qmodem/apn_override.json}"

_apn_json_escape()
{
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

apn_extract_imsi_plmn()
{
    local port="$1"
    local raw imsi
    raw=$(cmd_generic_cimi "$port" 2>/dev/null | tr -d '\r')
    imsi=$(printf '%s\n' "$raw" | grep -oE '[0-9]{14,15}' | head -n 1)
    if [ -z "$imsi" ]; then
        imsi=$(printf '%s\n' "$raw" | grep -oE '[0-9]{5,6}' | head -n 1)
    fi
    printf '%s' "$imsi"
}

apn_query_active_pdp()
{
    local port="$1"
    local cid="${2:-1}"
    local resp rdp_line="" dcont_line="" cand="" cand_lc=""
    # Standard 3GPP query; HiSilicon Balong may return ERROR (soft fallback to CGDCONT?).
    resp=$(cmd_cgcontrdp "$port" "$cid" 2>/dev/null | tr -d '\r')
    rdp_line=$(printf '%s\n' "$resp" | grep -E "^[[:space:]]*\+CGCONTRDP:[[:space:]]*${cid}[[:space:]]*," | head -n 1 || true)
    if [ -n "$rdp_line" ]; then
        cand=$(printf '%s' "$rdp_line" | awk -F'"' '{print $2}' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/\.[Mm][Nn][Cc][0-9]{2,3}\.[Mm][Cc][Cc][0-9]{3}(\.([Gg][Pp][Rr][Ss]|([Pp][Uu][Bb]\.)?3[Gg][Pp][Pp][Nn][Ee][Tt][Ww][Oo][Rr][Kk]\.[Oo][Rr][Gg]))?$//')
        cand_lc=$(printf '%s' "$cand" | tr 'A-Z' 'a-z')
        case "$cand_lc" in
            ""|/|n/a|na|null|nan) ;;
            *[!-]*)
                printf '%s' "$cand"
                return 0
                ;;
        esac
    fi
    resp=$(cmd_cgdcont_query "$port" 2>/dev/null | tr -d '\r')
    dcont_line=$(printf '%s\n' "$resp" | grep -E "^[[:space:]]*\+CGDCONT:[[:space:]]*${cid}[[:space:]]*," | head -n 1 || true)
    if [ -n "$dcont_line" ]; then
        cand=$(printf '%s' "$dcont_line" | awk -F'"' '{print $4}' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/\.[Mm][Nn][Cc][0-9]{2,3}\.[Mm][Cc][Cc][0-9]{3}(\.([Gg][Pp][Rr][Ss]|([Pp][Uu][Bb]\.)?3[Gg][Pp][Pp][Nn][Ee][Tt][Ww][Oo][Rr][Kk]\.[Oo][Rr][Gg]))?$//')
        cand_lc=$(printf '%s' "$cand" | tr 'A-Z' 'a-z')
        case "$cand_lc" in
            ""|/|n/a|na|null|nan) ;;
            *[!-]*)
                printf '%s' "$cand"
                return 0
                ;;
        esac
    fi
    return 1
}

apn_extract_cops_plmn()
{
    local port="$1"
    local raw plmn
    raw=$(cmd_generic_cops_query "$port" 2>/dev/null | tr -d '\r')
    plmn=$(printf '%s\n' "$raw" | awk -F',' '/\+COPS:/ {gsub(/[" ]/,"",$3); if ($3 ~ /^[0-9]{5,6}$/) {print $3; exit}}')
    printf '%s' "$plmn"
}

apn_plmn_from_imsi()
{
    local imsi="$1"
    local db_file="${2:-$APN_DB_FILE}"
    [ -n "$imsi" ] && [ "${#imsi}" -ge 5 ] || return 1
    local mcc mnc3 mnc2 rest
    mcc="${imsi%"${imsi#???}"}"
    rest="${imsi#???}"
    mnc3="${rest%"${rest#???}"}"
    mnc2="${rest%"${rest#??}"}"
    if [ -r "$db_file" ] && command -v jq >/dev/null 2>&1; then
        if jq -e --arg mcc "$mcc" --arg mnc3 "$mnc3" '(.apns.apn // []) | any(._mcc == $mcc and ._mnc == $mnc3)' "$db_file" >/dev/null 2>&1; then
            printf '%s%s\n' "$mcc" "$mnc3"
            return 0
        fi
        if jq -e --arg mcc "$mcc" --arg mnc2 "$mnc2" '(.apns.apn // []) | any(._mcc == $mcc and ._mnc == $mnc2)' "$db_file" >/dev/null 2>&1; then
            printf '%s%s\n' "$mcc" "$mnc2"
            return 0
        fi
    fi
    printf '%s%s\n' "$mcc" "$mnc2"
}

apn_lookup_db()
{
    local imsi="$1"
    local db_file="$2"
    local cops_plmn="${3:-}"
    [ -r "$db_file" ] || return 1
    local mcc="" mnc_exact="" mnc3="" mnc2="" use_cops=0
    if [ "${#cops_plmn}" -eq 5 ] || [ "${#cops_plmn}" -eq 6 ]; then
        if [ -z "$imsi" ]; then
            use_cops=1
        else
            case "$imsi" in
                "$cops_plmn"*) use_cops=1 ;;
            esac
        fi
    fi
    if [ "$use_cops" -eq 1 ]; then
        mcc="${cops_plmn%"${cops_plmn#???}"}"
        mnc_exact="${cops_plmn#???}"
    fi
    if [ -n "$imsi" ] && [ "${#imsi}" -ge 5 ]; then
        [ -z "$mcc" ] && mcc="${imsi%"${imsi#???}"}"
        local rest="${imsi#???}"
        mnc3="${rest%"${rest#???}"}"
        mnc2="${rest%"${rest#??}"}"
    elif [ "$use_cops" -eq 0 ]; then
        return 1
    fi

    if command -v jq >/dev/null 2>&1; then
        jq -r --arg mcc "$mcc" --arg mnc_exact "$mnc_exact" --arg mnc3 "$mnc3" --arg mnc2 "$mnc2" '
            (.apns.apn // []) as $list |
            def match_mnc($m):
                if $m == "" then []
                else
                    [$list[] | select(._mcc == $mcc and ._mnc == $m and ((._type // "default") | contains("default")))]
                    | (map(select((._mvno_type // "") == "")) + map(select((._mvno_type // "") != "")))
                end;
            (
                match_mnc($mnc_exact) as $me |
                if ($me | length) > 0 then $me
                else
                    match_mnc($mnc3) as $m3 |
                    if ($m3 | length) > 0 then $m3
                    else match_mnc($mnc2)
                    end
                end
            ) |
            first // empty |
            [._apn // "", ._user // "", ._password // ""] | @tsv
        ' "$db_file" 2>/dev/null
    else
        return 1
    fi
}

apn_resolve_for_modem()
{
    local port="$1"
    local cid="$2"
    local user_apn="$3"
    local driver="$4"
    local manufacturer="$5"
    local platform="$6"
    local state_file="$7"
    local auto_mode="${8:-}"

    local imsi="" cops_plmn="" plmn="" active_apn="" db_line="" db_apn="" db_user="" db_pass="" db_source=""
    local effective_apn="$user_apn" source="user" mode="explicit"
    local need_nonempty=0 adopted_db=0

    cops_plmn=$(apn_extract_cops_plmn "$port" 2>/dev/null || true)
    imsi=$(apn_extract_imsi_plmn "$port" 2>/dev/null || true)
    if [ -n "$cops_plmn" ] && [ -z "$imsi" ]; then
        plmn="$cops_plmn"
    elif [ -n "$cops_plmn" ] && case "$imsi" in "$cops_plmn"*) true ;; *) false ;; esac; then
        plmn="$cops_plmn"
    elif [ "${#imsi}" -ge 5 ]; then
        plmn=$(apn_plmn_from_imsi "$imsi" "$APN_DB_FILE" 2>/dev/null || printf '%s' "$imsi" | cut -c1-5)
    fi
    active_apn=$(apn_query_active_pdp "$port" "$cid" 2>/dev/null || true)

    case "$driver:$manufacturer:$platform" in
        mbim:*|mtk_pcie:*|*:fibocom:mediatek|*:openluat:*)
            need_nonempty=1
            ;;
    esac

    if [ -n "$cops_plmn" ] || [ -n "$imsi" ]; then
        db_line=$(apn_lookup_db "$imsi" "$APN_OVERRIDE_FILE" "$cops_plmn" 2>/dev/null || true)
        if [ -n "$db_line" ]; then
            db_source="override"
        else
            db_line=$(apn_lookup_db "$imsi" "$APN_DB_FILE" "$cops_plmn" 2>/dev/null || true)
            [ -n "$db_line" ] && db_source="apns.json"
        fi
        if [ -n "$db_line" ]; then
            db_apn=$(printf '%s' "$db_line" | awk -F'\t' '{print $1}')
            db_user=$(printf '%s' "$db_line" | awk -F'\t' '{print $2}')
            db_pass=$(printf '%s' "$db_line" | awk -F'\t' '{print $3}')
        fi
    fi

    if [ "$user_apn" = "auto_db" ] || { [ -z "$user_apn" ] && [ "$auto_mode" = "db" ]; }; then
        mode="auto_db"
        if [ -n "$db_apn" ]; then
            effective_apn="$db_apn"
            source="$db_source"
            adopted_db=1
        elif [ "$driver" = "mbim" ]; then
            effective_apn="auto"
            source="mbim_auto"
        else
            effective_apn=""
            source="unresolved"
        fi
    elif [ -z "$user_apn" ] || [ "$user_apn" = "auto" ]; then
        mode="carrier_auto"
        if [ "$need_nonempty" = "1" ]; then
            if [ -n "$active_apn" ]; then
                effective_apn="$active_apn"
                source="active_pdp"
            elif [ -n "$db_apn" ]; then
                effective_apn="$db_apn"
                source="$db_source"
                adopted_db=1
            elif [ "$driver" = "mbim" ]; then
                effective_apn="auto"
                source="mbim_auto"
            else
                effective_apn=""
                source="unresolved"
            fi
        else
            # Preserve modem/network default attach when APN is blank on AT/NCM/ECM/RNDIS/QMI.
            effective_apn=""
            source="default_attach"
        fi
    fi

    if [ -n "$state_file" ]; then
        mkdir -p "$(dirname "$state_file")" 2>/dev/null || true
        printf '{"mode":"%s","imsi_plmn":"%s","active_apn":"%s","db_matched_apn":"%s","effective_apn":"%s","source":"%s"}\n' \
            "$(_apn_json_escape "$mode")" \
            "$(_apn_json_escape "$plmn")" \
            "$(_apn_json_escape "$active_apn")" \
            "$(_apn_json_escape "$db_apn")" \
            "$(_apn_json_escape "$effective_apn")" \
            "$(_apn_json_escape "$source")" > "$state_file"
    fi

    RESOLVED_APN="$effective_apn"
    if [ "$adopted_db" = "1" ]; then
        RESOLVED_APN_USER="$db_user"
        RESOLVED_APN_PASS="$db_pass"
    else
        RESOLVED_APN_USER=""
        RESOLVED_APN_PASS=""
    fi
    RESOLVED_APN_SOURCE="$source"
    export RESOLVED_APN RESOLVED_APN_USER RESOLVED_APN_PASS RESOLVED_APN_SOURCE
}
