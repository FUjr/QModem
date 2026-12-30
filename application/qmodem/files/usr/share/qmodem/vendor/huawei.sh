#!/bin/sh
# Copyright (C) 2025 coolsnowwolf <coolsnowwolf@gmail.com>
_Vendor="huawei"
_Author="Lean"
_Maintainer="Lean <coolsnowwolf@gmail.com>"
. "${QMODEM_HOME:-/usr/share/qmodem}/generic.sh"
. "${QMODEM_HOME:-/usr/share/qmodem}/cmds/huawei.sh"
debug_subject="huawei_ctrl"

vendor_get_disabled_features(){
    case "$platform" in
        "hisilicon")
            ;;
        *)
            json_add_string "" "LockBand"
            json_add_string "" "NeighborCell"
            ;;
    esac
}

_huawei_at_ok()
{
    printf '%s\n' "$1" | tr -d '\r' | grep -qE '^[[:space:]]*OK[[:space:]]*$' || return 1
    printf '%s\n' "$1" | tr -d '\r' | grep -qE '(\+CME ERROR:|\+CMS ERROR:|COMMAND NOT SUPPORT|^[[:space:]]*ERROR[[:space:]]*$)' && return 1
    return 0
}

_huawei_static_cache_dir()
{
    local sec="${config_section:-}"
    case "$sec" in
        ''|*[!A-Za-z0-9_-]*) return 1 ;;
    esac
    printf '/tmp/qmodem_huawei_static_%s' "$sec"
}

_huawei_static_cache_prepare()
{
    local slot="$1"
    local dir now ts old_slot
    dir=$(_huawei_static_cache_dir) || return 1
    now=$(date +%s 2>/dev/null || printf '0')
    if [ -d "$dir" ]; then
        ts=$(cat "$dir/.ts" 2>/dev/null || printf '0')
        old_slot=$(cat "$dir/.slot" 2>/dev/null || printf '')
        case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
        if [ "$old_slot" != "$slot" ] || [ "$now" -lt "$ts" ] || [ $((now - ts)) -ge 300 ]; then
            rm -rf "$dir"
        fi
    fi
    if [ ! -d "$dir" ]; then
        mkdir -p "$dir" 2>/dev/null || return 1
        printf '%s' "$now" > "$dir/.ts"
        printf '%s' "$slot" > "$dir/.slot"
    fi
    printf '%s' "$dir"
}

_huawei_static_cache_get()
{
    local dir="$1" key="$2"
    [ -n "$dir" ] && [ -f "$dir/$key" ] && cat "$dir/$key" 2>/dev/null
}

_huawei_static_cache_set()
{
    local dir="$1" key="$2" val="$3"
    [ -n "$dir" ] && [ -n "$val" ] && printf '%s' "$val" > "$dir/$key" 2>/dev/null || true
}

_huawei_hex_mask_to_bands()
{
    local h
    h=$(printf '%s' "$1" | tr -d ' \r\t"' | tr 'a-f' 'A-F')
    case "$h" in
        ''|*[!0-9A-F]*) return 1 ;;
    esac
    printf '%s\n' "$h" | awk '
        {
            s = $0
            len = length(s)
            out = ""
            for (i = len; i >= 1; i--) {
                c = substr(s, i, 1)
                v = index("0123456789ABCDEF", c) - 1
                base = (len - i) * 4
                for (b = 0; b < 4; b++) {
                    bit = int(v / (2 ^ b)) % 2
                    if (bit == 1) {
                        out = (out == "" ? "" : out " ") (base + b + 1)
                    }
                }
            }
            print out
        }
    '
}

_huawei_bands_to_hex_mask()
{
    printf '%s\n' "$1" | tr ',' ' ' | awk '
        {
            max_n = 0
            for (i = 1; i <= NF; i++) {
                if ($i !~ /^[0-9]+$/) continue
                b = $i + 0
                if (b >= 1 && b <= 256) {
                    idx = int((b - 1) / 4)
                    off = (b - 1) % 4
                    nib[idx] = nib[idx] + 0
                    bit = 2 ^ off
                    if (int(nib[idx] / bit) % 2 == 0) {
                        nib[idx] += bit
                    }
                    if (idx + 1 > max_n) max_n = idx + 1
                }
            }
            if (max_n == 0) {
                print "0"
                exit
            }
            hex = "0123456789ABCDEF"
            out = ""
            for (j = max_n - 1; j >= 0; j--) {
                out = out substr(hex, nib[j] + 1, 1)
            }
            print out
        }
    '
}

_huawei_hex_u64_to_dec()
{
    local h
    h=$(printf '%s' "$1" | tr -d ' \r\t' | tr 'a-f' 'A-F')
    case "$h" in
        ''|*[!0-9A-F]*) return 1 ;;
    esac
    [ "${#h}" -le 16 ] || return 1
    printf '%u' "0x$h" 2>/dev/null
}

_huawei_parse_syscfgex_current()
{
    local line
    line=$(cmd_syscfgex_query "$at_port" 2>/dev/null | tr -d '\r' | grep '\^SYSCFGEX:' | head -n 1 | sed 's/.*\^SYSCFGEX:[[:space:]]*//')
    SYSCFG_ACQ=""
    SYSCFG_GWBAND="2000000680380"
    SYSCFG_ROAM="1"
    SYSCFG_SRVDOMAIN="2"
    SYSCFG_LTEBAND="7FFFFFFFFFFFFFFF"
    [ -n "$line" ] || return 1
    SYSCFG_ACQ=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t"]/,"",$1); print $1}')
    local gw roam srv lte
    gw=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t"]/,"",$2); print $2}')
    roam=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t"]/,"",$3); print $3}')
    srv=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t"]/,"",$4); print $4}')
    lte=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t"]/,"",$5); print $5}')
    [ -n "$gw" ] && SYSCFG_GWBAND="$gw"
    [ -n "$roam" ] && SYSCFG_ROAM="$roam"
    [ -n "$srv" ] && SYSCFG_SRVDOMAIN="$srv"
    [ -n "$lte" ] && SYSCFG_LTEBAND="$lte"
    return 0
}

_huawei_first_value_line()
{
    tr -d '\r' | sed -n '
        s/^[[:space:]]*//
        s/[[:space:]]*$//
        /^$/d
        /^AT/d
        /^OK$/d
        /^ERROR$/d
        /^+CME ERROR:/d
        /^+CMS ERROR:/d
        /^COMMAND NOT SUPPORT$/d
        p
    ' | head -n 1
}

_huawei_earfcn_to_lte_band()
{
    local e="$1"
    case "$e" in ''|*[!0-9]*) return 1 ;; esac
    if   [ "$e" -ge 0     ] && [ "$e" -le 599   ]; then echo 1
    elif [ "$e" -ge 600   ] && [ "$e" -le 1199  ]; then echo 2
    elif [ "$e" -ge 1200  ] && [ "$e" -le 1949  ]; then echo 3
    elif [ "$e" -ge 1950  ] && [ "$e" -le 2399  ]; then echo 4
    elif [ "$e" -ge 2400  ] && [ "$e" -le 2649  ]; then echo 5
    elif [ "$e" -ge 2750  ] && [ "$e" -le 3449  ]; then echo 7
    elif [ "$e" -ge 3450  ] && [ "$e" -le 3799  ]; then echo 8
    elif [ "$e" -ge 5010  ] && [ "$e" -le 5179  ]; then echo 12
    elif [ "$e" -ge 5180  ] && [ "$e" -le 5279  ]; then echo 13
    elif [ "$e" -ge 5730  ] && [ "$e" -le 5849  ]; then echo 17
    elif [ "$e" -ge 5850  ] && [ "$e" -le 5999  ]; then echo 18
    elif [ "$e" -ge 6000  ] && [ "$e" -le 6149  ]; then echo 19
    elif [ "$e" -ge 6150  ] && [ "$e" -le 6449  ]; then echo 20
    elif [ "$e" -ge 8040  ] && [ "$e" -le 8689  ]; then echo 25
    elif [ "$e" -ge 8690  ] && [ "$e" -le 9039  ]; then echo 26
    elif [ "$e" -ge 9210  ] && [ "$e" -le 9659  ]; then echo 28
    elif [ "$e" -ge 9920  ] && [ "$e" -le 10359 ]; then echo 32
    elif [ "$e" -ge 36200 ] && [ "$e" -le 36349 ]; then echo 34
    elif [ "$e" -ge 37750 ] && [ "$e" -le 38249 ]; then echo 38
    elif [ "$e" -ge 38250 ] && [ "$e" -le 38649 ]; then echo 39
    elif [ "$e" -ge 38650 ] && [ "$e" -le 39649 ]; then echo 40
    elif [ "$e" -ge 39650 ] && [ "$e" -le 41589 ]; then echo 41
    elif [ "$e" -ge 41590 ] && [ "$e" -le 43589 ]; then echo 42
    elif [ "$e" -ge 43590 ] && [ "$e" -le 45589 ]; then echo 43
    elif [ "$e" -ge 66436 ] && [ "$e" -le 67335 ]; then echo 66
    elif [ "$e" -ge 68586 ] && [ "$e" -le 68935 ]; then echo 71
    else return 1
    fi
}

_huawei_parse_syscfgex_supported_lte()
{
    local out masks m mb all_bands="" bands=""
    out=$(cmd_syscfgex_test "$at_port" 2>/dev/null | tr -d '\r' | grep '\^SYSCFGEX:' | head -n 1)
    if [ -n "$out" ]; then
        masks=$(printf '%s\n' "$out" | awk '
        {
            s = $0
            sub(/^.*\^SYSCFGEX:[ \t]*/, "", s)
            # Split top-level comma-separated fields at paren depth 0 outside quotes
            depth = 0; inq = 0; fidx = 1; cur = ""
            n = length(s)
            for (i = 1; i <= n; i++) {
                ch = substr(s, i, 1)
                if (ch == "\"") inq = !inq
                else if (!inq && ch == "(") depth++
                else if (!inq && ch == ")" && depth > 0) depth--
                if (!inq && depth == 0 && ch == ",") {
                    fields[fidx++] = cur
                    cur = ""
                } else {
                    cur = cur ch
                }
            }
            fields[fidx] = cur
            f5 = fields[5]
            if (f5 == "") exit 0
            # Scan every tuple starting with ([0-9A-Fa-f]{1,64}[,)] inside field #5 only
            len = length(f5)
            inq = 0
            for (i = 1; i <= len; i++) {
                ch = substr(f5, i, 1)
                if (ch == "\"") { inq = !inq; continue }
                if (inq || ch != "(") continue
                rest = substr(f5, i + 1)
                if (match(rest, /^[0-9A-Fa-f]{1,64}[,)]/)) {
                    tok = substr(rest, 1, RLENGTH)
                    hex = substr(tok, 1, length(tok) - 1)
                    # Collect body up to matching closing paren outside quotes
                    body = ""
                    tlen = length(rest)
                    tinq = 0
                    for (j = 1; j <= tlen; j++) {
                        tc = substr(rest, j, 1)
                        if (tc == "\"") tinq = !tinq
                        else if (!tinq && tc == ")") break
                        body = body tc
                    }
                    if (toupper(hex) == "7FFFFFFFFFFFFFFF") continue
                    if (tolower(body) ~ /all bands|no change/) continue
                    print hex
                }
            }
        }')
        for m in $masks; do
            mb=$(_huawei_hex_mask_to_bands "$m" 2>/dev/null || true)
            [ -n "$mb" ] && all_bands="${all_bands:+$all_bands }$mb"
        done
        if [ -n "$all_bands" ]; then
            bands=$(printf '%s\n' "$all_bands" | tr ' ' '\n' | awk '/^[0-9]+$/ && !seen[$0]++' | sort -n | tr '\n' ' ' | sed 's/[[:space:]]*$//')
        fi
    fi
    if [ -z "$bands" ]; then
        local uci_bands=""
        [ -n "$config_section" ] && uci_bands=$(uci -q get "qmodem.${config_section}.lte_band" 2>/dev/null || true)
        [ -n "$uci_bands" ] && [ "$uci_bands" != "0" ] || uci_bands="1/3/5/8/34/38/39/40/41"
        bands=$(printf '%s' "$uci_bands" | tr '/,' '  ')
    fi
    printf '%s' "$bands"
}

_huawei_uci_nr_bands()
{
    local sa="" nsa="" merged="" b
    if [ -n "$config_section" ]; then
        sa=$(uci -q get "qmodem.${config_section}.sa_band" 2>/dev/null || true)
        nsa=$(uci -q get "qmodem.${config_section}.nsa_band" 2>/dev/null || true)
    fi
    if [ "$sa" = "0" ] && [ "$nsa" = "0" ]; then
        return 1
    fi
    if [ -z "$sa" ] && [ -z "$nsa" ]; then
        printf '1 28 41 78 79'
        return 0
    fi
    for b in $(printf '%s %s' "$sa" "$nsa" | tr '/,' '  '); do
        case "$b" in ''|0|*[!0-9]*) continue ;; esac
        case " $merged " in
            *" $b "*) ;;
            *) merged="${merged:+$merged }$b" ;;
        esac
    done
    [ -n "$merged" ] || return 1
    printf '%s' "$merged" | tr ' ' '\n' | sort -n | tr '\n' ' ' | sed 's/[[:space:]]*$//'
}

_huawei_query_c5goption()
{
    local line
    line=$(cmd_c5goption_query "$at_port" 2>/dev/null | tr -d '\r' | grep '\^C5GOPTION:' | head -n 1 | sed 's/.*\^C5GOPTION:[[:space:]]*//')
    C5G_SUPPORTED=0
    C5G_SA=""
    C5G_NSA=""
    C5G_MODE=""
    [ -n "$line" ] || return 1
    C5G_SA=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')
    C5G_NSA=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$2); print $2}')
    C5G_MODE=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$3); print $3}')
    case "$C5G_SA:$C5G_NSA" in
        [01]:[0-3]) C5G_SUPPORTED=1; return 0 ;;
    esac
    return 1
}

_huawei_is_tdd_band()
{
    local rat="$1" band="$2"
    case "$rat:$band" in
        LTE:33|LTE:34|LTE:35|LTE:36|LTE:37|LTE:38|LTE:39|LTE:40|LTE:41|LTE:42|LTE:43|LTE:46|LTE:48) return 0 ;;
        NR:34|NR:38|NR:39|NR:40|NR:41|NR:46|NR:48|NR:50|NR:51|NR:53|NR:77|NR:78|NR:79|NR:90) return 0 ;;
    esac
    return 1
}

_huawei_parse_freqlock()
{
    local raw="$1" prefix="$2"
    FREQLOCK_MODE="0"
    FREQLOCK_NV=""
    FREQLOCK_COUNT=""
    FREQLOCK_PARAMS=""
    [ -n "$raw" ] || return 1
    local cleaned l1 l2 l3
    cleaned=$(printf '%s\n' "$raw" | tr -d '\r' | sed -n "/\^${prefix}:/,\$p" | sed '/^[[:space:]]*OK[[:space:]]*$/d; /^[[:space:]]*ERROR[[:space:]]*$/d; /^+CME ERROR:/d; /^+CMS ERROR:/d; /^[[:space:]]*$/d')
    [ -n "$cleaned" ] || return 1
    l1=$(printf '%s\n' "$cleaned" | sed -n '1p' | sed "s/.*\^${prefix}:[[:space:]]*//")
    FREQLOCK_MODE=$(printf '%s' "$l1" | awk -F',' '{gsub(/[ \t"]/,"",$1); print $1}')
    case "$FREQLOCK_MODE" in
        0|'') FREQLOCK_MODE="0"; return 0 ;;
    esac
    l2=$(printf '%s\n' "$cleaned" | sed -n '2p')
    l3=$(printf '%s\n' "$cleaned" | sed -n '3,$p' | tr '\n' ',' | sed 's/"//g; s/,,*/,/g; s/^,//; s/,$//')
    if [ -n "$l2" ] && [ -n "$l3" ]; then
        FREQLOCK_NV=$(printf '%s' "$l2" | awk -F',' '{gsub(/[ \t"]/,"",$1); print $1}')
        FREQLOCK_COUNT=$(printf '%s' "$l2" | awk -F',' '{gsub(/[ \t"]/,"",$2); print $2}')
        FREQLOCK_PARAMS=$(printf '%s' "$l3" | sed 's/[ \t"]//g; s/,,*/,/g; s/^,//; s/,$//')
    elif [ -n "$l2" ]; then
        local l1_fields l2_clean
        l1_fields=$(printf '%s' "$l1" | awk -F',' '{print NF}')
        l2_clean=$(printf '%s' "$l2" | sed 's/[ \t"]//g; s/,,*/,/g; s/^,//; s/,$//')
        if [ "${l1_fields:-0}" -ge 3 ]; then
            FREQLOCK_NV=$(printf '%s\n' "$l1" | awk -F',' '{gsub(/[ \t"]/,"",$2); print $2}')
            FREQLOCK_COUNT=$(printf '%s\n' "$l1" | awk -F',' '{gsub(/[ \t"]/,"",$3); print $3}')
            FREQLOCK_PARAMS="$l2_clean"
        else
            FREQLOCK_NV=$(printf '%s' "$l2_clean" | awk -F',' '{print $1}')
            FREQLOCK_COUNT=$(printf '%s' "$l2_clean" | awk -F',' '{print $2}')
            FREQLOCK_PARAMS=$(printf '%s' "$l2_clean" | awk -F',' '{
                out=""
                for (i=3; i<=NF; i++) {
                    if ($i != "") out = (out == "" ? $i : out "," $i)
                }
                print out
            }')
        fi
    else
        FREQLOCK_NV=$(printf '%s\n' "$l1" | awk -F',' '{gsub(/[ \t"]/,"",$2); print $2}')
        FREQLOCK_COUNT=$(printf '%s\n' "$l1" | awk -F',' '{gsub(/[ \t"]/,"",$3); print $3}')
        FREQLOCK_PARAMS=$(printf '%s\n' "$l1" | awk -F',' '{
            out=""
            for (i=4; i<=NF; i++) {
                gsub(/[ \t"]/, "", $i)
                if ($i != "") out = (out == "" ? $i : out "," $i)
            }
            print out
        }')
    fi
    return 0
}

_huawei_nrarfcn_to_nr_band()
{
    local arfcn="$1" serving_arfcn="${2:-}" serving_band="${3:-}"
    case "$arfcn" in ''|*[!0-9]*) return 1 ;; esac
    local candidates="" supported="" matched="" mcount=0 b
    [ "$arfcn" -ge 123400 ] && [ "$arfcn" -le 130400 ] && candidates="${candidates:+$candidates }71"
    [ "$arfcn" -ge 151600 ] && [ "$arfcn" -le 160600 ] && candidates="${candidates:+$candidates }28"
    [ "$arfcn" -ge 158200 ] && [ "$arfcn" -le 164200 ] && candidates="${candidates:+$candidates }20"
    [ "$arfcn" -ge 171800 ] && [ "$arfcn" -le 178800 ] && candidates="${candidates:+$candidates }26"
    [ "$arfcn" -ge 173800 ] && [ "$arfcn" -le 178800 ] && candidates="${candidates:+$candidates }5"
    [ "$arfcn" -ge 185000 ] && [ "$arfcn" -le 192000 ] && candidates="${candidates:+$candidates }8"
    [ "$arfcn" -ge 361000 ] && [ "$arfcn" -le 376000 ] && candidates="${candidates:+$candidates }3"
    [ "$arfcn" -ge 422000 ] && [ "$arfcn" -le 434000 ] && candidates="${candidates:+$candidates }1"
    [ "$arfcn" -ge 422000 ] && [ "$arfcn" -le 440000 ] && candidates="${candidates:+$candidates }65 66"
    [ "$arfcn" -ge 499200 ] && [ "$arfcn" -le 537999 ] && candidates="${candidates:+$candidates }41 90"
    [ "$arfcn" -ge 514000 ] && [ "$arfcn" -le 524000 ] && candidates="${candidates:+$candidates }38"
    [ "$arfcn" -ge 524000 ] && [ "$arfcn" -le 538000 ] && candidates="${candidates:+$candidates }7"
    [ "$arfcn" -ge 620000 ] && [ "$arfcn" -le 653333 ] && candidates="${candidates:+$candidates }78"
    [ "$arfcn" -ge 620000 ] && [ "$arfcn" -le 680000 ] && candidates="${candidates:+$candidates }77"
    [ "$arfcn" -ge 693334 ] && [ "$arfcn" -le 733333 ] && candidates="${candidates:+$candidates }79"
    [ -n "$candidates" ] || return 1

    supported=$(_huawei_uci_nr_bands 2>/dev/null || true)
    if [ -z "$supported" ]; then
        case "$candidates" in
            *' '*) ;;
            *)
                printf '%s' "$candidates"
                return 0
                ;;
        esac
    fi
    local old_ifs="${IFS-}" had_ifs="${IFS+1}"
    IFS=' '
    if [ -n "$supported" ]; then
        for b in $candidates; do
            case " $supported " in
                *" $b "*)
                    matched="${matched:+$matched }$b"
                    mcount=$((mcount + 1))
                    ;;
            esac
        done
    fi
    if [ "$mcount" -eq 1 ]; then
        if [ -n "$had_ifs" ]; then IFS="$old_ifs"; else unset IFS; fi
        printf '%s' "$matched"
        return 0
    fi
    if [ -n "$serving_arfcn" ] && [ "$serving_arfcn" = "$arfcn" ] && [ -n "$serving_band" ]; then
        for b in $candidates; do
            if [ "$b" = "$serving_band" ]; then
                if [ -n "$had_ifs" ]; then IFS="$old_ifs"; else unset IFS; fi
                printf '%s' "$b"
                return 0
            fi
        done
    fi
    if [ -n "$had_ifs" ]; then IFS="$old_ifs"; else unset IFS; fi
    return 1
}

_huawei_nr_default_scs()
{
    local band="$1"
    band=$(printf '%s' "$band" | sed 's/^[[:space:]]*[NnBb]//; s/[[:space:]]*$//')
    case "$band" in
        1|3|5|7|8|20|26|28|65|66|71) printf '0' ;;
        41|77|78|79|90) printf '1' ;;
        *) printf '1' ;;
    esac
}

get_imei(){
    local slot dir imei=""
    if [ "$platform" = "hisilicon" ]; then
        slot=$(_huawei_query_sim_slot)
        dir=$(_huawei_static_cache_prepare "$slot" 2>/dev/null || true)
        imei=$(_huawei_static_cache_get "$dir" "cgsn" 2>/dev/null || true)
    fi
    if [ -z "$imei" ]; then
        imei=$(cmd_cgsn "$at_port" | grep -o '[0-9]\{15\}' | head -n 1)
        [ -n "$dir" ] && [ -n "$imei" ] && _huawei_static_cache_set "$dir" "cgsn" "$imei"
    fi
    json_add_string imei "$imei"
}

set_imei(){
    local imei="$1" res
    res=$(cmd_phynum_set_imei "$at_port" "$imei")
    qmodem_select_result
    if _huawei_at_ok "$res"; then
        json_add_boolean "success" 1
    else
        json_add_boolean "success" 0
    fi
    json_add_string "status" "$res"
    json_add_string "set_imei" "$res"
    json_close_object
    local dir
    dir=$(_huawei_static_cache_dir 2>/dev/null || true)
    [ -n "$dir" ] && rm -f "$dir/cgsn"
}

get_mode(){
    local cfg line mode_num="" mode=""
    cfg=$(cmd_setmode_query "$at_port" 2>/dev/null)
    line=$(printf '%s\n' "$cfg" | tr -d '\r' | grep -i '\^SETMODE:' | head -n 1)
    if [ -n "$line" ]; then
        mode_num=$(printf '%s\n' "$line" | sed 's/.*[Ss][Ee][Tt][Mm][Oo][Dd][Ee]:[[:space:]]*//' | awk -F',' '{gsub(/[^0-9]/,"",$1); print $1}')
    else
        line=$(printf '%s\n' "$cfg" | _huawei_first_value_line)
        mode_num=$(printf '%s\n' "$line" | awk -F',' '{gsub(/[^0-9]/,"",$1); print $1}')
    fi

    case "$platform" in
        "unisoc")
            case "$mode_num" in
                "0") mode="rndis" ;;
                "1") mode="ecm" ;;
                "2") mode="ncm" ;;
                *) mode="rndis" ;;
            esac
            ;;
        *)
            case "$mode_num" in
                "0"|"2") mode="ecm" ;;
                "1"|"3"|"4"|"5"|"50") mode="ncm" ;;
                "6") mode="rndis" ;;
                "7") mode="mbim" ;;
                "8") mode="ppp" ;;
                *) mode="rndis" ;;
            esac
            ;;
    esac

    available_modes=$(uci -q get qmodem.$config_section.modes)
    json_add_object "mode"
    for available_mode in $available_modes; do
        if [ "$mode" = "$available_mode" ]; then
            json_add_string "$available_mode" "1"
        else
            json_add_string "$available_mode" "0"
        fi
    done
    json_close_object
}

set_mode(){
    local mode="$1"
    local mode_num="" res
    case "$platform" in
        "unisoc")
            case "$mode" in
                "rndis") mode_num="0" ;;
                "ecm") mode_num="1" ;;
                "ncm") mode_num="2" ;;
            esac
            ;;
        *)
            case "$mode" in
                "ecm") mode_num="0" ;;
                "ncm") mode_num="4" ;;
                "rndis") mode_num="6" ;;
                "mbim") mode_num="7" ;;
            esac
            ;;
    esac

    if [ -z "$mode_num" ]; then
        qmodem_select_result
        json_add_boolean "success" 0
        json_add_string "mode" "$mode"
        json_add_string "status" "unsupported mode: $mode"
        json_close_object
        return 1
    fi

    res=$(cmd_setmode_set "$at_port" "$mode_num")
    qmodem_select_result
    if _huawei_at_ok "$res"; then
        json_add_boolean "success" 1
    else
        json_add_boolean "success" 0
    fi
    json_add_string "mode" "$mode"
    json_add_string "status" "$res"
    json_add_string "cmd_result" "$res at $at_port AT^SETMODE=${mode_num}"
    json_close_object
}

get_scs()
{
    local raw scs=""
    raw=$(printf '%s' "${1:-}" | tr -d ' \t\r\n')
    case "$raw" in
        "0") scs="15" ;;
        "1") scs="30" ;;
        "2") scs="60" ;;
        "3") scs="120" ;;
        "4") scs="240" ;;
        "5") scs="480" ;;
        "6") scs="960" ;;
        *) scs="" ;;
    esac
    echo "$scs"
}

get_network_prefer(){
    local network_type_num="00"
    if _huawei_parse_syscfgex_current; then
        network_type_num="$SYSCFG_ACQ"
    fi

    local network_prefer_3g="0"
    local network_prefer_4g="0"
    local network_prefer_5g="0"

    case "$network_type_num" in
        *00*|"")
            network_prefer_3g="1"
            network_prefer_4g="1"
            network_prefer_5g="1"
            ;;
        *)
            case "$network_type_num" in *02*) network_prefer_3g="1" ;; esac
            case "$network_type_num" in *03*) network_prefer_4g="1" ;; esac
            case "$network_type_num" in *08*) network_prefer_5g="1" ;; esac
            ;;
    esac

    json_add_object "network_prefer"
    json_add_string "3G" "$network_prefer_3g"
    json_add_string "4G" "$network_prefer_4g"
    if [ "$platform" = "hisilicon" ] && _huawei_query_c5goption; then
        local prefer_sa="0" prefer_nsa="0"
        if [ "$network_prefer_5g" = "1" ]; then
            [ "$C5G_SA" = "1" ] && prefer_sa="1"
            [ "$C5G_NSA" != "0" ] && prefer_nsa="1"
        fi
        json_add_string "5G_SA" "$prefer_sa"
        json_add_string "5G_NSA" "$prefer_nsa"
    else
        json_add_string "5G" "$network_prefer_5g"
    fi
    json_close_object
}

set_network_prefer(){
    local network_prefer_3g network_prefer_4g network_prefer_5g network_prefer_sa network_prefer_nsa
    local want_nr="false" code="" c5g_res="" res=""
    local target_sa="" target_nsa="" target_mode=""

    network_prefer_3g=$(printf '%s' "$1" | jq -r 'contains(["3G"])')
    network_prefer_4g=$(printf '%s' "$1" | jq -r 'contains(["4G"])')
    network_prefer_5g=$(printf '%s' "$1" | jq -r 'contains(["5G"])')
    network_prefer_sa=$(printf '%s' "$1" | jq -r 'contains(["5G_SA"])')
    network_prefer_nsa=$(printf '%s' "$1" | jq -r 'contains(["5G_NSA"])')

    if [ "$network_prefer_nsa" = "true" ] && [ "$network_prefer_4g" != "true" ]; then
        qmodem_select_result
        json_add_boolean "success" 0
        json_add_string "status" "5G NSA requires 4G (LTE) enabled"
        json_close_object
        return 1
    fi

    if [ "$network_prefer_5g" = "true" ] || [ "$network_prefer_sa" = "true" ] || [ "$network_prefer_nsa" = "true" ]; then
        want_nr="true"
    fi

    if [ "$want_nr" = "true" ] && [ "$network_prefer_4g" = "true" ] && [ "$network_prefer_3g" = "true" ]; then
        code="080302"
    elif [ "$want_nr" = "true" ] && [ "$network_prefer_4g" = "true" ]; then
        code="0803"
    elif [ "$want_nr" = "true" ] && [ "$network_prefer_3g" = "true" ]; then
        code="0802"
    elif [ "$network_prefer_4g" = "true" ] && [ "$network_prefer_3g" = "true" ]; then
        code="0302"
    elif [ "$want_nr" = "true" ]; then
        code="08"
    elif [ "$network_prefer_4g" = "true" ]; then
        code="03"
    elif [ "$network_prefer_3g" = "true" ]; then
        code="02"
    else
        code="00"
    fi

    _huawei_parse_syscfgex_current >/dev/null 2>&1 || true

    if [ "$platform" = "hisilicon" ] && [ "$want_nr" = "true" ] && [ "$network_prefer_sa" = "true" -o "$network_prefer_nsa" = "true" -o "$network_prefer_5g" = "true" ]; then
        if _huawei_query_c5goption; then
            if [ "$network_prefer_5g" = "true" ] && [ "$network_prefer_sa" != "true" ] && [ "$network_prefer_nsa" != "true" ]; then
                target_sa="1"; target_nsa="1"; target_mode="1"
            elif [ "$network_prefer_sa" = "true" ] && [ "$network_prefer_nsa" = "true" ]; then
                target_sa="1"; target_nsa="1"; target_mode="1"
            elif [ "$network_prefer_sa" = "true" ]; then
                target_sa="1"; target_nsa="0"; target_mode="1"
            else
                target_sa="0"; target_nsa="1"; target_mode="0"
            fi
            if [ "$C5G_SA" != "$target_sa" ] || [ "$C5G_NSA" != "$target_nsa" ] || [ "$C5G_MODE" != "$target_mode" ]; then
                c5g_res=$(cmd_c5goption_set "$at_port" "$target_sa" "$target_nsa" "$target_mode")
                if ! _huawei_at_ok "$c5g_res"; then
                    qmodem_select_result
                    json_add_boolean "success" 0
                    json_add_string "code" "$code"
                    json_add_string "status" "AT^C5GOPTION failed: $c5g_res"
                    json_add_string "result" "$c5g_res"
                    json_close_object
                    return 1
                fi
            fi
        fi
    fi

    res=$(cmd_syscfgex_set_full "$at_port" "$code" "$SYSCFG_GWBAND" "$SYSCFG_ROAM" "$SYSCFG_SRVDOMAIN" "$SYSCFG_LTEBAND")
    qmodem_select_result
    if _huawei_at_ok "$res"; then
        json_add_boolean "success" 1
    else
        json_add_boolean "success" 0
    fi
    json_add_string "code" "$code"
    json_add_string "status" "$res"
    json_add_string "result" "$res"
    json_close_object
}

_le_hex_to_ipv4()
{
    local h
    h=$(printf '%s' "$1" | tr -d ' \r\t' | tr 'a-f' 'A-F')
    case "$h" in
        [0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F])
            [ "$h" = "00000000" ] && return 1
            printf '%d.%d.%d.%d' \
                "0x$(printf '%s' "$h" | cut -c7-8)" \
                "0x$(printf '%s' "$h" | cut -c5-6)" \
                "0x$(printf '%s' "$h" | cut -c3-4)" \
                "0x$(printf '%s' "$h" | cut -c1-2)"
            ;;
        *) return 1 ;;
    esac
}

get_dns()
{
    local public_dns1_ipv4="223.5.5.5"
    local public_dns2_ipv4="119.29.29.29"
    local public_dns1_ipv6="2400:3200::1"
    local public_dns2_ipv6="2402:4e00::"
    local dhcp4 dhcp6 dns4_1_hex dns4_2_hex ipv4_dns1 ipv4_dns2 ipv6_dns1 ipv6_dns2

    dhcp4=$(cmd_dhcp_query "$at_port" 2>/dev/null | tr -d '\r' | grep '\^DHCP:' | head -n 1 | sed 's/.*\^DHCP:[[:space:]]*//')
    if [ -n "$dhcp4" ]; then
        dns4_1_hex=$(printf '%s' "$dhcp4" | awk -F',' '{print $5}')
        dns4_2_hex=$(printf '%s' "$dhcp4" | awk -F',' '{print $6}')
        ipv4_dns1=$(_le_hex_to_ipv4 "$dns4_1_hex" 2>/dev/null || true)
        ipv4_dns2=$(_le_hex_to_ipv4 "$dns4_2_hex" 2>/dev/null || true)
    fi

    dhcp6=$(cmd_dhcpv6_query "$at_port" 2>/dev/null | tr -d '\r' | grep '\^DHCPV6:' | head -n 1 | sed 's/.*\^DHCPV6:[[:space:]]*//')
    if [ -n "$dhcp6" ]; then
        ipv6_dns1=$(printf '%s' "$dhcp6" | awk -F',' '{gsub(/[ \t]/,"",$5); print $5}')
        ipv6_dns2=$(printf '%s' "$dhcp6" | awk -F',' '{gsub(/[ \t]/,"",$6); print $6}')
        [ "$ipv6_dns1" = "::" ] && ipv6_dns1=""
        [ "$ipv6_dns2" = "::" ] && ipv6_dns2=""
    fi

    [ -z "$ipv4_dns1" ] && ipv4_dns1="$public_dns1_ipv4"
    [ -z "$ipv4_dns2" ] && ipv4_dns2="$public_dns2_ipv4"
    [ -z "$ipv6_dns1" ] && ipv6_dns1="$public_dns1_ipv6"
    [ -z "$ipv6_dns2" ] && ipv6_dns2="$public_dns2_ipv6"

    json_add_object "dns"
    json_add_string "ipv4_dns1" "$ipv4_dns1"
    json_add_string "ipv4_dns2" "$ipv4_dns2"
    json_add_string "ipv6_dns1" "$ipv6_dns1"
    json_add_string "ipv6_dns2" "$ipv6_dns2"
    json_close_object
}

_get_lockband_hisilicon()
{
    local avail_lte cur_lte_bands b locked_all=0
    avail_lte=$(_huawei_parse_syscfgex_supported_lte)
    _huawei_parse_syscfgex_current >/dev/null 2>&1 || true

    json_add_object "LTE"
    json_add_array "available_band"
    for b in $avail_lte; do
        add_avalible_band_entry "$b" "LTE_B${b}"
    done
    json_close_array
    json_add_array "lock_band"
    if [ "$(printf '%s' "$SYSCFG_LTEBAND" | tr 'a-f' 'A-F')" = "7FFFFFFFFFFFFFFF" ]; then
        locked_all=1
    fi
    if [ "$locked_all" = "1" ]; then
        for b in $avail_lte; do
            json_add_string "" "$b"
        done
    else
        cur_lte_bands=$(_huawei_hex_mask_to_bands "$SYSCFG_LTEBAND" 2>/dev/null || true)
        for b in $cur_lte_bands; do
            case " $avail_lte " in
                *" $b "*) json_add_string "" "$b" ;;
            esac
        done
    fi
    json_close_array
    json_close_object

    local avail_nr nr_raw=""
    avail_nr=$(_huawei_uci_nr_bands) || return 0
    nr_raw=$(cmd_nrfreqlock_query "$at_port" 2>/dev/null || true)
    _huawei_parse_freqlock "$nr_raw" "NRFREQLOCK" >/dev/null 2>&1 || true

    json_add_object "NR"
    json_add_array "available_band"
    for b in $avail_nr; do
        add_avalible_band_entry "$b" "NR_N${b}"
    done
    json_close_array
    json_add_array "lock_band"
    if [ "$FREQLOCK_MODE" = "3" ] && [ -n "$FREQLOCK_PARAMS" ]; then
        for b in $(printf '%s' "$FREQLOCK_PARAMS" | tr -d '"' | tr ',' ' '); do
            case "$b" in ''|*[!0-9]*) continue ;; esac
            json_add_string "" "$b"
        done
    elif [ "$FREQLOCK_MODE" = "0" ]; then
        for b in $avail_nr; do
            json_add_string "" "$b"
        done
    fi
    json_close_array
    json_close_object
}

_set_lockband_hisilicon()
{
    local res="" cmd="" mask="" count=0 args="" b clean_bands=""
    clean_bands=$(printf '%s' "$lock_band" | tr ',' ' ')
    [ "$lock_band" = "null" ] && clean_bands=""

    case "$band_class" in
        "LTE")
            if [ -z "$(printf '%s' "$clean_bands" | tr -d ' \t\r\n')" ]; then
                mask="7FFFFFFFFFFFFFFF"
            else
                for b in $clean_bands; do
                    case "$b" in
                        ''|*[!0-9]*)
                            qmodem_select_result
                            json_add_boolean "success" 0
                            json_add_string "status" "ERROR: invalid LTE band: $b"
                            json_add_string "result" "ERROR: invalid LTE band: $b"
                            json_close_object
                            return 1
                            ;;
                    esac
                    if [ "$b" -lt 1 ] || [ "$b" -gt 256 ]; then
                        qmodem_select_result
                        json_add_boolean "success" 0
                        json_add_string "status" "ERROR: LTE band out of range (1-256): $b"
                        json_add_string "result" "ERROR: LTE band out of range (1-256): $b"
                        json_close_object
                        return 1
                    fi
                done
                mask=$(_huawei_bands_to_hex_mask "$clean_bands")
                if [ -z "$mask" ] || [ "$mask" = "0" ]; then
                    qmodem_select_result
                    json_add_boolean "success" 0
                    json_add_string "status" "ERROR: invalid LTE bands"
                    json_add_string "result" "ERROR: invalid LTE bands"
                    json_close_object
                    return 1
                fi
            fi
            _huawei_parse_syscfgex_current >/dev/null 2>&1 || true
            [ -n "$SYSCFG_ACQ" ] || SYSCFG_ACQ="080302"
            cmd="AT^SYSCFGEX=\"${SYSCFG_ACQ}\",${SYSCFG_GWBAND},${SYSCFG_ROAM},${SYSCFG_SRVDOMAIN},${mask},,"
            res=$(cmd_syscfgex_set_full "$at_port" "$SYSCFG_ACQ" "$SYSCFG_GWBAND" "$SYSCFG_ROAM" "$SYSCFG_SRVDOMAIN" "$mask")
            ;;
        "NR"|"NRSA"|"NRNSA")
            for b in $clean_bands; do
                case "$b" in
                    ''|*[!0-9]*)
                        qmodem_select_result
                        json_add_boolean "success" 0
                        json_add_string "status" "ERROR: invalid NR band: $b"
                        json_add_string "result" "ERROR: invalid NR band: $b"
                        json_close_object
                        return 1
                        ;;
                esac
                if [ "$b" -lt 1 ] || [ "$b" -gt 512 ]; then
                    qmodem_select_result
                    json_add_boolean "success" 0
                    json_add_string "status" "ERROR: NR band out of range (1-512): $b"
                    json_add_string "result" "ERROR: NR band out of range (1-512): $b"
                    json_close_object
                    return 1
                fi
                count=$((count + 1))
                args="${args:+$args,}\"${b}\""
            done
            if [ "$count" -eq 0 ]; then
                cmd="AT^NRFREQLOCK=0"
                res=$(cmd_nrfreqlock_set "$at_port" "0")
            else
                cmd="AT^NRFREQLOCK=3,0,${count},${args}"
                res=$(cmd_nrfreqlock_set "$at_port" "3,0,${count},${args}")
            fi
            ;;
        *)
            qmodem_select_result
            json_add_boolean "success" 0
            json_add_string "status" "unsupported band_class: $band_class"
            json_close_object
            return 1
            ;;
    esac

    qmodem_select_result
    if _huawei_at_ok "$res"; then
        json_add_boolean "success" 1
    else
        json_add_boolean "success" 0
    fi
    json_add_string "status" "$res"
    json_add_string "result" "$res"
    json_add_string "cmd" "$cmd"
    json_close_object
}

get_lockband(){
    json_add_object "lockband"
    case "$platform" in
        "hisilicon")
            _get_lockband_hisilicon
            ;;
        "unisoc")
            ;;
        *)
            _get_lockband_nr
            ;;
    esac
    json_close_object
}

set_lockband(){
    config="$1"
    band_class=$(printf '%s' "$config" | jq -r 'if type == "object" and (.band_class | type) == "string" then .band_class else empty end' 2>/dev/null)
    if ! lock_band=$(qmodem_parse_lockband_param "$config" 1); then
        qmodem_select_result
        json_add_boolean "success" 0
        json_add_string "set_lockband" "ERROR: missing or invalid lock_band parameter"
        json_add_string "config" "$config"
        json_add_string "band_class" "$band_class"
        json_close_object
        return 1
    fi
    lock_band=$(printf '%s' "$lock_band" | tr -d ' \t\r\n')
    case "$platform" in
        "hisilicon")
            _set_lockband_hisilicon
            ;;
        "unisoc")
            qmodem_select_result
            json_add_boolean "success" 0
            json_add_string "status" "unsupported"
            json_close_object
            ;;
        *)
            _set_lockband_nr
            ;;
    esac
}

_huawei_hex_to_dec()
{
    local h
    h=$(printf '%s' "$1" | tr -d ' \r\t' | tr 'a-f' 'A-F')
    case "$h" in
        ''|*[!0-9A-F]*) return 1 ;;
    esac
    printf 'ibase=16; %s\n' "$h" | bc 2>/dev/null
}

_huawei_query_sim_slot()
{
    local slot=""
    if [ "$platform" = "hisilicon" ]; then
        slot=$(cmd_scichg_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^SCICHG:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)
    fi
    if [ -z "$slot" ] && [ -f "/tmp/huawei_sim_slot_$config_section" ]; then
        slot=$(cat "/tmp/huawei_sim_slot_$config_section" 2>/dev/null)
    fi
    [ -n "$slot" ] || slot="0"
    printf '%s' "$slot"
}

sim_info()
{
    local sim_type hotplug dir=""
    class="SIM Information"
    sim_slot=$(_huawei_query_sim_slot)
    if [ "$platform" = "hisilicon" ]; then
        dir=$(_huawei_static_cache_prepare "$sim_slot" 2>/dev/null || true)
    fi

    # SIM Status
    sim_status=$(cmd_cpin_query "$at_port" 2>/dev/null | tr -d '\r' | grep -E "\+CPIN:|\+CME ERROR:" | head -n 1)
    case "$sim_status" in
        *"+CME ERROR:"*)
            sim_status="not inserted"
            ;;
        *"+CPIN:"*)
            sim_status=$(printf '%s' "$sim_status" | sed 's/.*+CPIN:[[:space:]]*//; s/[[:space:]]*$//' | tr 'A-Z' 'a-z')
            ;;
        *)
            sim_status=""
            ;;
    esac

    # SIM Number (query AT+CNUM only once)
    sim_number=$(cmd_cnum "$at_port" 2>/dev/null | qmodem_parse_cnum)

    # IMSI
    imsi=$(cmd_cimi "$at_port" 2>/dev/null | _huawei_first_value_line)

    # IMEI (cached on hisilicon)
    imei=$(_huawei_static_cache_get "$dir" "cgsn" 2>/dev/null || true)
    if [ -z "$imei" ]; then
        imei=$(cmd_cgsn "$at_port" 2>/dev/null | tr -d '\r' | grep -o '[0-9]\{15\}' | head -n 1)
        [ -n "$dir" ] && [ -n "$imei" ] && _huawei_static_cache_set "$dir" "cgsn" "$imei"
    fi

    # ICCID
    iccid=$(cmd_iccid_huawei "$at_port" 2>/dev/null | tr -d '\r' | grep '\^ICCID:' | head -n 1 | sed 's/.*\^ICCID:[[:space:]]*//' | grep -oE '[0-9]{15,22}' | head -n 1)

    # ISP
    isp=$(cmd_cops_query "$at_port" 2>/dev/null | tr -d '\r' | grep '+COPS:' | head -n 1 | awk -F'"' '{print $2}')

    add_plain_info_entry "SIM Status" "$sim_status" "SIM Status"
    add_plain_info_entry "ISP" "$isp" "Internet Service Provider"
    add_plain_info_entry "SIM Slot" "$sim_slot" "SIM Slot"
    qmodem_add_sim_number_entry "$sim_number" "$iccid"
    add_plain_info_entry "IMEI" "$imei" "International Mobile Equipment Identity"
    add_plain_info_entry "IMSI" "$imsi" "International Mobile Subscriber Identity"
    add_plain_info_entry "ICCID" "$iccid" "Integrate Circuit Card Identity"

    if [ "$platform" = "hisilicon" ]; then
        sim_type=$(_huawei_static_cache_get "$dir" "cardmode" 2>/dev/null || true)
        if [ -z "$sim_type" ]; then
            local cm_val
            cm_val=$(cmd_cardmode_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^CARDMODE:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)
            case "$cm_val" in
                1) sim_type="SIM" ;;
                2) sim_type="USIM" ;;
                *) sim_type="" ;;
            esac
            [ -n "$dir" ] && [ -n "$sim_type" ] && _huawei_static_cache_set "$dir" "cardmode" "$sim_type"
        fi
        [ -n "$sim_type" ] && add_plain_info_entry "SIM Type" "$sim_type" "SIM Card Type"

        hotplug=$(_huawei_static_cache_get "$dir" "tdsimhp" 2>/dev/null || true)
        if [ -z "$hotplug" ]; then
            local hp_val
            hp_val=$(cmd_tdsimhp_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^TDSIMHP:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)
            case "$hp_val" in
                0) hotplug="Disabled" ;;
                1) hotplug="Enabled" ;;
                *) hotplug="" ;;
            esac
            [ -n "$dir" ] && [ -n "$hotplug" ] && _huawei_static_cache_set "$dir" "tdsimhp" "$hotplug"
        fi
        [ -n "$hotplug" ] && add_plain_info_entry "SIM Hot-Swap" "$hotplug" "SIM Hot-Plug Status"
    fi
}

base_info(){
    local slot dir="" hwver="" therm_line="" therm_state=""
    if [ "$platform" = "hisilicon" ]; then
        slot=$(_huawei_query_sim_slot)
        dir=$(_huawei_static_cache_prepare "$slot" 2>/dev/null || true)
    fi

    name=$(_huawei_static_cache_get "$dir" "cgmm" 2>/dev/null || true)
    if [ -z "$name" ]; then
        name=$(cmd_cgmm "$at_port" 2>/dev/null | _huawei_first_value_line)
        [ -n "$dir" ] && [ -n "$name" ] && _huawei_static_cache_set "$dir" "cgmm" "$name"
    fi

    manufacturer=$(_huawei_static_cache_get "$dir" "cgmi" 2>/dev/null || true)
    if [ -z "$manufacturer" ]; then
        manufacturer=$(cmd_cgmi "$at_port" 2>/dev/null | _huawei_first_value_line)
        [ -n "$dir" ] && [ -n "$manufacturer" ] && _huawei_static_cache_set "$dir" "cgmi" "$manufacturer"
    fi

    revision=$(_huawei_static_cache_get "$dir" "ati_rev" 2>/dev/null || true)
    if [ -z "$revision" ]; then
        revision=$(cmd_ati "$at_port" 2>/dev/null | tr -d '\r' | grep "Revision:" | head -n 1 | sed 's/Revision:[[:space:]]*//')
        [ -n "$dir" ] && [ -n "$revision" ] && _huawei_static_cache_set "$dir" "ati_rev" "$revision"
    fi

    class="Base Information"
    add_plain_info_entry "name" "$name" "Name"
    add_plain_info_entry "manufacturer" "$manufacturer" "Manufacturer"
    add_plain_info_entry "revision" "$revision" "Revision"
    if [ "$platform" = "hisilicon" ]; then
        hwver=$(_huawei_static_cache_get "$dir" "mbbhwversion" 2>/dev/null || true)
        if [ -z "$hwver" ]; then
            hwver=$(cmd_mbbhwversion_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^MBBHWVERSION:[[:space:]]*//p' | head -n 1 | sed 's/"//g; s/^[[:space:]]*//; s/[[:space:]]*$//')
            [ -n "$dir" ] && [ -n "$hwver" ] && _huawei_static_cache_set "$dir" "mbbhwversion" "$hwver"
        fi
        [ -n "$hwver" ] && add_plain_info_entry "Hardware Version" "$hwver" "Hardware Version"
    fi
    add_plain_info_entry "at_port" "$at_port" "AT Port"
    get_connect_status
    _get_temperature
    if [ "$platform" = "hisilicon" ]; then
        therm_line=$(cmd_thermldautostatus_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^THERMLDAUTOSTATUS:[[:space:]]*//p' | head -n 1)
        if [ -n "$therm_line" ]; then
            therm_state=$(printf '%s' "$therm_line" | awk -F',' '
                {
                    throttled = 0
                    for (i = 2; i <= 6 && i <= NF; i++) {
                        gsub(/[ \t]/, "", $i)
                        if ($i != "" && $i != "0") throttled = 1
                    }
                    print throttled ? "Throttled" : "Normal"
                }
            ')
            [ -n "$therm_state" ] && add_plain_info_entry "Thermal Status" "$therm_state" "Thermal Protection Status"
        fi
    fi
}

_huawei_append_hisi_cell_metrics()
{
    local is_nr="$1"
    local antrssi_line ant_str ntx_line ntx_pwr mcs_dl mcs_ul mcs_str cerssi_line ri_val cqi_val beam_line beam_id beam_rsrp

    antrssi_line=$(cmd_antrssi_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^ANTRSSI:[[:space:]]*//p' | head -n 1)
    if [ -n "$antrssi_line" ]; then
        ant_str=$(printf '%s' "$antrssi_line" | awk -F',' '
            {
                out = ""
                for (i = 3; i <= 6 && i <= NF; i++) {
                    gsub(/[ \t]/, "", $i)
                    if ($i ~ /^-?[0-9]+$/) {
                        v = $i + 0
                        if (v > -1600 && v < 0)
                            out = (out == "" ? "" : out " / ") sprintf("%.1f", v / 10)
                    }
                }
                if (out != "") print out " dBm"
            }
        ')
        [ -n "$ant_str" ] && add_plain_info_entry "Antenna RSSI" "$ant_str" "Per-Antenna RSSI"
    fi

    if [ "$is_nr" = "1" ]; then
        ntx_line=$(cmd_ntxpower_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^NTXPOWER:[[:space:]]*//p' | head -n 1)
        if [ -n "$ntx_line" ]; then
            ntx_pwr=$(printf '%s' "$ntx_line" | awk -F',' '{gsub(/[ \t]/,"",$2); if ($2 ~ /^-?[0-9]+$/) { v = $2 + 0; if (v > -60 && v < 40) print v " dBm" }}')
            [ -n "$ntx_pwr" ] && add_plain_info_entry "TX Power" "$ntx_pwr" "NR TX Power"
        fi
        beam_line=$(cmd_nrssbid_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^NRSSBID:[[:space:]]*//p' | head -n 1)
        if [ -n "$beam_line" ]; then
            beam_val=$(printf '%s' "$beam_line" | awk -F',' '
                function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
                function is_id(s) { return (s ~ /^[0-9]+$/ && (s + 0) >= 0 && (s + 0) <= 63) }
                function is_rsrp(s) { return (s ~ /^-?[0-9]+$/ && (s + 0) >= -156 && (s + 0) <= -20) }
                {
                    if (NF == 2) {
                        f1 = trim($1); f2 = trim($2)
                        if (is_id(f1)) {
                            if (is_rsrp(f2))
                                print "ID " (f1 + 0) " (" (f2 + 0) " dBm)"
                            else if (f2 == "")
                                print "ID " (f1 + 0)
                        }
                    } else if (NF >= 6) {
                        f4 = trim($4); f6 = trim($6)
                        if (is_id(f6)) {
                            pid = f6 + 0
                            found = 0
                            best_r = 0
                            for (i = 7; i + 1 <= NF; i += 2) {
                                bid = trim($i); br = trim($(i + 1))
                                if (is_id(bid) && (bid + 0) == pid && is_rsrp(br)) {
                                    best_r = br + 0
                                    found = 1
                                    break
                                }
                            }
                            if (!found && is_rsrp(f4)) {
                                best_r = f4 + 0
                                found = 1
                            }
                            if (found)
                                print "ID " pid " (" best_r " dBm)"
                            else
                                print "ID " pid
                        } else {
                            found = 0
                            best_id = 0
                            best_r = 0
                            for (i = 7; i + 1 <= NF; i += 2) {
                                bid = trim($i); br = trim($(i + 1))
                                if (is_id(bid) && is_rsrp(br)) {
                                    r = br + 0
                                    if (!found || r > best_r) {
                                        best_r = r
                                        best_id = bid + 0
                                        found = 1
                                    }
                                }
                            }
                            if (found)
                                print "ID " best_id " (" best_r " dBm)"
                        }
                    }
                }
            ')
            [ -n "$beam_val" ] && add_plain_info_entry "SSB Beam" "$beam_val" "Primary NR SSB Beam"
        fi
    fi

    mcs_dl=$(cmd_mcs_query "$at_port" 0 2>/dev/null | tr -d '\r' | sed -n 's/.*\^MCS:[[:space:]]*//p' | head -n 1 | awk -F',' '
        function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
        function valid_mcs(s) { return (s ~ /^[0-9]+$/ && (s + 0) >= 0 && (s + 0) <= 31) }
        {
            if (NF == 1) {
                v1 = trim($1)
                if (valid_mcs(v1)) print (v1 + 0)
            } else if (NF >= 4) {
                c0 = trim($4); c1 = (NF >= 5) ? trim($5) : ""
                if (valid_mcs(c0) && valid_mcs(c1))
                    print (c0 + 0) "/" (c1 + 0)
                else if (valid_mcs(c0))
                    print (c0 + 0)
                else if (valid_mcs(c1))
                    print (c1 + 0)
            }
        }
    ')
    mcs_ul=$(cmd_mcs_query "$at_port" 1 2>/dev/null | tr -d '\r' | sed -n 's/.*\^MCS:[[:space:]]*//p' | head -n 1 | awk -F',' '
        function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
        function valid_mcs(s) { return (s ~ /^[0-9]+$/ && (s + 0) >= 0 && (s + 0) <= 31) }
        {
            if (NF == 1) {
                v1 = trim($1)
                if (valid_mcs(v1)) print (v1 + 0)
            } else if (NF >= 4) {
                c0 = trim($4); c1 = (NF >= 5) ? trim($5) : ""
                if (valid_mcs(c0) && valid_mcs(c1))
                    print (c0 + 0) "/" (c1 + 0)
                else if (valid_mcs(c0))
                    print (c0 + 0)
                else if (valid_mcs(c1))
                    print (c1 + 0)
            }
        }
    ')
    mcs_str=""
    if [ -n "$mcs_dl" ] && [ -n "$mcs_ul" ]; then
        mcs_str="DL ${mcs_dl} / UL ${mcs_ul}"
    elif [ -n "$mcs_dl" ]; then
        mcs_str="DL ${mcs_dl}"
    elif [ -n "$mcs_ul" ]; then
        mcs_str="UL ${mcs_ul}"
    fi
    [ -n "$mcs_str" ] && add_plain_info_entry "MCS" "$mcs_str" "Modulation and Coding Scheme"

    cerssi_line=$(cmd_cerssi_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^CERSSI:[[:space:]]*//p' | head -n 1)
    if [ -n "$cerssi_line" ]; then
        ri_val=$(printf '%s' "$cerssi_line" | awk -F',' '{gsub(/[ \t]/,"",$9); if ($9 ~ /^[1-4]$/) print ($9 + 0)}')
        cqi_val=$(printf '%s' "$cerssi_line" | awk -F',' '{gsub(/[ \t]/,"",$10); if ($10 ~ /^[0-9]+$/) { v = $10 + 0; if (v <= 15) print v }}')
        [ -n "$cqi_val" ] && add_plain_info_entry "CQI" "$cqi_val" "Channel Quality Indicator"
        [ -n "$ri_val" ] && add_plain_info_entry "RI" "$ri_val" "Rank Indicator"
    fi
}

_huawei_append_monssc_ca_cells()
{
    local monssc_out line sc_rat sc_arfcn sc_pci_hex sc_pci sc_rsrp sc_rsrq sc_sinr first_nr_done=0
    monssc_out=$(cmd_monssc_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^MONSSC:[[:space:]]*//p')
    [ -n "$monssc_out" ] || return 0
    local old_ifs="${IFS-}"
    local had_ifs="${IFS+1}"
    IFS='
'
    for line in $monssc_out; do
        sc_rat=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')
        sc_arfcn=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$2); print $2}')
        sc_pci_hex=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$3); print $3}')
        sc_rsrp=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$4); print $4}')
        sc_rsrq=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$5); print $5}')
        sc_sinr=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$6); print $6}')
        sc_pci=$(_huawei_hex_to_dec "$sc_pci_hex" || printf '%s' "$sc_pci_hex")
        case "$sc_rat" in
            NR|NR-5GC)
                add_ca_info "5G" "$sc_arfcn" "$sc_pci" "" "" ""
                if [ "$first_nr_done" = "0" ]; then
                    add_plain_info_entry "CA SCell" "NR ARFCN ${sc_arfcn} PCI ${sc_pci} RSRP ${sc_rsrp} dBm RSRQ ${sc_rsrq} dB SINR ${sc_sinr} dB" "CA SCell"
                    first_nr_done=1
                fi
                ;;
            LTE)
                add_ca_info "4G" "$sc_arfcn" "$sc_pci" "" "" ""
                ;;
        esac
    done
    if [ -n "$had_ifs" ]; then IFS="$old_ifs"; else unset IFS; fi
}

cell_info()
{
    case "$platform" in
        "unisoc")
            monsc_response=$(cmd_monsc "$at_port" 2>/dev/null | tr -d '\r' | grep '\^MONSC:' | head -n 1 | sed 's/.*\^MONSC:[[:space:]]*//')
            second_cell_response=$(cmd_cserssi_query "$at_port" 2>/dev/null | tr -d '\r' | grep 'CSERSSI:' | head -n 1)
            hfreqinfo_response=$(cmd_hfreqinfo_query "$at_port" 2>/dev/null | tr -d '\r' | grep "HFREQINFO:")
            LTE_INFO_BAND="" LTE_INFO_DL="" LTE_INFO_UL="" LTE_INFO_DUPLEX=""
            NR_INFO_BAND="" NR_INFO_DL="" NR_INFO_UL="" NR_INFO_DUPLEX=""
            _parse_hfreqinfo "$hfreqinfo_response"
            cell_rat=$(printf '%s\n' "$monsc_response" | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')
            [ -n "$second_cell_response" ] && cell_rat="LTE-NR"
            case "$cell_rat" in
                "NR"|"NR-5GC")
                    network_mode="NR5G-SA Mode"
                    nr_mode="NR-SA"
                    mcc=$(echo "$monsc_response" | awk -F',' '{print $2}')
                    mnc=$(echo "$monsc_response" | awk -F',' '{print $3}')
                    arfcn=$(echo "$monsc_response" | awk -F',' '{print $4}')
                    scs_num=$(echo "$monsc_response" | awk -F',' '{print $5}')
                    scs=$(get_scs "$scs_num")
                    cid_hex=$(echo "$monsc_response" | awk -F',' '{print $6}')
                    cell_id=$(_huawei_hex_to_dec "$cid_hex" || true)
                    physical_cell_id_hex=$(echo "$monsc_response" | awk -F',' '{print $7}')
                    physical_cell_id=$(_huawei_hex_to_dec "$physical_cell_id_hex" || true)
                    tac=$(echo "$monsc_response" | awk -F',' '{print $8}')
                    nr_rsrp=$(echo "$monsc_response" | awk -F',' '{print $9}')
                    nr_rsrq=$(echo "$monsc_response" | awk -F',' '{print $10}')
                    nr_sinr=$(echo "$monsc_response" | awk -F',' '{print $11}' | sed 's/\r//g')
                    duplex_mode="$NR_INFO_DUPLEX"
                ;;
                "LTE-NR")
                    network_mode="EN-DC Mode"
                    nr_mode="NR-NSA"
                    lte_mode="LTE"
                    mcc=$(echo "$monsc_response" | awk -F',' '{print $2}')
                    mnc=$(echo "$monsc_response" | awk -F',' '{print $3}')
                    earfcn=$(echo "$monsc_response" | awk -F',' '{print $4}')
                    cell_id_hex=$(echo "$monsc_response" | awk -F',' '{print $5}')
                    cell_id=$(_huawei_hex_to_dec "$cell_id_hex" || true)
                    physical_cell_id_hex=$(echo "$monsc_response" | awk -F',' '{print $6}')
                    physical_cell_id=$(_huawei_hex_to_dec "$physical_cell_id_hex" || true)
                    tac=$(echo "$monsc_response" | awk -F',' '{print $7}')
                    lte_rsrp=$(echo "$monsc_response" | awk -F',' '{print $8}')
                    lte_rsrq=$(echo "$monsc_response" | awk -F',' '{print $9}')
                    lte_rxlev=$(echo "$monsc_response" | awk -F',' '{print $10}' | sed 's/\r//g')
                    second_nr_rsrp=$(echo "$second_cell_response" | awk -F',' '{print $12}')
                    second_nr_rsrq=$(echo "$second_cell_response" | awk -F',' '{print $13}')
                    second_nr_sinr=$(echo "$second_cell_response" | awk -F',' '{print $14}' | sed 's/\r//g')
                    duplex_mode="$LTE_INFO_DUPLEX"
                ;;
                "LTE"|"eMTC"|"NB-IoT")
                    network_mode="LTE Mode"
                    lte_mode="LTE"
                    mcc=$(echo "$monsc_response" | awk -F',' '{print $2}')
                    mnc=$(echo "$monsc_response" | awk -F',' '{print $3}')
                    earfcn=$(echo "$monsc_response" | awk -F',' '{print $4}')
                    cell_id_hex=$(echo "$monsc_response" | awk -F',' '{print $5}')
                    cell_id=$(_huawei_hex_to_dec "$cell_id_hex" || true)
                    physical_cell_id_hex=$(echo "$monsc_response" | awk -F',' '{print $6}')
                    physical_cell_id=$(_huawei_hex_to_dec "$physical_cell_id_hex" || true)
                    tac=$(echo "$monsc_response" | awk -F',' '{print $7}')
                    lte_rsrp=$(echo "$monsc_response" | awk -F',' '{print $8}')
                    lte_rsrq=$(echo "$monsc_response" | awk -F',' '{print $9}')
                    lte_rxlev=$(echo "$monsc_response" | awk -F',' '{print $10}' | sed 's/\r//g')
                    duplex_mode="$LTE_INFO_DUPLEX"
                ;;
                "WCDMA"|"TD-SCDMA"|"UMTS")
                    network_mode="WCDMA Mode"
                    wcdma_mode="WCDMA"
                    mcc=$(echo "$monsc_response" | awk -F',' '{print $2}')
                    mnc=$(echo "$monsc_response" | awk -F',' '{print $3}')
                    arfcn=$(echo "$monsc_response" | awk -F',' '{print $4}')
                    psc=$(echo "$monsc_response" | awk -F',' '{print $5}')
                    cell_id_hex=$(echo "$monsc_response" | awk -F',' '{print $6}')
                    cell_id=$(_huawei_hex_to_dec "$cell_id_hex" || true)
                    lac=$(echo "$monsc_response" | awk -F',' '{print $7}')
                    rscp=$(echo "$monsc_response" | awk -F',' '{print $8}')
                    wcdma_rxlev=$(echo "$monsc_response" | awk -F',' '{print $9}')
                    ecn0=$(echo "$monsc_response" | awk -F',' '{print $10}')
                    drx=$(echo "$monsc_response" | awk -F',' '{print $11}')
                    ura=$(echo "$monsc_response" | awk -F',' '{print $12}' | sed 's/\r//g')
                ;;
                "GSM")
                    network_mode="GSM Mode"
                    ;;
            esac
            class="Cell Information"
            add_plain_info_entry "network_mode" "$network_mode" "Network Mode"
            add_plain_info_entry "MCC" "$mcc" "Mobile Country Code"
            add_plain_info_entry "MNC" "$mnc" "Mobile Network Code"
            add_plain_info_entry "Duplex Mode" "$duplex_mode" "Duplex Mode"
            add_plain_info_entry "Cell ID" "$cell_id" "Cell ID"
            add_plain_info_entry "Physical Cell ID" "$physical_cell_id" "Physical Cell ID"
            add_plain_info_entry "TAC" "$tac" "Tracking Area Code"
            add_plain_info_entry "ARFCN/EARFCN" "$arfcn" "Absolute Radio-Frequency Channel Number"
            add_plain_info_entry "Band" "$band" "Band"
            add_plain_info_entry "DL Bandwidth" "$dl_bandwidth" "DL Bandwidth"
            add_plain_info_entry "WCDMA_INFO" "$wcdma_mode" "WCDMA Information"
            add_bar_info_entry "RSCP" "$rscp" "Received Signal Code Power" -120 -25 dBm
            add_bar_info_entry "ECN0" "$ecn0" "Energy per Chip over Noise" -24 0 dBm
            add_bar_info_entry "DRX" "$drx" "Discontinuous Reception" 0 7 dBm
            add_bar_info_entry "RxLev" "$wcdma_rxlev" "Received Signal Level" -120 -25 dBm
            add_plain_info_entry "LTE_INFO" "$lte_mode" "LTE Information"
            add_plain_info_entry "LTE_BAND" "$LTE_INFO_BAND" "LTE Band"
            add_plain_info_entry "LTE_DL" "$LTE_INFO_DL" "LTE DL"
            add_plain_info_entry "LTE_UL" "$LTE_INFO_UL" "LTE UL"
            extra_info="LTE"
            add_bar_info_entry "RSRP" "$lte_rsrp" "Reference Signal Received Power" -140 -44 dBm
            add_bar_info_entry "RSRQ" "$lte_rsrq" "Reference Signal Received Quality" -44 3 dB
            add_bar_info_entry "SINR" "${lte_sinr:-}" "Signal to Interference plus Noise Ratio" -120 25 dB
            add_bar_info_entry "RxLev" "$lte_rxlev" "Received Signal Level" -120 -25 dBm
            unset extra_info
            extra_info="$nr_mode"
            add_plain_info_entry "${nr_mode}_INFO" "$nr_mode" "Information"
            add_plain_info_entry "${nr_mode}_BAND" "$NR_INFO_BAND" "NR Band"
            add_plain_info_entry "${nr_mode}_DL" "$NR_INFO_DL" "DL"
            add_plain_info_entry "${nr_mode}_UL" "$NR_INFO_UL" "UL"
            add_bar_info_entry "RSRP" "$nr_rsrp" "Reference Signal Received Power" -156 -31 dBm
            add_bar_info_entry "RSRQ" "$nr_rsrq" "Reference Signal Received Quality" -43 20 dB
            add_bar_info_entry "SINR" "$nr_sinr" "Signal to Interference plus Noise Ratio" -23 40 dB
            add_bar_info_entry "RSRP" "$second_nr_rsrp" "Reference Signal Received Power" -156 -31 dBm
            add_bar_info_entry "RSRQ" "$second_nr_rsrq" "Reference Signal Received Quality" -43 20 dB
            add_bar_info_entry "SINR" "$second_nr_sinr" "Signal to Interference plus Noise Ratio" -23 40 dB
            unset extra_info
            ;;
        *)
            response=$(cmd_monsc "$at_port" 2>/dev/null | tr -d '\r' | grep '\^MONSC:' | head -n 1 | sed 's/.*\^MONSC:[[:space:]]*//')
            hfreqinfo_response=$(cmd_hfreqinfo_query "$at_port" 2>/dev/null | tr -d '\r' | grep "HFREQINFO:")
            LTE_INFO_BAND="" LTE_INFO_DL="" LTE_INFO_UL="" LTE_INFO_DUPLEX=""
            NR_INFO_BAND="" NR_INFO_DL="" NR_INFO_UL="" NR_INFO_DUPLEX=""
            _parse_hfreqinfo "$hfreqinfo_response"
            cell_rat=$(printf '%s\n' "$response" | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')
            case "$cell_rat" in
                "NR"|"NR-5GC")
                    network_mode="NR5G-SA Mode"
                    nr_mcc=$(echo "$response" | awk -F',' '{print $2}')
                    nr_mnc=$(echo "$response" | awk -F',' '{print $3}')
                    nr_arfcn=$(echo "$response" | awk -F',' '{print $4}')
                    nr_scs_num=$(echo "$response" | awk -F',' '{print $5}')
                    nr_scs=$(get_scs "$nr_scs_num")
                    nr_cell_id_hex=$(echo "$response" | awk -F',' '{print $6}')
                    nr_cell_id=$(_huawei_hex_to_dec "$nr_cell_id_hex" || true)
                    nr_physical_cell_id_hex=$(echo "$response" | awk -F',' '{print $7}')
                    nr_physical_cell_id=$(_huawei_hex_to_dec "$nr_physical_cell_id_hex" || true)
                    nr_tac=$(echo "$response" | awk -F',' '{print $8}')
                    nr_rsrp=$(echo "$response" | awk -F',' '{print $9}')
                    nr_rsrq=$(echo "$response" | awk -F',' '{print $10}')
                    nr_sinr=$(echo "$response" | awk -F',' '{print $11}' | sed 's/\r//g')
                    nr_band="$NR_INFO_BAND"
                    nr_duplex_mode="$NR_INFO_DUPLEX"
                    nr_dl_bandwidth=$(printf '%s' "$NR_INFO_DL" | awk -F'@ ' '{print $2}')
                    nr_ul_bandwidth=$(printf '%s' "$NR_INFO_UL" | awk -F'@ ' '{print $2}')
                ;;
                "LTE-NR")
                    nr_response=$(cmd_cserssi_query "$at_port" 2>/dev/null | tr -d '\r' | grep 'CSERSSI:' | head -n 1)
                    network_mode="EN-DC Mode"
                    endc_lte_mcc=$(echo "$response" | awk -F',' '{print $2}')
                    endc_lte_mnc=$(echo "$response" | awk -F',' '{print $3}')
                    endc_lte_earfcn=$(echo "$response" | awk -F',' '{print $4}')
                    endc_lte_cell_id_hex=$(echo "$response" | awk -F',' '{print $5}')
                    endc_lte_cell_id=$(_huawei_hex_to_dec "$endc_lte_cell_id_hex" || true)
                    endc_lte_physical_cell_id_hex=$(echo "$response" | awk -F',' '{print $6}')
                    endc_lte_physical_cell_id=$(_huawei_hex_to_dec "$endc_lte_physical_cell_id_hex" || true)
                    endc_lte_tac=$(echo "$response" | awk -F',' '{print $7}')
                    endc_lte_rsrp=$(echo "$response" | awk -F',' '{print $8}')
                    endc_lte_rsrq=$(echo "$response" | awk -F',' '{print $9}')
                    endc_lte_rxlev=$(echo "$response" | awk -F',' '{print $10}' | sed 's/\r//g')
                    endc_lte_band="$LTE_INFO_BAND"
                    endc_lte_duplex_mode="$LTE_INFO_DUPLEX"
                    endc_lte_dl_bandwidth=$(printf '%s' "$LTE_INFO_DL" | awk -F'@ ' '{print $2}')
                    endc_lte_ul_bandwidth=$(printf '%s' "$LTE_INFO_UL" | awk -F'@ ' '{print $2}')
                    endc_nr_rsrp=""
                    endc_nr_rsrq=""
                    endc_nr_sinr=""
                    if [ -n "$nr_response" ]; then
                        endc_nr_rsrp=$(printf '%s\n' "$nr_response" | awk -F',' '{gsub(/[ \t]/,"",$12); print $12}')
                        endc_nr_rsrq=$(printf '%s\n' "$nr_response" | awk -F',' '{gsub(/[ \t]/,"",$13); print $13}')
                        endc_nr_sinr=$(printf '%s\n' "$nr_response" | awk -F',' '{gsub(/[ \t]/,"",$14); print $14}')
                    fi
                ;;
                "LTE"|"eMTC"|"NB-IoT")
                    network_mode="LTE Mode"
                    lte_mcc=$(echo "$response" | awk -F',' '{print $2}')
                    lte_mnc=$(echo "$response" | awk -F',' '{print $3}')
                    lte_earfcn=$(echo "$response" | awk -F',' '{print $4}')
                    lte_cell_id_hex=$(echo "$response" | awk -F',' '{print $5}')
                    lte_cell_id=$(_huawei_hex_to_dec "$lte_cell_id_hex" || true)
                    lte_physical_cell_id_hex=$(echo "$response" | awk -F',' '{print $6}')
                    lte_physical_cell_id=$(_huawei_hex_to_dec "$lte_physical_cell_id_hex" || true)
                    lte_tac=$(echo "$response" | awk -F',' '{print $7}')
                    lte_rsrp=$(echo "$response" | awk -F',' '{print $8}')
                    lte_rsrq=$(echo "$response" | awk -F',' '{print $9}')
                    lte_rxlev=$(echo "$response" | awk -F',' '{print $10}' | sed 's/\r//g')
                    lte_band="$LTE_INFO_BAND"
                    lte_duplex_mode="$LTE_INFO_DUPLEX"
                    lte_dl_bandwidth=$(printf '%s' "$LTE_INFO_DL" | awk -F'@ ' '{print $2}')
                    lte_ul_bandwidth=$(printf '%s' "$LTE_INFO_UL" | awk -F'@ ' '{print $2}')
                ;;
                "WCDMA"|"TD-SCDMA"|"UMTS")
                    network_mode="WCDMA Mode"
                    wcdma_mcc=$(echo "$response" | awk -F',' '{print $2}')
                    wcdma_mnc=$(echo "$response" | awk -F',' '{print $3}')
                    wcdma_arfcn=$(echo "$response" | awk -F',' '{print $4}')
                    wcdma_psc=$(echo "$response" | awk -F',' '{print $5}')
                    wcdma_cell_id_hex=$(echo "$response" | awk -F',' '{print $6}')
                    wcdma_cell_id=$(_huawei_hex_to_dec "$wcdma_cell_id_hex" || true)
                    wcdma_lac=$(echo "$response" | awk -F',' '{print $7}')
                    wcdma_rscp=$(echo "$response" | awk -F',' '{print $8}')
                    wcdma_rxlev=$(echo "$response" | awk -F',' '{print $9}')
                    wcdma_ecn0=$(echo "$response" | awk -F',' '{print $10}')
                    wcdma_drx=$(echo "$response" | awk -F',' '{print $11}')
                    wcdma_ura=$(echo "$response" | awk -F',' '{print $12}' | sed 's/\r//g')
                ;;
                "GSM")
                    network_mode="GSM Mode"
                    gsm_mcc=$(echo "$response" | awk -F',' '{print $2}')
                    gsm_mnc=$(echo "$response" | awk -F',' '{print $3}')
                    gsm_band_num=$(echo "$response" | awk -F',' '{print $4}')
                    gsm_band="$gsm_band_num"
                    gsm_arfcn=$(echo "$response" | awk -F',' '{print $5}')
                    gsm_bsic=$(echo "$response" | awk -F',' '{print $6}')
                    gsm_cell_id_hex=$(echo "$response" | awk -F',' '{print $7}')
                    gsm_cell_id=$(_huawei_hex_to_dec "$gsm_cell_id_hex" || true)
                    gsm_lac=$(echo "$response" | awk -F',' '{print $8}')
                    gsm_rxlev=$(echo "$response" | awk -F',' '{print $9}')
                    gsm_rx_quality=$(echo "$response" | awk -F',' '{print $10}')
                    gsm_ta=$(echo "$response" | awk -F',' '{print $11}' | sed 's/\r//g')
                ;;
            esac

            class="Cell Information"
            add_plain_info_entry "network_mode" "$network_mode" "Network Mode"
            case $network_mode in
            "NR5G-SA Mode")
                add_plain_info_entry "MCC" "$nr_mcc" "Mobile Country Code"
                add_plain_info_entry "MNC" "$nr_mnc" "Mobile Network Code"
                add_plain_info_entry "Duplex Mode" "$nr_duplex_mode" "Duplex Mode"
                add_plain_info_entry "Cell ID" "$nr_cell_id" "Cell ID"
                add_plain_info_entry "Physical Cell ID" "$nr_physical_cell_id" "Physical Cell ID"
                add_plain_info_entry "TAC" "$nr_tac" "Tracking Area Code"
                add_plain_info_entry "ARFCN" "$nr_arfcn" "Absolute Radio-Frequency Channel Number"
                add_plain_info_entry "Band" "$nr_band" "Band"
                add_plain_info_entry "UL Bandwidth" "$nr_ul_bandwidth" "UL Bandwidth"
                add_plain_info_entry "DL Bandwidth" "$nr_dl_bandwidth" "DL Bandwidth"
                add_bar_info_entry "RSRP" "$nr_rsrp" "Reference Signal Received Power" -156 -31 dBm
                add_bar_info_entry "RSRQ" "$nr_rsrq" "Reference Signal Received Quality" -43 20 dB
                add_bar_info_entry "SINR" "$nr_sinr" "Signal to Interference plus Noise Ratio" -23 40 dB
                add_plain_info_entry "RxLev" "$nr_rxlev" "Received Signal Level"
                add_plain_info_entry "SCS" "$nr_scs" "SCS"
                add_plain_info_entry "Srxlev" "$nr_srxlev" "Serving Cell Receive Level"
                if [ "$platform" = "hisilicon" ]; then
                    _huawei_append_hisi_cell_metrics 1
                    _huawei_append_monssc_ca_cells
                fi
                ;;
            "EN-DC Mode")
                add_plain_info_entry "LTE" "LTE" ""
                add_plain_info_entry "MCC" "$endc_lte_mcc" "Mobile Country Code"
                add_plain_info_entry "MNC" "$endc_lte_mnc" "Mobile Network Code"
                add_plain_info_entry "Duplex Mode" "$endc_lte_duplex_mode" "Duplex Mode"
                add_plain_info_entry "Cell ID" "$endc_lte_cell_id" "Cell ID"
                add_plain_info_entry "Physical Cell ID" "$endc_lte_physical_cell_id" "Physical Cell ID"
                add_plain_info_entry "EARFCN" "$endc_lte_earfcn" "E-UTRA Absolute Radio Frequency Channel Number"
                add_plain_info_entry "Freq band indicator" "$endc_lte_freq_band_ind" "Freq band indicator"
                add_plain_info_entry "Band" "$endc_lte_band" "Band"
                add_plain_info_entry "UL Bandwidth" "$endc_lte_ul_bandwidth" "UL Bandwidth"
                add_plain_info_entry "DL Bandwidth" "$endc_lte_dl_bandwidth" "DL Bandwidth"
                add_plain_info_entry "CQI" "$endc_lte_cql" "Channel Quality Indicator"
                add_plain_info_entry "TX Power" "$endc_lte_tx_power" "TX Power"
                add_plain_info_entry "Srxlev" "$endc_lte_srxlev" "Serving Cell Receive Level"
                add_plain_info_entry "TAC" "$endc_lte_tac" "Tracking Area Code"
                add_bar_info_entry "RSRP" "$endc_lte_rsrp" "Reference Signal Received Power" -140 -44 dBm
                add_bar_info_entry "RSRQ" "$endc_lte_rsrq" "Reference Signal Received Quality" -20 20 dB
                add_bar_info_entry "SINR" "$endc_lte_sinr" "Signal to Interference plus Noise Ratio" -23 40 dB
                add_plain_info_entry "RxLev" "$endc_lte_rxlev" "Received Signal Level"
                add_plain_info_entry "RSSNR" "$endc_lte_rssnr" "Radio Signal Strength Noise Ratio"
                add_plain_info_entry NR5G-NSA "NR5G-NSA" ""
                add_bar_info_entry "RSRP" "$endc_nr_rsrp" "Reference Signal Received Power" -156 -31 dBm
                add_bar_info_entry "RSRQ" "$endc_nr_rsrq" "Reference Signal Received Quality" -43 20 dB
                add_bar_info_entry "SINR" "$endc_nr_sinr" "Signal to Interference plus Noise Ratio" -23 40 dB
                if [ "$platform" = "hisilicon" ]; then
                    _huawei_append_hisi_cell_metrics 1
                    _huawei_append_monssc_ca_cells
                fi
                ;;
            "LTE Mode")
                add_plain_info_entry "MCC" "$lte_mcc" "Mobile Country Code"
                add_plain_info_entry "MNC" "$lte_mnc" "Mobile Network Code"
                add_plain_info_entry "Duplex Mode" "$lte_duplex_mode" "Duplex Mode"
                add_plain_info_entry "Cell ID" "$lte_cell_id" "Cell ID"
                add_plain_info_entry "Physical Cell ID" "$lte_physical_cell_id" "Physical Cell ID"
                add_plain_info_entry "EARFCN" "$lte_earfcn" "E-UTRA Absolute Radio Frequency Channel Number"
                add_plain_info_entry "Freq band indicator" "$lte_freq_band_ind" "Freq band indicator"
                add_plain_info_entry "Band" "$lte_band" "Band"
                add_plain_info_entry "UL Bandwidth" "$lte_ul_bandwidth" "UL Bandwidth"
                add_plain_info_entry "DL Bandwidth" "$lte_dl_bandwidth" "DL Bandwidth"
                add_plain_info_entry "TAC" "$lte_tac" "Tracking Area Code"
                add_bar_info_entry "RSRP" "$lte_rsrp" "Reference Signal Received Power" -140 -44 dBm
                add_bar_info_entry "RSRQ" "$lte_rsrq" "Reference Signal Received Quality" -20 20 dB
                add_bar_info_entry "RSSI" "$lte_rssi" "Received Signal Strength Indicator" -140 -44 dBm
                add_bar_info_entry "SINR" "$lte_sinr" "Signal to Interference plus Noise Ratio" -23 40 dB
                add_plain_info_entry "RxLev" "$lte_rxlev" "Received Signal Level"
                add_plain_info_entry "RSSNR" "$lte_rssnr" "Radio Signal Strength Noise Ratio"
                add_plain_info_entry "CQI" "$lte_cql" "Channel Quality Indicator"
                add_plain_info_entry "TX Power" "$lte_tx_power" "TX Power"
                add_plain_info_entry "Srxlev" "$lte_srxlev" "Serving Cell Receive Level"
                if [ "$platform" = "hisilicon" ]; then
                    _huawei_append_hisi_cell_metrics 0
                    _huawei_append_monssc_ca_cells
                fi
                ;;
            "WCDMA Mode")
                add_plain_info_entry "MCC" "$wcdma_mcc" "Mobile Country Code"
                add_plain_info_entry "MNC" "$wcdma_mnc" "Mobile Network Code"
                add_plain_info_entry "LAC" "$wcdma_lac" "Location Area Code"
                add_plain_info_entry "Cell ID" "$wcdma_cell_id" "Cell ID"
                add_plain_info_entry "UARFCN" "$wcdma_uarfcn" "UTRA Absolute Radio Frequency Channel Number"
                add_plain_info_entry "PSC" "$wcdma_psc" "Primary Scrambling Code"
                add_plain_info_entry "RAC" "$wcdma_rac" "Routing Area Code"
                add_plain_info_entry "Band" "$wcdma_band" "Band"
                add_bar_info_entry "RSCP" "$wcdma_rscp" "Received Signal Code Power" -120 -25 dBm
                add_plain_info_entry "Ec/Io" "$wcdma_ecio" "Ec/Io"
                add_plain_info_entry "Ec/No" "$wcdma_ecno" "Ec/No"
                add_plain_info_entry "Physical Channel" "$wcdma_phych" "Physical Channel"
                add_plain_info_entry "Spreading Factor" "$wcdma_sf" "Spreading Factor"
                add_plain_info_entry "Slot" "$wcdma_slot" "Slot"
                add_plain_info_entry "Speech Code" "$wcdma_speech_code" "Speech Code"
                add_plain_info_entry "Compression Mode" "$wcdma_com_mod" "Compression Mode"
                add_plain_info_entry "RxLev" "$wcdma_rxlev" "RxLev"
                ;;
            "GSM Mode")
                add_plain_info_entry "MCC" "$gsm_mcc" "Mobile Country Code"
                add_plain_info_entry "MNC" "$gsm_mnc" "Mobile Network Code"
                add_plain_info_entry "LAC" "$gsm_lac" "Location Area Code"
                add_plain_info_entry "Cell ID" "$gsm_cell_id" "Cell ID"
                add_plain_info_entry "ARFCN" "$gsm_arfcn" "Absolute Radio-Frequency Channel Number"
                add_plain_info_entry "BSIC" "$gsm_bsic" "Base Station Identity Code"
                add_plain_info_entry "Band" "$gsm_band" "Band"
                add_plain_info_entry "RxLev" "$gsm_rxlev" "Received Signal Level"
                ;;
            esac
            ;;
    esac
}

get_current_band()
{
    local response hfreqinfo_response cell_rat nr_arfcn nr_scs_num nr_scs nr_pci_hex nr_pci nr_dl_bw nr_ul_bw
    local lte_earfcn lte_pci_hex lte_pci lte_dl_bw lte_ul_bw monssc_out line sc_rat sc_arfcn sc_pci_hex sc_pci
    local network_mode=""
    response=$(cmd_monsc "$at_port" 2>/dev/null | tr -d '\r' | grep "\^MONSC:" | head -n 1 | sed 's/.*\^MONSC:[[:space:]]*//')
    hfreqinfo_response=$(cmd_hfreqinfo_query "$at_port" 2>/dev/null | tr -d '\r' | grep "HFREQINFO:")
    LTE_INFO_BAND="" LTE_INFO_DL="" LTE_INFO_UL="" LTE_INFO_DUPLEX="" LTE_INFO_BAND_NUM=""
    NR_INFO_BAND="" NR_INFO_DL="" NR_INFO_UL="" NR_INFO_DUPLEX="" NR_INFO_BAND_NUM=""
    _parse_hfreqinfo "$hfreqinfo_response"
    cell_rat=$(printf '%s' "$response" | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')

    json_add_object "current_band"
    json_add_string "vendor" "$_Vendor"

    if [ -z "$response" ]; then
        json_add_string "status" "no_service"
        json_add_string "network_mode" ""
        json_add_array "cells"
        json_close_array
        json_close_object
        return
    fi

    json_add_string "status" "ok"
    case "$cell_rat" in
        "NR"|"NR-5GC") network_mode="NR5G-SA" ;;
        "LTE-NR") network_mode="EN-DC" ;;
        "LTE"|"eMTC"|"NB-IoT") network_mode="LTE" ;;
        "WCDMA"|"TD-SCDMA"|"UMTS") network_mode="WCDMA" ;;
        "GSM") network_mode="GSM" ;;
    esac
    json_add_string "network_mode" "$network_mode"
    json_add_array "cells"

    case "$cell_rat" in
        "NR"|"NR-5GC")
            nr_arfcn=$(printf '%s' "$response" | awk -F',' '{gsub(/[ \t]/,"",$4); print $4}')
            nr_scs_num=$(printf '%s' "$response" | awk -F',' '{gsub(/[ \t]/,"",$5); print $5}')
            nr_scs=$(get_scs "$nr_scs_num")
            nr_pci_hex=$(printf '%s' "$response" | awk -F',' '{gsub(/[ \t]/,"",$7); print $7}')
            nr_pci=$(_huawei_hex_to_dec "$nr_pci_hex" || printf '%s' "$nr_pci_hex")
            nr_dl_bw=$(printf '%s' "$NR_INFO_DL" | awk -F'@ ' '{print $2}')
            nr_ul_bw=$(printf '%s' "$NR_INFO_UL" | awk -F'@ ' '{print $2}')
            qmodem_add_current_band_cell "pcc" "NR" "$NR_INFO_BAND_NUM" "$nr_arfcn" "NR-ARFCN" "$nr_pci" "$nr_ul_bw" "$nr_dl_bw" "$nr_scs"
            ;;
        "LTE-NR"|"LTE"|"eMTC"|"NB-IoT")
            lte_earfcn=$(printf '%s' "$response" | awk -F',' '{gsub(/[ \t]/,"",$4); print $4}')
            lte_pci_hex=$(printf '%s' "$response" | awk -F',' '{gsub(/[ \t]/,"",$6); print $6}')
            lte_pci=$(_huawei_hex_to_dec "$lte_pci_hex" || printf '%s' "$lte_pci_hex")
            lte_dl_bw=$(printf '%s' "$LTE_INFO_DL" | awk -F'@ ' '{print $2}')
            lte_ul_bw=$(printf '%s' "$LTE_INFO_UL" | awk -F'@ ' '{print $2}')
            qmodem_add_current_band_cell "pcc" "LTE" "$LTE_INFO_BAND_NUM" "$lte_earfcn" "EARFCN" "$lte_pci" "$lte_ul_bw" "$lte_dl_bw" ""
            ;;
    esac

    if [ "$platform" = "hisilicon" ]; then
        monssc_out=$(cmd_monssc_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^MONSSC:[[:space:]]*//p')
        if [ -n "$monssc_out" ]; then
            local old_ifs="${IFS-}"
            local had_ifs="${IFS+1}"
            IFS='
'
            for line in $monssc_out; do
                sc_rat=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')
                sc_arfcn=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$2); print $2}')
                sc_pci_hex=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$3); print $3}')
                sc_pci=$(_huawei_hex_to_dec "$sc_pci_hex" || printf '%s' "$sc_pci_hex")
                case "$sc_rat" in
                    NR|NR-5GC)
                        qmodem_add_current_band_cell "scc" "NR" "" "$sc_arfcn" "NR-ARFCN" "$sc_pci" "" "" ""
                        ;;
                    LTE)
                        qmodem_add_current_band_cell "scc" "LTE" "" "$sc_arfcn" "EARFCN" "$sc_pci" "" "" ""
                        ;;
                esac
            done
            if [ -n "$had_ifs" ]; then IFS="$old_ifs"; else unset IFS; fi
        fi
    fi

    json_close_array
    json_close_object
}

get_current_band_capabilities()
{
    json_add_object "current_band_capabilities"
    json_add_boolean "supported" 1
    json_add_string "vendor" "$_Vendor"
    json_add_string "method" "AT^MONSC / AT^HFREQINFO? / AT^MONSSC"
    json_add_string "schema" "current_band"
    json_close_object
}

get_usage_stats()
{
    if [ "$platform" != "hisilicon" ]; then
        json_add_boolean "available" 0
        json_add_int "updated_at" 0
        json_add_int "total_rx_bytes" 0
        json_add_int "total_tx_bytes" 0
        return
    fi
    local line tx_hex rx_hex tx_dec rx_dec now
    line=$(cmd_dsflowqry "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^DSFLOWQRY:[[:space:]]*//p' | head -n 1)
    if [ -z "$line" ]; then
        json_add_boolean "available" 0
        json_add_int "updated_at" 0
        json_add_int "total_rx_bytes" 0
        json_add_int "total_tx_bytes" 0
        return
    fi
    tx_hex=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$5); print $5}')
    rx_hex=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$6); print $6}')
    tx_dec=$(_huawei_hex_u64_to_dec "$tx_hex" 2>/dev/null || printf '0')
    rx_dec=$(_huawei_hex_u64_to_dec "$rx_hex" 2>/dev/null || printf '0')
    now=$(date +%s 2>/dev/null || printf '0')
    json_add_boolean "available" 1
    json_add_int "updated_at" "$now"
    json_add_int "total_rx_bytes" "$rx_dec"
    json_add_int "total_tx_bytes" "$tx_dec"
}

write_usage_stats()
{
    [ "$platform" = "hisilicon" ] && return 0
    return 1
}

clear_usage_stats()
{
    if [ "$platform" != "hisilicon" ]; then
        json_add_boolean "result" 0
        return
    fi
    local res
    res=$(cmd_dsflowclr "$at_port" 2>/dev/null || true)
    if _huawei_at_ok "$res"; then
        json_add_boolean "result" 1
    else
        json_add_boolean "result" 0
    fi
}

network_info() {
    local sysinfo srv_status_num srv_status srv_domain roam_status sim_state sysmode_name submode_name
    local dhcp4 dl_ambr ul_ambr dl_mbps ul_mbps dsambr_apn=""
    class="Network Information"
    srv_status_num=""
    sysinfo=$(cmd_sysinfoex "$at_port" 2>/dev/null | tr -d '\r' | grep '\^SYSINFOEX:' | head -n 1 | sed 's/.*\^SYSINFOEX:[[:space:]]*//')
    if [ -n "$sysinfo" ]; then
        srv_status_num=$(printf '%s' "$sysinfo" | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')
        srv_status="$srv_status_num"
        srv_domain=$(printf '%s' "$sysinfo" | awk -F',' '{print $2}')
        roam_status=$(printf '%s' "$sysinfo" | awk -F',' '{print $3}')
        sim_state=$(printf '%s' "$sysinfo" | awk -F',' '{print $4}')
        sysmode_name=$(printf '%s' "$sysinfo" | awk -F',' '{gsub(/"/,"",$7); print $7}')
        submode_name=$(printf '%s' "$sysinfo" | awk -F',' '{gsub(/"/,"",$9); print $9}')
        case "$srv_status" in
            0) srv_status="No service" ;;
            1) srv_status="Limited service" ;;
            2) srv_status="Valid service" ;;
            3) srv_status="Limited regional service" ;;
            4) srv_status="Power saving" ;;
        esac
        case "$srv_domain" in
            0) srv_domain="No service" ;;
            1) srv_domain="CS only" ;;
            2) srv_domain="PS only" ;;
            3) srv_domain="PS+CS" ;;
        esac
        case "$roam_status" in
            0) roam_status="No roaming" ;;
            1) roam_status="Roaming" ;;
        esac
        add_plain_info_entry "Service Status" "$srv_status" "Service Status"
        add_plain_info_entry "Service Domain" "$srv_domain" "Service Domain"
        add_plain_info_entry "Roaming" "$roam_status" "Roaming Status"
        add_plain_info_entry "network_type" "${submode_name:-$sysmode_name}" "Network Type"
    fi

    if [ "$srv_status_num" != "0" ]; then
        dhcp4=$(cmd_dhcp_query "$at_port" 2>/dev/null | tr -d '\r' | grep '\^DHCP:' | head -n 1 | sed 's/.*\^DHCP:[[:space:]]*//')
        if [ -n "$dhcp4" ]; then
            dl_ambr=$(printf '%s' "$dhcp4" | awk -F',' '{gsub(/[ \t]/,"",$7); print $7}')
            ul_ambr=$(printf '%s' "$dhcp4" | awk -F',' '{gsub(/[ \t]/,"",$8); print $8}')
            case "$dl_ambr" in ''|*[!0-9]*) ;; *)
                dl_mbps=$(awk "BEGIN{ printf \"%.1f Mbps\", $dl_ambr / 1000000 }")
                add_plain_info_entry "AMBR DL" "$dl_mbps" "Downlink AMBR"
            ;; esac
            case "$ul_ambr" in ''|*[!0-9]*) ;; *)
                ul_mbps=$(awk "BEGIN{ printf \"%.1f Mbps\", $ul_ambr / 1000000 }")
                add_plain_info_entry "AMBR UL" "$ul_mbps" "Uplink AMBR"
            ;; esac
        fi
    fi

    if [ "$platform" = "hisilicon" ]; then
        local slot dir="" usb_speed cireg_val ims_state volte_val vonr_val rrc_val qos_line qos_cid qos_5qi qos_dl qos_ul qos_ambr
        local opt_label ndis_line v4_st v6_st bearer_str snssai_line snssai_val lendc_line endc_str dsambr_line dsambr_dl dsambr_ul
        slot=$(_huawei_query_sim_slot)
        dir=$(_huawei_static_cache_prepare "$slot" 2>/dev/null || true)

        if [ -z "$(qmodem_detect_link_speed 2>/dev/null || true)" ] && ! qmodem_is_pcie_path; then
            usb_speed=$(_huawei_static_cache_get "$dir" "usbmode" 2>/dev/null || true)
            if [ -z "$usb_speed" ]; then
                usb_speed=$(cmd_usbmode_query "$at_port" 2>/dev/null | _huawei_first_value_line)
                [ -n "$dir" ] && [ -n "$usb_speed" ] && _huawei_static_cache_set "$dir" "usbmode" "$usb_speed"
            fi
            [ -n "$usb_speed" ] && add_plain_info_entry "USB Speed" "$usb_speed" "USB Speed"
        fi

        if _huawei_query_c5goption; then
            case "${C5G_SA}:${C5G_NSA}" in
                1:0) opt_label="SA Only" ;;
                0:1|0:2|0:3) opt_label="NSA Only" ;;
                1:1|1:2|1:3) opt_label="SA + NSA" ;;
                *) opt_label="" ;;
            esac
            [ -n "$opt_label" ] && add_plain_info_entry "5G Option" "$opt_label" "5G SA/NSA Option"
        fi

        cireg_val=$(cmd_cireg_query "$at_port" 2>/dev/null | tr -d '\r' | grep '+CIREG:' | head -n 1 | awk -F',' '{gsub(/[ \t]/,"",$2); print $2}')
        case "$cireg_val" in
            0) ims_state="Not registered" ;;
            1) ims_state="Registered" ;;
            *) ims_state="" ;;
        esac
        [ -n "$ims_state" ] && add_plain_info_entry "IMS Registration" "$ims_state" "IMS Registration"

        volte_val=$(cmd_imsswitch_query "$at_port" 2>/dev/null | tr -d '\r' | grep '\^IMSSWITCH:' | head -n 1 | sed 's/.*\^IMSSWITCH:[[:space:]]*//' | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')
        case "$volte_val" in
            0) add_plain_info_entry "VoLTE" "Disabled" "VoLTE" ;;
            1) add_plain_info_entry "VoLTE" "Enabled" "VoLTE" ;;
        esac

        vonr_val=$(cmd_nrimsswitch_query "$at_port" 2>/dev/null | tr -d '\r' | grep '\^NRIMSSWITCH:' | head -n 1 | sed 's/.*\^NRIMSSWITCH:[[:space:]]*//' | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')
        case "$vonr_val" in
            0) add_plain_info_entry "VoNR" "Disabled" "VoNR" ;;
            1) add_plain_info_entry "VoNR" "Enabled" "VoNR" ;;
        esac

        rrc_val=$(cmd_rrcstat_query "$at_port" 2>/dev/null | tr -d '\r' | grep '\^RRCSTAT:' | head -n 1 | sed 's/.*\^RRCSTAT:[[:space:]]*//' | awk -F',' '{gsub(/[ \t]/,"",$2); print $2}')
        case "$rrc_val" in
            0) add_plain_info_entry "RRC State" "Idle" "RRC State" ;;
            1) add_plain_info_entry "RRC State" "Connected" "RRC State" ;;
            2) add_plain_info_entry "RRC State" "Inactive" "RRC State" ;;
        esac

        if [ "$srv_status_num" != "0" ]; then
            qos_cid="${pdp_index:-1}"
            ndis_line=$(cmd_ndisstatqry_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^NDISSTATQRY:[[:space:]]*//p')
            if [ -n "$ndis_line" ]; then
                read -r v4_st v6_st <<EOF
$(printf '%s\n' "$ndis_line" | awk -F',' -v target_cid="$qos_cid" '
    function clean(x) { gsub(/[ \t"]/, "", x); return x }
    {
        lines[++nl] = $0
        if ((NF == 5 || NF == 9) && clean($1) == target_cid && chosen == 0)
            chosen = nl
    }
    END {
        if (nl == 0) exit 0
        pick = (chosen > 0 ? chosen : 1)
        n = split(lines[pick], a, ",")
        v4 = ""; v6 = ""; matched = 0
        for (i = 1; i <= n; i++) {
            u = toupper(clean(a[i]))
            if ((u == "IPV4" || u == "IP") && i >= 4) { v4 = clean(a[i - 3]); matched = 1 }
            else if (u == "IPV6" && i >= 4) { v6 = clean(a[i - 3]); matched = 1 }
            else if (u == "IPV4V6" && i >= 4) { v4 = clean(a[i - 3]); v6 = v4; matched = 1 }
        }
        if (!matched) {
            if (n == 5) { v4 = clean(a[2]) }
            else if (n == 9) { v4 = clean(a[2]); v6 = clean(a[6]) }
            else if (n == 8) { v4 = clean(a[1]); v6 = clean(a[5]) }
            else { v4 = clean(a[1]) }
        }
        printf "%s %s\n", (v4 == "" ? "-" : v4), (v6 == "" ? "-" : v6)
    }')
EOF
                bearer_str=""
                [ "$v4_st" = "1" ] && bearer_str="IPv4"
                [ "$v6_st" = "1" ] && bearer_str="${bearer_str:+$bearer_str / }IPv6"
                [ -z "$bearer_str" ] && bearer_str="Disconnected"
                add_plain_info_entry "PDN Bearer" "$bearer_str" "PDN Bearer Status"
            fi

            case "${submode_name:-$sysmode_name}" in
                *NR*|*5G*|"")
                    snssai_line=$(cmd_c5gnssairdp_query "$at_port" 3 2>/dev/null | tr -d '\r' | sed -n 's/.*+C5GNSSAIRDP:[[:space:]]*//p' | head -n 1)
                    if [ -n "$snssai_line" ]; then
                        snssai_val=$(printf '%s' "$snssai_line" | awk -F'"' '{print $2}')
                        case "$snssai_val" in
                            01|1) snssai_val="${snssai_val} (eMBB)" ;;
                            02|2) snssai_val="${snssai_val} (URLLC)" ;;
                            03|3) snssai_val="${snssai_val} (MIoT)" ;;
                        esac
                        [ -n "$snssai_val" ] && add_plain_info_entry "5G Slice" "$snssai_val" "Allowed S-NSSAI"
                    fi
                    ;;
            esac

            case "${submode_name:-$sysmode_name}" in
                *LTE*|*EN-DC*|"")
                    lendc_line=$(cmd_lendc_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^LENDC:[[:space:]]*//p' | head -n 1)
                    if [ -n "$lendc_line" ]; then
                        endc_str=$(printf '%s' "$lendc_line" | awk -F',' '
                            function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
                            {
                                f2 = trim($2)
                                if (NF >= 5) {
                                    f4 = trim($4); f5 = trim($5)
                                    if (f5 == "1") print "Connected"
                                    else if (f2 == "1" && f4 != "1") print "Available"
                                    else print "Inactive"
                                } else {
                                    if (f2 == "1") print "Connected"
                                    else print "Inactive"
                                }
                            }
                        ')
                        [ -n "$endc_str" ] && add_plain_info_entry "EN-DC Status" "$endc_str" "EN-DC Status"
                    fi
                    ;;
            esac

            qos_line=$(cmd_c5gqosrdp_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*+C5GQOSRDP:[[:space:]]*//p' | awk -F',' -v cid="$qos_cid" '{gsub(/[ \t]/,"",$1); if ($1 == cid) { print; exit }}')
            qos_ambr=""
            if [ -n "$qos_line" ]; then
                qos_5qi=$(printf '%s' "$qos_line" | awk -F',' '{gsub(/[ \t]/,"",$2); print $2}')
                [ -n "$qos_5qi" ] && add_plain_info_entry "5QI" "$qos_5qi" "5QI"
                qos_dl=$(printf '%s' "$qos_line" | awk -F',' '{gsub(/[ \t]/,"",$7); print $7}')
                qos_ul=$(printf '%s' "$qos_line" | awk -F',' '{gsub(/[ \t]/,"",$8); print $8}')
                case "$qos_dl" in ''|*[!0-9]*) qos_dl="" ;; esac
                case "$qos_ul" in ''|*[!0-9]*) qos_ul="" ;; esac
                if [ -n "$qos_dl" ] && [ -n "$qos_ul" ]; then
                    qos_ambr=$(awk "BEGIN{ printf \"DL %.1f Mbps / UL %.1f Mbps\", $qos_dl / 1000, $qos_ul / 1000 }")
                elif [ -n "$qos_dl" ]; then
                    qos_ambr=$(awk "BEGIN{ printf \"DL %.1f Mbps\", $qos_dl / 1000 }")
                elif [ -n "$qos_ul" ]; then
                    qos_ambr=$(awk "BEGIN{ printf \"UL %.1f Mbps\", $qos_ul / 1000 }")
                fi
            fi

            dsambr_line=$(cmd_dsambr_query "$at_port" "$qos_cid" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^DSAMBR:[[:space:]]*//p' | head -n 1)
            if [ -n "$dsambr_line" ]; then
                dsambr_apn=$(printf '%s' "$dsambr_line" | awk -F',' '{gsub(/[ \t"]/,"",$4); print $4}')
                if [ -z "$qos_ambr" ]; then
                    dsambr_dl=$(printf '%s' "$dsambr_line" | awk -F',' '{gsub(/[ \t]/,"",$2); print $2}')
                    dsambr_ul=$(printf '%s' "$dsambr_line" | awk -F',' '{gsub(/[ \t]/,"",$3); print $3}')
                    case "$dsambr_dl" in ''|*[!0-9]*) dsambr_dl="" ;; esac
                    case "$dsambr_ul" in ''|*[!0-9]*) dsambr_ul="" ;; esac
                    if [ -n "$dsambr_dl" ] && [ -n "$dsambr_ul" ]; then
                        qos_ambr=$(awk "BEGIN{ printf \"DL %.1f Mbps / UL %.1f Mbps\", $dsambr_dl / 1000, $dsambr_ul / 1000 }")
                    fi
                fi
            fi
            [ -n "$qos_ambr" ] && add_plain_info_entry "QoS AMBR" "$qos_ambr" "QoS AMBR"
        fi
    fi
    qmodem_append_pdp_apn_info "$dsambr_apn"
}

_get_lockband_nr(){
    local bandcfg=$(cmd_band_query "$at_port")
    local bandtemplate=$(cmd_band_list_query "$at_port")
    local start_flag=0
    IFS=$'\n'
    for line in $bandtemplate; do
        if [ "$start_flag" = 0 ];then
            if [ "${line:0:10}" == "Available:" ];then
                start_flag=1
            fi
            continue
        else
            if [  "${line:0:2}" == "OK" ];then
                break
            fi
        fi
        type_line=$(echo $line | grep '[0-9]* - .*:')
        if [ -n "$type_line" ]; then
            type=$(echo $line | grep -o '[0-9]* - .*:')
            type=${type:4:-1}
            json_add_object $type
            json_add_array "available_band"
            json_close_array
            json_add_array "lock_band"
            json_close_array
            json_close_object
        elif [ -n "$line" ]; then
            band_name=${line##*-}
            band_name=$(echo $band_name | xargs)
            [ -z "$band_name" ] && continue
            case $type in
            "GW")
                band_hex=${line%%-*}
                band_bin=$(echo "obase=2; ibase=16; $band_hex" | bc)
                band_id=$(echo $band_bin | wc -c)
                band_id=$(($band_id - 1))
                ;;
            *)
                band_id=$(echo $band_name |grep -o '^[BbNn][0-9]*' | grep -o '[0-9]*')
                ;;
            esac
            json_select $type
            json_select "available_band"
            add_avalible_band_entry $band_id  ${type}_${band_name}
            json_close_array
            json_close_object
        fi
    done
    for line in $bandcfg; do
        cfg_line=$(echo $line | grep '[0-9]* - ')
        if [ -n "$cfg_line" ]; then
            type=$(echo $cfg_line | cut -d' ' -f3)
            type=${type:0:-1}
            low_band=${cfg_line:11:16}
            high_band=${cfg_line:28:16}
            json_select $type
            json_select "lock_band"
            _mask_to_band _add_lock_band  $low_band $high_band
            json_select ".."
            json_select ".."
        fi
    done
    unset IFS
}

_set_lockband_nr(){
    if [ -z "$lock_band" ]; then
        cmd="AT!BAND=00"
        res=$(cmd_band_reset "$at_port" "00" | tr -d '\r')
        qmodem_select_result
        json_add_string "result" "$res"
        json_add_string "cmd" "$cmd"
        json_close_object
        return
    fi
    case $band_class in
        "GW") band_class=0 ;;
        "LTE") band_class=1 ;;
        "NRNSA") band_class=3 ;;
        "NRSA") band_class=4 ;;
    esac
    bandlist=$(_band_list_to_mask $lock_band)
    [ "$band_class" -eq 0 ] && bandlist=${bandlist:0:16}
    cmd="AT!BAND=0F,1,\"Custom\",$band_class,${bandlist}"
    res=$(cmd_band_set_custom "$at_port" "$band_class" "$bandlist" | tr -d '\r')
    if _huawei_at_ok "$res"; then
        r=$(cmd_band_reset "$at_port" "0F")
    else
        r=$(cmd_band_reset "$at_port" "00")
    fi
    qmodem_select_result
    json_add_string "result" "$res"
    json_add_string "cmd" "$cmd"
    json_close_object
}

_get_temperature(){
    local raw line parsed peak="" sensors=""
    raw=$(cmd_chiptemp_query "$at_port" 2>/dev/null | tr -d '\r' | grep "\^CHIPTEMP:" | head -n 1)
    [ -n "$raw" ] || return 0

    case "$platform" in
        "unisoc")
            line=$(printf '%s\n' "$raw" | awk -F',' '{
                gsub(/[ \t]/, "", $6)
                if ($6 ~ /^-?[0-9]+(\.[0-9]+)?$/) {
                    v = $6 + 0
                    if (v >= -40 && v <= 130) printf "%.2f", v
                }
            }' | sed 's/\.00$//; s/\(\.[0-9]\)0$/\1/')
            [ -n "$line" ] && add_plain_info_entry "temperature" "$line $(printf "\xc2\xb0")C" "Temperature"
            ;;
        "hisilicon")
            parsed=$(printf '%s\n' "$raw" | awk '
                {
                    sub(/^[^:]*:[[:space:]]*/, "", $0)
                    n = split($0, a, ",")
                    has_over = 0
                    deci_cnt = 0
                    numeric_tokens = 0
                    has_nonzero = 0
                    non_zero_max = -1e9
                    for (i = 1; i <= n; i++) {
                        gsub(/[ \t]/, "", a[i])
                        if (a[i] ~ /^-?[0-9]+(\.[0-9]+)?$/) {
                            v = a[i] + 0
                            if (v <= -400 || v >= 1500 || v == 32767 || v == 65534 || v == 65535) {
                                valid[i] = 0
                            } else {
                                valid[i] = 1
                                vals[i] = v
                                numeric_tokens++
                                if (v != 0) {
                                    has_nonzero = 1
                                    if (v > non_zero_max) non_zero_max = v
                                }
                                if (v > 130 && v <= 1400) has_over = 1
                                if (v >= 150 && v <= 1300) deci_cnt++
                            }
                        } else {
                            valid[i] = 0
                        }
                    }
                    if (!has_nonzero) next
                    is_deci = (has_over || deci_cnt >= 6 || numeric_tokens >= 8)
                    max_c = is_deci ? (non_zero_max / 10.0) : non_zero_max
                    allow_zero = (max_c <= 15.0)
                    has_peak = 0
                    peak = 0
                    for (i = 1; i <= n; i++) {
                        if (!valid[i]) continue
                        if (vals[i] == 0 && !allow_zero) continue
                        c = is_deci ? (vals[i] / 10.0) : vals[i]
                        if (c > -40 && c <= 130) {
                            tc[i] = c
                            if (!has_peak || c > peak) {
                                peak = c
                                has_peak = 1
                            }
                        }
                    }
                    if (has_peak) {
                        # MT5700M-CN layout: sub3G,sub6G,MIMO,TCXO,peri1,peri2,ap1,ap2,modem1,modem2,bbp1,bbp2
                        has_rf = 0; has_ap = 0; has_modem = 0; has_bbp = 0
                        rf = 0; ap = 0; modem = 0; bbp = 0
                        for (i = 1; i <= 3; i++) if ((i in tc) && (!has_rf || tc[i] > rf)) { rf = tc[i]; has_rf = 1 }
                        for (i = 7; i <= 8; i++) if ((i in tc) && (!has_ap || tc[i] > ap)) { ap = tc[i]; has_ap = 1 }
                        for (i = 9; i <= 10; i++) if ((i in tc) && (!has_modem || tc[i] > modem)) { modem = tc[i]; has_modem = 1 }
                        for (i = 11; i <= 12; i++) if ((i in tc) && (!has_bbp || tc[i] > bbp)) { bbp = tc[i]; has_bbp = 1 }
                        bd = ""
                        if (has_modem) bd = bd (bd == "" ? "" : " / ") sprintf("Modem %.1f", modem)
                        if (has_ap) bd = bd (bd == "" ? "" : " / ") sprintf("AP %.1f", ap)
                        if (has_bbp) bd = bd (bd == "" ? "" : " / ") sprintf("BBP %.1f", bbp)
                        if (has_rf) bd = bd (bd == "" ? "" : " / ") sprintf("RF %.1f", rf)
                        printf "%.1f|%s\n", peak, bd
                    }
                }
            ')
            if [ -n "$parsed" ]; then
                peak=$(printf '%s' "$parsed" | cut -d'|' -f1 | sed 's/\.0$//')
                sensors=$(printf '%s' "$parsed" | cut -d'|' -f2)
                [ -n "$peak" ] && add_plain_info_entry "temperature" "$peak $(printf "\xc2\xb0")C" "Temperature"
                [ -n "$sensors" ] && add_plain_info_entry "Thermal Sensors" "${sensors} $(printf "\xc2\xb0")C" "Sensor Breakdown"
            fi
            ;;
        *)
            line=$(printf '%s\n' "$raw" | awk -F',' '{
                gsub(/[ \t]/, "", $6)
                if ($6 ~ /^-?[0-9]+(\.[0-9]+)?$/) {
                    v = $6 + 0
                    if (v >= -400 && v <= 1300) printf "%.2f", v / 10
                }
            }' | sed 's/\.00$//; s/\(\.[0-9]\)0$/\1/')
            [ -n "$line" ] && add_plain_info_entry "temperature" "$line $(printf "\xc2\xb0")C" "Temperature"
            ;;
    esac
}

_add_avalible_band(){
    add_avalible_band_entry "$1" "$1"
}

_add_lock_band(){
    json_add_string "" "$1"
}

_mask_to_band()
{
    func=$1
    low_band=$2
    high_band=$3
    low_band=$(_huawei_hex_mask_to_bands "$low_band" 2>/dev/null || true)
    for band in $low_band; do
        $func "$band"
    done
    [ -z "$high_band" ] && return
    high_band=$(_huawei_hex_mask_to_bands "$high_band" 2>/dev/null || true)
    for band in $high_band; do
        $func $((64 + band))
    done
}

_band_list_to_mask()
{
    printf '%s' "$1" | awk '
        BEGIN { hexchars = "0123456789abcdef" }
        { s = s " " $0 }
        END {
            n = split(s, tok, "[,/: \t\r\n]+")
            for (i = 1; i <= n; i++) {
                if (tok[i] ~ /^[0-9]+$/) {
                    v = tok[i] + 0
                    if (v >= 1 && v <= 64) lo[v - 1] = 1
                    else if (v >= 65 && v <= 128) hi[v - 65] = 1
                }
            }
            out_lo = ""; out_hi = ""
            for (nib = 15; nib >= 0; nib--) {
                v1 = (lo[nib*4] ? 1 : 0) + (lo[nib*4+1] ? 2 : 0) + (lo[nib*4+2] ? 4 : 0) + (lo[nib*4+3] ? 8 : 0)
                v2 = (hi[nib*4] ? 1 : 0) + (hi[nib*4+1] ? 2 : 0) + (hi[nib*4+2] ? 4 : 0) + (hi[nib*4+3] ? 8 : 0)
                out_lo = out_lo substr(hexchars, v1 + 1, 1)
                out_hi = out_hi substr(hexchars, v2 + 1, 1)
            }
            print out_lo "," out_hi
        }
    '
}

_parse_hfreqinfo(){
    local hfreqinfo="$1"
    local old_ifs="${IFS-}"
    local had_ifs="${IFS+1}"
    IFS='
'
    for line in $hfreqinfo; do
        rat=$(echo "$line" | awk -F ',' '{gsub(/[ \t]/,"",$2); print $2}')
        band=$(echo "$line" | awk -F ',' '{gsub(/[ \t]/,"",$3); print $3}')
        dl_fcn=$(echo "$line" | awk -F ',' '{gsub(/[ \t]/,"",$4); print $4}')
        dl_freqN=$(echo "$line" | awk -F ',' '{gsub(/[ \t]/,"",$5); print $5}')
        dl_freq=${dl_freqN%?}
        dl_bw=$(echo "$line" | awk -F ',' '{gsub(/[ \t]/,"",$6); if ($6 ~ /^[0-9]+(\.[0-9]+)?$/) printf "%.1f", ($6+0)/1000}')
        up_fcn=$(echo "$line" | awk -F ',' '{gsub(/[ \t]/,"",$7); print $7}')
        up_freqN=$(echo "$line" | awk -F ',' '{gsub(/[ \t]/,"",$8); print $8}')
        up_freq=${up_freqN%?}
        up_bw=$(echo "$line" | awk -F ',' '{gsub(/[ \t]/,"",$9); if ($9 ~ /^[0-9]+(\.[0-9]+)?$/) printf "%.1f", ($9+0)/1000}')
        local dup="FDD"
        if [ -n "$dl_freqN" ] && [ "$dl_freqN" = "$up_freqN" ]; then
            dup="TDD"
        fi
        case "$rat" in
            6)
                _huawei_is_tdd_band "LTE" "$band" && dup="TDD"
                LTE_INFO_BAND="B${band}"
                LTE_INFO_BAND_NUM="$band"
                LTE_INFO_DL_FCN="$dl_fcn"
                LTE_INFO_DL="${dl_freq} @ ${dl_bw}MHz"
                LTE_INFO_UL="${up_freq} @ ${up_bw}MHz"
                LTE_INFO_DUPLEX="$dup"
                ;;
            7)
                _huawei_is_tdd_band "NR" "$band" && dup="TDD"
                NR_INFO_BAND="N${band}"
                NR_INFO_BAND_NUM="$band"
                NR_INFO_DL_FCN="$dl_fcn"
                NR_INFO_DL="${dl_freq} @ ${dl_bw}MHz"
                NR_INFO_UL="${up_freq} @ ${up_bw}MHz"
                NR_INFO_DUPLEX="$dup"
                ;;
            *)
                OTHER_INFO_BAND="${band}"
                OTHER_INFO_DL="${dl_freq} @ ${dl_bw}MHz"
                OTHER_INFO_UL="${up_freq} @ ${up_bw}MHz"
                ;;
        esac
    done
    if [ -n "$had_ifs" ]; then IFS="$old_ifs"; else unset IFS; fi
}

sim_switch_capabilities(){
    json_add_string "supportSwitch" "1"
    if [ "$platform" = "hisilicon" ]; then
        json_add_string "ExtraInfo" "SIM slot state is queried via AT^SCICHG? on HiSilicon modems."
    else
        json_add_string "ExtraInfo" "Huawei Modem does not support querying SIM slot capabilities via AT commands.Slot display may be incorrect."
    fi
    json_add_array "simSlots"
    json_add_string "" "0"
    json_add_string "" "1"
    json_close_array
}

get_sim_slot(){
    sim_slot=$(_huawei_query_sim_slot)
    echo "$sim_slot" > "/tmp/huawei_sim_slot_$config_section"
    json_add_string "sim_slot" "$sim_slot"
}

get_neighborcell(){
    json_add_object "neighborcell"
    json_add_object "Feature"
    if [ "$platform" = "hisilicon" ]; then
        json_add_string "Scan" "1"
        json_add_string "Lock PCI" "1"
        json_add_string "Unlock" "2"
    fi
    json_close_object
    json_add_array "NR"
    json_close_array
    json_add_array "LTE"
    json_close_array
    json_add_object "lockcell_status"
    if [ "$platform" = "hisilicon" ]; then
        local nr_raw lte_raw monnc_out hfreq line rat arfcn pci_hex pci rsrp rsrq sinr cell_band cell_scs
        local fl_band fl_freq fl_scs fl_pci
        nr_raw=$(cmd_nrfreqlock_query "$at_port" 2>/dev/null || true)
        lte_raw=$(cmd_ltefreqlock_query "$at_port" 2>/dev/null || true)
        _huawei_parse_freqlock "$nr_raw" "NRFREQLOCK" >/dev/null 2>&1 || true
        case "$FREQLOCK_MODE" in
            2)
                fl_band=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $1}')
                fl_freq=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $2}')
                fl_scs=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $3}')
                fl_pci=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $4}')
                json_add_string "NR" "locked"
                [ -n "$fl_band" ] && json_add_string "NR_Band" "$fl_band"
                [ -n "$fl_freq" ] && json_add_string "NR_Freq" "$fl_freq"
                [ -n "$fl_scs" ] && json_add_string "NR_SCS" "$fl_scs"
                [ -n "$fl_pci" ] && json_add_string "NR_PCI" "$fl_pci"
                ;;
            1)
                fl_band=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $1}')
                fl_freq=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $2}')
                fl_scs=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $3}')
                json_add_string "NR" "locked"
                [ -n "$fl_band" ] && json_add_string "NR_Band" "$fl_band"
                [ -n "$fl_freq" ] && json_add_string "NR_Freq" "$fl_freq"
                [ -n "$fl_scs" ] && json_add_string "NR_SCS" "$fl_scs"
                ;;
            *)
                json_add_string "NR" "unlock"
                ;;
        esac
        _huawei_parse_freqlock "$lte_raw" "LTEFREQLOCK" >/dev/null 2>&1 || true
        case "$FREQLOCK_MODE" in
            2)
                fl_band=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $1}')
                fl_freq=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $2}')
                fl_pci=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $3}')
                json_add_string "LTE" "locked"
                [ -n "$fl_band" ] && json_add_string "LTE_Band" "$fl_band"
                [ -n "$fl_freq" ] && json_add_string "LTE_Freq" "$fl_freq"
                [ -n "$fl_pci" ] && json_add_string "LTE_PCI" "$fl_pci"
                ;;
            1)
                fl_band=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $1}')
                fl_freq=$(printf '%s' "$FREQLOCK_PARAMS" | awk -F',' '{print $2}')
                json_add_string "LTE" "locked"
                [ -n "$fl_band" ] && json_add_string "LTE_Band" "$fl_band"
                [ -n "$fl_freq" ] && json_add_string "LTE_Freq" "$fl_freq"
                ;;
            *)
                json_add_string "LTE" "unlock"
                ;;
        esac
        json_close_object
        if type qmodem_lockcell_boot_hook_add_json >/dev/null 2>&1; then
            qmodem_lockcell_boot_hook_add_json "$config_section"
        fi
        NR_INFO_BAND_NUM="" NR_INFO_DL_FCN="" LTE_INFO_BAND_NUM="" LTE_INFO_DL_FCN=""
        hfreq=$(cmd_hfreqinfo_query "$at_port" 2>/dev/null | tr -d '\r' | grep "HFREQINFO:" || true)
        [ -n "$hfreq" ] && _parse_hfreqinfo "$hfreq" >/dev/null 2>&1 || true
        monnc_out=$(cmd_monnc_query "$at_port" 2>/dev/null | tr -d '\r' | sed -n 's/.*\^MONNC:[[:space:]]*//p')
        if [ -n "$monnc_out" ]; then
            while IFS= read -r line; do
                [ -n "$line" ] || continue
                rat=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$1); print $1}')
                case "$rat" in
                    NR|LTE) ;;
                    *) continue ;;
                esac
                arfcn=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$2); print $2}')
                pci_hex=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$3); print $3}')
                rsrp=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$4); print $4}')
                rsrq=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$5); print $5}')
                sinr=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t]/,"",$6); print $6}')
                case "$rsrp" in
                    ''|*[!0-9-]*) continue ;;
                esac
                [ "$rsrp" -le -157 ] 2>/dev/null && continue
                pci=$(_huawei_hex_to_dec "$pci_hex" || printf '%s' "$pci_hex")
                cell_band=""
                cell_scs=""
                if [ "$rat" = "NR" ]; then
                    cell_band=$(_huawei_nrarfcn_to_nr_band "$arfcn" "$NR_INFO_DL_FCN" "$NR_INFO_BAND_NUM" 2>/dev/null || true)
                    [ -n "$cell_band" ] && cell_scs=$(_huawei_nr_default_scs "$cell_band" 2>/dev/null || true)
                else
                    cell_band=$(_huawei_earfcn_to_lte_band "$arfcn" 2>/dev/null || true)
                fi
                json_select "$rat"
                json_add_object ""
                json_add_string "arfcn" "$arfcn"
                json_add_string "pci" "$pci"
                [ -n "$cell_band" ] && json_add_string "band" "$cell_band"
                [ -n "$cell_scs" ] && json_add_string "scs" "$cell_scs"
                json_add_string "rsrp" "$rsrp"
                json_add_string "rsrq" "$rsrq"
                json_add_string "sinr" "$sinr"
                json_close_object
                json_select ".."
            done <<EOF
$monnc_out
EOF
        fi
    else
        json_close_object
    fi
    json_close_object
}

set_neighborcell(){
    if [ "$platform" != "hisilicon" ]; then
        qmodem_select_result
        json_add_boolean "success" 0
        json_add_string "status" "unsupported"
        json_add_string "error" "Cell lock is not supported on this modem"
        json_close_object
        return 1
    fi

    local json_param="$1"
    local rat pci arfcn band scs en_boot_hook res="" res1="" res2="" lock_cmd="" ok=0
    rat=$(printf '%s' "$json_param" | jq -r '.rat // empty')
    pci=$(printf '%s' "$json_param" | jq -r '.pci // empty')
    arfcn=$(printf '%s' "$json_param" | jq -r '.arfcn // empty')
    band=$(printf '%s' "$json_param" | jq -r '.band // empty')
    scs=$(printf '%s' "$json_param" | jq -r '.scs // empty')
    en_boot_hook=$(printf '%s' "$json_param" | jq -r '.en_boot_hook // empty')

    if [ -z "$pci" ] && [ -z "$arfcn" ]; then
        res1=$(cmd_nrfreqlock_set "$at_port" "0")
        res2=$(cmd_ltefreqlock_set "$at_port" "0")
        res="${res1},${res2}"
        if _huawei_at_ok "$res1" || _huawei_at_ok "$res2"; then ok=1; fi
        type qmodem_lockcell_boot_hook_clear >/dev/null 2>&1 && qmodem_lockcell_boot_hook_clear "$config_section"
    else
        band=$(printf '%s' "$band" | sed 's/^[[:space:]]*[NnBb]//; s/[[:space:]]*$//')
        if [ -z "$band" ] && [ "$rat" != "1" ]; then
            band=$(_huawei_earfcn_to_lte_band "$arfcn" 2>/dev/null || true)
        fi
        if [ -z "$band" ] && [ "$rat" = "1" ]; then
            local hfreq_nr
            hfreq_nr=$(cmd_hfreqinfo_query "$at_port" 2>/dev/null | tr -d '\r' | grep "HFREQINFO:" || true)
            NR_INFO_BAND_NUM="" NR_INFO_DL_FCN=""
            [ -n "$hfreq_nr" ] && _parse_hfreqinfo "$hfreq_nr" >/dev/null 2>&1 || true
            band=$(_huawei_nrarfcn_to_nr_band "$arfcn" "$NR_INFO_DL_FCN" "$NR_INFO_BAND_NUM" 2>/dev/null || true)
        fi
        if [ -z "$band" ] && [ "$rat" != "1" ]; then
            local hfreq
            hfreq=$(cmd_hfreqinfo_query "$at_port" 2>/dev/null | tr -d '\r' | grep "HFREQINFO:" || true)
            LTE_INFO_BAND_NUM=""
            [ -n "$hfreq" ] && _parse_hfreqinfo "$hfreq" >/dev/null 2>&1 || true
            band="$LTE_INFO_BAND_NUM"
        fi
        case "$band" in ''|*[!0-9]*)
            qmodem_select_result
            json_add_boolean "success" 0
            json_add_string "status" "invalid or missing band"
            json_close_object
            return 1
        ;; esac
        case "$arfcn" in ''|*[!0-9]*)
            qmodem_select_result
            json_add_boolean "success" 0
            json_add_string "status" "invalid or missing arfcn"
            json_close_object
            return 1
        ;; esac
        case "$pci" in ''|*[!0-9]*)
            qmodem_select_result
            json_add_boolean "success" 0
            json_add_string "status" "invalid or missing pci"
            json_close_object
            return 1
        ;; esac
        if [ "$rat" = "1" ]; then
            case "$scs" in
                0|1|2|3|4) ;;
                15) scs="0" ;;
                30) scs="1" ;;
                60) scs="2" ;;
                120) scs="3" ;;
                240) scs="4" ;;
                *) scs=$(_huawei_nr_default_scs "$band") ;;
            esac
            lock_cmd="AT^NRFREQLOCK=2,0,1,\"${band}\",\"${arfcn}\",\"${scs}\",\"${pci}\""
            res=$(cmd_nrfreqlock_set "$at_port" "2,0,1,\"${band}\",\"${arfcn}\",\"${scs}\",\"${pci}\"")
        else
            lock_cmd="AT^LTEFREQLOCK=2,0,1,\"${band}\",\"${arfcn}\",\"${pci}\""
            res=$(cmd_ltefreqlock_set "$at_port" "2,0,1,\"${band}\",\"${arfcn}\",\"${pci}\"")
        fi
        _huawei_at_ok "$res" && ok=1
        if [ "$ok" = "1" ] && type qmodem_lockcell_boot_hook_sync >/dev/null 2>&1; then
            qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lock_cmd"
        fi
    fi

    qmodem_select_result
    json_add_boolean "success" "$ok"
    json_add_string "status" "$res"
    json_add_string "setlockcell" "$res"
    json_add_string "rat" "$rat"
    json_add_string "pci" "$pci"
    json_add_string "arfcn" "$arfcn"
    json_add_string "band" "$band"
    json_add_string "scs" "$scs"
    [ -n "$lock_cmd" ] && json_add_string "cmd" "$lock_cmd"
    if type qmodem_bool_enabled >/dev/null 2>&1 && qmodem_bool_enabled "$(uci -q get "qmodem.${config_section}.lockcell_boot_hook_enabled")"; then
        json_add_boolean "boot_hook_enabled" 1
    else
        json_add_boolean "boot_hook_enabled" 0
    fi
    json_close_object
}

set_sim_slot(){
    local sim_slot=$1
    local dir response="" rc=1
    case "$sim_slot" in
        0|1) ;;
        *)
            json_add_boolean "success" 0
            json_add_string "result" "invalid_sim_slot"
            return 1
            ;;
    esac
    case $platform in
        "unisoc")
            response=$(cmd_simswitch_set "$at_port" "$sim_slot" | xargs)
            ;;
        "hisilicon")
            case $sim_slot in
                "0") response=$(cmd_scichg "$at_port" 0 1 | xargs) ;;
                "1") response=$(cmd_scichg "$at_port" 1 0 | xargs) ;;
            esac
            ;;
    esac
    if _huawei_at_ok "$response"; then
        echo "$sim_slot" > "/tmp/huawei_sim_slot_$config_section"
        dir=$(_huawei_static_cache_dir 2>/dev/null || true)
        [ -n "$dir" ] && rm -rf "$dir"
        json_add_boolean "success" 1
        rc=0
    else
        json_add_boolean "success" 0
    fi
    json_add_string "result" "$response"
    return "$rc"
}
