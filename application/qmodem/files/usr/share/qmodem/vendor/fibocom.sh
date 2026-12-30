#!/bin/sh
# Copyright (C) 2023 Siriling <siriling@qq.com>
# Copyright (C) 2025 Fujr <fjrcn@outlook.com>
_Vendor="fibocom"
_Author="Siriling Fujr"
_Maintainer="Fujr <fjrcn@outlook.com>"
source "${QMODEM_HOME:-/usr/share/qmodem}/generic.sh"
source "${QMODEM_HOME:-/usr/share/qmodem}/cmds/fibocom.sh"

vendor_get_disabled_features(){
    json_add_string "" ""
}

debug_subject="fibocom_ctrl"

_FIBOCOM_COPS_CACHE=""
_FIBOCOM_COPS_LOADED=0

_fibocom_ensure_cops_cache()
{
    if [ "${_FIBOCOM_COPS_LOADED:-0}" != "1" ]; then
        _FIBOCOM_COPS_CACHE=$(cmd_cops_query "$at_port" 2>/dev/null || true)
        _FIBOCOM_COPS_LOADED=1
    fi
}

_fibocom_static_cache_dir()
{
    local _sec="${config_section:-default}"
    _sec=$(printf '%s' "$_sec" | tr -c 'A-Za-z0-9_-' '_')
    printf '%s/qmodem_fibocom_static_%s' "${QMODEM_TMP_DIR:-/tmp}" "$_sec"
}

_fibocom_static_cache_get()
{
    local _key="$1" _slot="${2:-0}" _file _line _prefix
    _file="$(_fibocom_static_cache_dir)/${_key}"
    [ -r "$_file" ] || return 1
    _prefix="1|${_slot}|"
    _line=$(cat "$_file" 2>/dev/null) || return 1
    case "$_line" in
        "${_prefix}"*)
            printf '%s' "${_line#$_prefix}"
            return 0
            ;;
    esac
    return 1
}

_fibocom_static_cache_set()
{
    local _key="$1" _val="$2" _slot="${3:-0}" _dir _file
    [ -n "$_val" ] || return 0
    _dir=$(_fibocom_static_cache_dir)
    mkdir -p "$_dir" 2>/dev/null || return 0
    _file="${_dir}/${_key}"
    printf '1|%s|%s\n' "$_slot" "$_val" > "${_file}.tmp.$$" 2>/dev/null &&
        mv -f "${_file}.tmp.$$" "$_file" 2>/dev/null || rm -f "${_file}.tmp.$$"
}

fibocom_is_invalid_hex()
{
    local _h
    _h=$(printf '%s' "$1" | tr -d '\r" ' | tr 'a-f' 'A-F')
    _h="${_h#0X}"
    case "$_h" in
        '') return 0 ;;
    esac
    # Strip leading zeros so 00FFFFFFF matches FFFFFFF sentinel
    _h=$(printf '%s' "$_h" | sed 's/^0*//')
    case "$_h" in
        ''|FFFF|FFFFFF|FFFFFFF|FFFFFFFF|FFFFFFFFF) return 0 ;;
    esac
    return 1
}

fibocom_is_invalid_sig()
{
    local _v
    _v=$(printf '%s' "$1" | tr -d '\r" ')
    case "$_v" in
        ''|255|-255|99) return 0 ;;
        -[0-9]*|[0-9]*)
            case "${_v#-}" in
                ''|*[!0-9]*) return 0 ;;
            esac
            return 1
            ;;
        *) return 0 ;;
    esac
}

fibocom_modulation_name()
{
    local _m
    _m=$(printf '%s' "$1" | tr -d '\r" ')
    case "$_m" in
        0) printf 'BPSK' ;;
        1) printf 'QPSK' ;;
        2) printf '16QAM' ;;
        3) printf '64QAM' ;;
        4) printf '256QAM' ;;
        5) printf '1024QAM' ;;
    esac
}

fibocom_arfcn_to_band()
{
    local _rat="$1" _a
    _a=$(printf '%s' "$2" | tr -d '\r" ')
    fibocom_is_uint "$_a" || return 0
    awk -v rat="$_rat" -v v="$_a" 'BEGIN {
        v = v + 0
        if (rat == "LTE") {
            if (v < 600) print 1
            else if (v < 1200) print 2
            else if (v < 1950) print 3
            else if (v < 2400) print 4
            else if (v < 2650) print 5
            else if (v < 2750) print 6
            else if (v < 3450) print 7
            else if (v < 3800) print 8
            else if (v < 4150) print 9
            else if (v < 4750) print 10
            else if (v < 4950) print 11
            else if (v >= 5010 && v < 5180) print 12
            else if (v >= 5180 && v < 5280) print 13
            else if (v >= 5280 && v < 5380) print 14
            else if (v >= 5730 && v < 5850) print 17
            else if (v >= 5850 && v < 6000) print 18
            else if (v >= 6000 && v < 6150) print 19
            else if (v >= 6150 && v < 6450) print 20
            else if (v >= 6450 && v < 6600) print 21
            else if (v >= 6600 && v < 7400) print 22
            else if (v >= 7500 && v < 7700) print 23
            else if (v >= 7700 && v < 8040) print 24
            else if (v >= 8040 && v < 8690) print 25
            else if (v >= 8690 && v < 9040) print 26
            else if (v >= 9040 && v < 9210) print 27
            else if (v >= 9210 && v < 9660) print 28
            else if (v >= 9660 && v < 9770) print 29
            else if (v >= 9770 && v < 9870) print 30
            else if (v >= 9870 && v < 9920) print 31
            else if (v >= 9920 && v < 10360) print 32
            else if (v >= 36000 && v < 36200) print 33
            else if (v >= 36200 && v < 36350) print 34
            else if (v >= 36350 && v < 36950) print 35
            else if (v >= 36950 && v < 37550) print 36
            else if (v >= 37550 && v < 37750) print 37
            else if (v >= 37750 && v < 38250) print 38
            else if (v >= 38250 && v < 38650) print 39
            else if (v >= 38650 && v < 39650) print 40
            else if (v >= 39650 && v < 41590) print 41
            else if (v >= 41590 && v < 43590) print 42
            else if (v >= 43590 && v < 45590) print 43
            else if (v >= 45590 && v < 46590) print 44
            else if (v >= 46590 && v < 46790) print 45
            else if (v >= 46790 && v < 54540) print 46
            else if (v >= 55240 && v < 56740) print 48
            else if (v >= 65536 && v < 66436) print 65
            else if (v >= 66436 && v < 67336) print 66
            else if (v >= 67536 && v < 67836) print 68
            else if (v >= 67836 && v < 68336) print 69
            else if (v >= 68336 && v < 68586) print 70
            else if (v >= 68586 && v < 68936) print 71
        } else if (rat == "NR") {
            if (v >= 422000 && v <= 434000) print 1
            else if (v >= 386000 && v <= 398000) print 2
            else if (v >= 361000 && v <= 376000) print 3
            else if (v >= 173800 && v <= 178800) print 5
            else if (v >= 524000 && v <= 538000) print 7
            else if (v >= 185000 && v <= 192000) print 8
            else if (v >= 145800 && v <= 149200) print 12
            else if (v >= 158200 && v <= 164200) print 20
            else if (v >= 386000 && v <= 399000) print 25
            else if (v >= 151600 && v <= 160600) print 28
            else if (v >= 402000 && v <= 405000) print 34
            else if (v >= 514000 && v <= 524000) print 38
            else if (v >= 376000 && v <= 384000) print 39
            else if (v >= 460000 && v <= 480000) print 40
            else if (v >= 499200 && v <= 537999) print 41
            else if (v >= 422000 && v <= 440000) print 66
            else if (v >= 123400 && v <= 130400) print 71
            else if (v >= 620000 && v <= 653333) print 78
            else if (v >= 620000 && v <= 680000) print 77
            else if (v >= 693334 && v <= 733333) print 79
            else if (v >= 2054166 && v <= 2104165) print 257
            else if (v >= 2016667 && v <= 2070832) print 258
            else if (v >= 2229166 && v <= 2279165) print 260
            else if (v >= 2070833 && v <= 2084999) print 261
        }
    }'
}

fibocom_is_fm350_gl16()
{
    [ "$platform" = "mediatek" ] || return 1
    local _rev=""
    _rev=$(_fibocom_static_cache_get "revision" "0" 2>/dev/null || true)
    case "$_rev" in
        11600*) return 0 ;;
    esac
    return 1
}

fibocom_gtact_settle()
{
    if [ "$platform" = "mediatek" ] && [ "${QMODEM_TEST_NO_SLEEP:-0}" != "1" ]; then
        sleep 3
    fi
}

fibocom_is_uint()
{
    case "$1" in
        ''|*[!0-9]*)
            return 1
            ;;
        *)
            return 0
            ;;
    esac
}

fibocom_uses_empty_gtact_fields()
{
    local model="${QMODEM_TESTCASE_MODEL:-}"

    [ "$platform" = "qualcomm" ] || return 1
    [ -z "$model" ] && model=$(uci -q get "qmodem.${config_section}.name" 2>/dev/null)
    case "$(echo "$model" | tr '[:upper:]' '[:lower:]')" in
        fm150|fm150-*) return 1 ;;
        *) return 0 ;;
    esac
}

fibocom_hex_to_dec()
{
    local value=$(echo "$1" | tr -d '\r" ')

    [ -z "$value" ] && return

    case "$value" in
        0x*|0X*)
            value="${value#0x}"
            value="${value#0X}"
            ;;
    esac

    case "$value" in
        *[!0-9A-Fa-f]*)
            echo "$1"
            return
            ;;
    esac

    printf "%d" "0x$value" 2>/dev/null || echo "$1"
}

fibocom_normalize_nr_band()
{
    local band=$(echo "$1" | tr -d '\r" ')

    [ -z "$band" ] && return
    band="${band#n}"
    band="${band#N}"

    if fibocom_is_uint "$band"; then
        if [ "$band" -ge 5000 ]; then
            echo "$band"
        else
            echo "50$band"
        fi
    else
        echo "$1"
    fi
}

fibocom_normalize_band_list()
{
    echo "$1" | tr ':' ',' | tr ' ' ',' | awk -F',' '
        {
            for (i = 1; i <= NF; i++) {
                gsub(/^[ \t\r"]+|[ \t\r"]+$/, "", $i)
                if ($i != "" && $i != "null")
                    print $i
            }
        }' | sort -n | uniq | tr '\n' ',' | sed 's/,$//'
}

fibocom_gtact_band_code()
{
    local rat="$1"
    local band=$(echo "$2" | tr -d '\r" nNB ')

    [ -z "$band" ] && return

    case "$rat" in
        "LTE")
            if fibocom_is_uint "$band" && [ "$band" -lt 100 ]; then
                band=$((band + 100))
            fi
            ;;
        "NR")
            if fibocom_is_uint "$band" && [ "$band" -lt 5000 ]; then
                for nr_code in $(echo "$ALL_NR_CODES" | tr ',' ' '); do
                    if [ "$(fibocom_gtact_band_display "NR" "$nr_code")" = "$band" ]; then
                        echo "$nr_code"
                        return
                    fi
                done
                if [ "$band" -lt 10 ]; then
                    band=$((band + 500))
                else
                    band=$((band + 5000))
                fi
            fi
            ;;
    esac

    echo "$band"
}

fibocom_gtact_band_display()
{
    local rat="$1"
    local band=$(echo "$2" | tr -d '\r" ')

    [ -z "$band" ] && return

    case "$rat" in
        "LTE")
            if fibocom_is_uint "$band" && [ "$band" -ge 100 ]; then
                band=$((band - 100))
            fi
            ;;
        "NR")
            if fibocom_is_uint "$band"; then
                if [ "$band" -ge 5000 ]; then
                    band=$((band - 5000))
                elif [ "$band" -ge 500 ]; then
                    band=$((band - 500))
                fi
            fi
            ;;
    esac

    echo "$band"
}

fibocom_gtact_encode_list()
{
    local rat="$1"
    local list="$2"
    local out="" code

    for band in $(echo "$list" | tr ',' ' '); do
        code=$(fibocom_gtact_band_code "$rat" "$band")
        [ -n "$code" ] && out="${out},${code}"
    done

    fibocom_normalize_band_list "${out#,}"
}

fibocom_gtact_add_available_band()
{
    local rat="$1"
    local raw_band="$2"
    local band

    [ -z "$raw_band" ] && return

    band=$(fibocom_gtact_band_display "$rat" "$raw_band")
    [ -z "$band" ] && return

    json_select "$rat"
    json_select "available_band"
    case "$rat" in
        "UMTS")
            add_avalible_band_entry "$band" "UMTS_$band"
            ;;
        "LTE")
            add_avalible_band_entry "$band" "LTE_B$band"
            ;;
        "NR")
            add_avalible_band_entry "$band" "NR_N$band"
            ;;
    esac
    json_select ".."
    json_select ".."
}

fibocom_gtact_add_lock_band()
{
    local raw_band=$(echo "$1" | tr -d '\r" ')
    local rat band

    [ -z "$raw_band" ] && return
    fibocom_is_uint "$raw_band" || return

    if [ "$raw_band" -lt 100 ]; then
        rat="UMTS"
    elif [ "$raw_band" -lt 500 ]; then
        rat="LTE"
    else
        rat="NR"
    fi

    band=$(fibocom_gtact_band_display "$rat" "$raw_band")
    [ -z "$band" ] && return

    json_select "$rat"
    json_select "lock_band"
    json_add_string "" "$band"
    json_select ".."
    json_select ".."
}

fibocom_gtact_parse_current_bands()
{
    local band_params=$(echo "$1" | grep "+GTACT:" | head -n1 | sed 's/+GTACT:[ ]*//' | tr -d '\r')
    local first second third rest has_explicit_bands=0

    first=$(echo "$band_params" | cut -d',' -f1 | tr -d ' ')
    second=$(echo "$band_params" | cut -d',' -f2 | tr -d ' ')
    third=$(echo "$band_params" | cut -d',' -f3 | tr -d ' ')
    GTACT_PARAM2="$second"
    GTACT_PARAM3="$third"
    rest=$(echo "$band_params" | cut -d',' -f4- | tr -d '\r')
    [ -z "$rest" ] || [ "$rest" = "$band_params" ] && rest=""

    for b in $(echo "$rest" | tr ',' ' '); do
        b=$(echo "$b" | tr -d '\r" ')
        if fibocom_is_uint "$b"; then
            has_explicit_bands=1
            break
        fi
    done

    if [ "$has_explicit_bands" = "0" ]; then
        case "$first" in
            "1") umts_bands="$ALL_UMTS_CODES"; lte_bands=""; nr_bands="" ;;
            "2") umts_bands=""; lte_bands="$ALL_LTE_CODES"; nr_bands="" ;;
            "4") umts_bands="$ALL_UMTS_CODES"; lte_bands="$ALL_LTE_CODES"; nr_bands="" ;;
            "14") umts_bands=""; lte_bands=""; nr_bands="$ALL_NR_CODES" ;;
            "16") umts_bands="$ALL_UMTS_CODES"; lte_bands=""; nr_bands="$ALL_NR_CODES" ;;
            "17") umts_bands=""; lte_bands="$ALL_LTE_CODES"; nr_bands="$ALL_NR_CODES" ;;
            "10"|"20") umts_bands="$ALL_UMTS_CODES"; lte_bands="$ALL_LTE_CODES"; nr_bands="$ALL_NR_CODES" ;;
        esac
    fi

    for b in $(echo "$rest" | tr ',' ' '); do
        b=$(echo "$b" | tr -d '\r" ')
        [ -z "$b" ] && continue
        fibocom_is_uint "$b" || continue

        if [ "$b" -lt 100 ]; then
            umts_bands="${umts_bands},$b"
        elif [ "$b" -lt 500 ]; then
            lte_bands="${lte_bands},$b"
        else
            nr_bands="${nr_bands},$b"
        fi
    done

    umts_bands=$(fibocom_normalize_band_list "$umts_bands")
    lte_bands=$(fibocom_normalize_band_list "$lte_bands")
    nr_bands=$(fibocom_normalize_band_list "$nr_bands")
}

fibocom_gtact_extract_available_group()
{
    local response="$1"
    local group="$2"

    echo "$response" | grep "+GTACT:" | head -n1 | awk -v group="$group" -F'[()]' '
        {
            count = 0
            for (i = 2; i <= NF; i += 2) {
                count++
                if (count == group) {
                    print $i
                    exit
                }
            }
        }' | tr -d ' '
}

fibocom_gtact_load_available_bands()
{
    local response="$1"

    ALL_UMTS_CODES=$(fibocom_normalize_band_list "$(fibocom_gtact_extract_available_group "$response" 5)")
    ALL_LTE_CODES=$(fibocom_normalize_band_list "$(fibocom_gtact_extract_available_group "$response" 6)")
    ALL_NR_CODES=$(fibocom_normalize_band_list "$(fibocom_gtact_extract_available_group "$response" 9)")

    [ -z "$ALL_UMTS_CODES" ] && ALL_UMTS_CODES="1,2,4,5,6,8,19"
    [ -z "$ALL_LTE_CODES" ] && ALL_LTE_CODES="101,103,105,107,108,120,128,132,138,140,141,142,143,148,166"
    [ -z "$ALL_NR_CODES" ] && ALL_NR_CODES="5001,5003,5005,5007,5008,5020,5028,5038,5040,5041,5048,5066,5077,5078,5079"
}

fibocom_gtact_network_prefer_from_bands()
{
    local has_umts=0 has_lte=0 has_nr=0

    [ -n "$umts_bands" ] && has_umts=1
    [ -n "$lte_bands" ] && has_lte=1
    [ -n "$nr_bands" ] && has_nr=1

    if [ "$has_umts" = "1" ] && [ "$has_lte" = "1" ] && [ "$has_nr" = "1" ]; then
        echo "20"
    elif [ "$has_umts" = "1" ] && [ "$has_lte" = "1" ]; then
        echo "4"
    elif [ "$has_umts" = "1" ] && [ "$has_nr" = "1" ]; then
        echo "16"
    elif [ "$has_lte" = "1" ] && [ "$has_nr" = "1" ]; then
        echo "17"
    elif [ "$has_nr" = "1" ]; then
        echo "14"
    elif [ "$has_lte" = "1" ]; then
        echo "2"
    elif [ "$has_umts" = "1" ]; then
        echo "1"
    else
        echo "20"
    fi
}

fibocom_gtact_params()
{
    local network_prefer_num="$1"
    local bands_str="$2"
    local rat_count=0

    [ -n "$umts_bands" ] && rat_count=$((rat_count + 1))
    [ -n "$lte_bands" ] && rat_count=$((rat_count + 1))
    [ -n "$nr_bands" ] && rat_count=$((rat_count + 1))

    if [ -z "$bands_str" ]; then
        echo "${network_prefer_num}"
    elif [ "$rat_count" -gt 1 ]; then
        echo "${network_prefer_num},${GTACT_PARAM2:-6},${GTACT_PARAM3:-3},$bands_str"
    else
        echo "${network_prefer_num},,,$bands_str"
    fi
}

fibocom_gtact_lock_params()
{
    local network_prefer_num bands_str

    if [ "$platform" = "mediatek" ] && { [ "$band_class" = "LTE" ] || [ "$band_class" = "NR" ]; }; then
        umts_bands=""
        [ -n "$lte_bands" ] || lte_bands="$ALL_LTE_CODES"
        [ -n "$nr_bands" ] || nr_bands="$ALL_NR_CODES"
        bands_str=$(fibocom_normalize_band_list "$lte_bands,$nr_bands")
        echo "17,6,6,$bands_str"
        return
    fi

    if fibocom_uses_empty_gtact_fields && { [ "$band_class" = "LTE" ] || [ "$band_class" = "NR" ]; }; then
        umts_bands=""
        [ -n "$lte_bands" ] || lte_bands="$ALL_LTE_CODES"
        [ -n "$nr_bands" ] || nr_bands="$ALL_NR_CODES"
        bands_str=$(fibocom_normalize_band_list "$lte_bands,$nr_bands")
        echo "17,,,$bands_str"
        return
    fi

    bands_str=$(fibocom_normalize_band_list "$umts_bands,$lte_bands,$nr_bands")
    network_prefer_num=$(fibocom_gtact_network_prefer_from_bands)
    fibocom_gtact_params "$network_prefer_num" "$bands_str"
}

#获取拨号模式
# $1:AT串口
# $2:平台
get_mode()
{
    local mode_num=$(cmd_gtusbmode_query "$at_port" | grep "+GTUSBMODE:" | sed 's/+GTUSBMODE: //g' | sed 's/\r//g')

    local mode
    case "$platform" in
        "lte"|\
        "qualcomm")
            case "$mode_num" in
                "17") mode="qmi" ;; #-
                "31") mode="qmi" ;; #-
                "32") mode="qmi" ;;
                "34") mode="qmi" ;;
                # "32") mode="gobinet" ;;
                "18") mode="ecm" ;;
                "23") mode="ecm" ;; #-
                "33") mode="ecm" ;; #-
                "35") mode="ecm" ;; #-
                "29") mode="mbim" ;; #-
                "30") mode="mbim" ;;
                "24") mode="rndis" ;;
                "18") mode="ncm" ;;
                *) mode="$mode_num" ;;
            esac
        ;;
        "unisoc")
            case "$mode_num" in
                "31") mode="ncm" ;;
                "32") mode="ecm" ;;
                "33") mode="rndis" ;;
                "34") mode="ecm" ;;
                "35") mode="ecm" ;; #-
                "40") mode="mbim" ;;
                "41") mode="mbim" ;; #-
                "38") mode="rndis" ;;
                "39") mode="rndis" ;; #-
                "36") mode="ncm" ;;
                "37") mode="ncm" ;; #-
                *) mode="$mode_num" ;;
            esac
        ;;
        "mediatek")
            case "$mode_num" in
                "29") mode="mbim" ;;
                "40") mode="rndis" ;; #-
                "41") mode="rndis" ;;
                *) mode="$mode_num" ;;
            esac
            driver=$(get_driver)
            case "$driver" in
                "mtk_pcie")
                    mode="mbim" ;;
            esac
        ;;
        *)
            mode="$mode_num"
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

#设置拨号模式
set_mode()
{
    local mode_config=$1
    case "$platform" in
        "qualcomm")
            case "$mode_config" in
                "qmi") mode_num="32" ;;
                # "gobinet")  mode_num="32" ;;
                "ecm") mode_num="18" ;;
                "mbim") mode_num="30" ;;
                "rndis") mode_num="24" ;;
                "ncm") mode_num="18" ;;
                *) mode_num="32" ;;
            esac
        ;;
        "unisoc")
            case "$mode_config" in
                "ecm") mode_num="34" ;;
                "mbim") mode_num="40" ;;
                "rndis") mode_num="38" ;;
                "ncm") mode_num="36" ;;
                *) mode_num="34" ;;
            esac
        ;;
        "mediatek")
            case "$mode_config" in
                # "mbim") mode_num="40" ;;
                # "rndis") mode_num="40" ;;
                "rndis") mode_num="41" ;;
                *) mode_num="41" ;;
            esac
        ;;
        "lte")
            case "$mode_config" in
                    "qmi") mode_num="17" ;;
                    "ecm") mode_num="18" ;;
                    "rndis") mode_num="24" ;;
                    "ncm") mode_num="18" ;;
                    *) mode_num="32" ;;
                esac
            ;;
        *)
            mode_num="32"
        ;;
    esac

    #设置模组
    res=$(cmd_gtusbmode_set "$at_port" "$mode_num")
    qmodem_select_result
    json_add_string "set_mode" "$res"
    json_add_string "mode" "$mode_config"
    json_close_object
}

# Read the first RAT value independently of spacing and serial CRLF framing.
fibocom_gtact_rat()
{
    awk -F'[:,]' '/^[[:space:]]*\+GTACT:/ {
        gsub(/[[:space:]]/, "", $2)
        print $2
        exit
    }'
}

#获取网络偏好
get_network_prefer_nr()
{
    local network_prefer_num=$(cmd_gtact_query "$at_port" | fibocom_gtact_rat)
    
    local network_prefer_3g="0";
    local network_prefer_4g="0";
    local network_prefer_5g="0";

    #匹配不同的网络类型
    case "$network_prefer_num" in
        "1") network_prefer_3g="1" ;;
        "2") network_prefer_4g="1" ;;
        "4")
            network_prefer_3g="1"
            network_prefer_4g="1"
        ;;
        "10")
            network_prefer_3g="1"
            network_prefer_4g="1"
            network_prefer_5g="1"
        ;;
        "14") network_prefer_5g="1" ;;
        "16")
            network_prefer_3g="1"
            network_prefer_5g="1"
        ;;
        "17")
            network_prefer_4g="1"
            network_prefer_5g="1"
        ;;
        "20")
            network_prefer_3g="1"
            network_prefer_4g="1"
            network_prefer_5g="1"
        ;;
        *)
            json_add_string "error" "Invalid or unsupported GTACT response"
            return 1
        ;;
    esac

    json_add_object network_prefer
    json_add_string 3G $network_prefer_3g
    json_add_string 4G $network_prefer_4g
    json_add_string 5G $network_prefer_5g
    json_close_object
}

fibocom_gtact_set_result()
{
    if printf '%s\n' "$1" | tr -d '\r' | grep -qE '^[[:space:]]*OK[[:space:]]*$' &&
       ! printf '%s\n' "$1" | grep -q 'ERROR'; then
        json_add_boolean "success" 1
    else
        json_add_boolean "success" 0
    fi
}

#设置网络偏好
# $1:网络偏好配置
set_network_prefer_nr()
{
    local bands_str

    network_prefer_3g=$(echo $1 |jq -r 'contains(["3G"])')
    network_prefer_4g=$(echo $1 |jq -r 'contains(["4G"])')
    network_prefer_5g=$(echo $1 |jq -r 'contains(["5G"])')
    count=$(echo $1 |jq -r 'length')
    case "$count" in
        "1")
            if [ "$network_prefer_3g" = "true" ]; then
                network_prefer_num="1"
            elif [ "$network_prefer_4g" = "true" ]; then
                network_prefer_num="2"
            elif [ "$network_prefer_5g" = "true" ]; then
                network_prefer_num="14"
            fi
        ;;
        "2")
            if [ "$network_prefer_4g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                network_prefer_num="17"
            elif [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                network_prefer_num="16"
            elif [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_4g" = "true" ]; then
                network_prefer_num="4"
            elif [ "$network_prefer_4g" = "true" ]; then
                network_prefer_num="2"
            elif [ "$network_prefer_5g" = "true" ]; then
                network_prefer_num="14"
            else
                network_prefer_num="20"
            fi
        ;;
        "3") network_prefer_num="20" ;;
        *) network_prefer_num="20" ;;
    esac

    get_lockband_config_res=$(cmd_gtact_query "$at_port" | grep "+GTACT:" | head -n1)
    get_available_band_res=$(cmd_gtact_list_query "$at_port" | grep "+GTACT:" | head -n1)
    fibocom_gtact_load_available_bands "$get_available_band_res"
    umts_bands=""
    lte_bands=""
    nr_bands=""
    fibocom_gtact_parse_current_bands "$get_lockband_config_res"

    [ "$network_prefer_3g" = "true" ] || umts_bands=""
    [ "$network_prefer_4g" = "true" ] || lte_bands=""
    [ "$network_prefer_5g" = "true" ] || nr_bands=""

    [ "$network_prefer_3g" = "true" ] && [ -z "$umts_bands" ] && umts_bands="$ALL_UMTS_CODES"
    [ "$network_prefer_4g" = "true" ] && [ -z "$lte_bands" ] && lte_bands="$ALL_LTE_CODES"
    [ "$network_prefer_5g" = "true" ] && [ -z "$nr_bands" ] && nr_bands="$ALL_NR_CODES"

    bands_str=$(fibocom_normalize_band_list "$umts_bands,$lte_bands,$nr_bands")
    if fibocom_is_fm350_gl16; then
        # FM350-GL-16 (11600*) is LTE/WCDMA-only and expects 4,3,2,0 instead of 20,...
        if [ "$network_prefer_num" = "20" ] || [ "$network_prefer_num" = "10" ]; then
            gtact_params="4,3,2,0"
        elif [ "$network_prefer_num" = "4" ] && [ -z "$nr_bands" ]; then
            gtact_params="4,3,2,0"
        else
            gtact_params=$(fibocom_gtact_params "${network_prefer_num:-4}" "$bands_str")
        fi
    else
        gtact_params=$(fibocom_gtact_params "${network_prefer_num:-20}" "$bands_str")
    fi

    res=$(cmd_gtact_set "$at_port" "$gtact_params")
    fibocom_gtact_settle
    qmodem_select_result
    json_add_string "status" "$res"
    fibocom_gtact_set_result "$res"
    json_add_string "command" "AT+GTACT=$gtact_params"
    json_close_object
}

#获取网络偏好
get_network_prefer_lte()
{
    local network_prefer_num=$(cmd_gtact_query "$at_port" | fibocom_gtact_rat)
    
    local network_prefer_3g="0";
    local network_prefer_4g="0";

    #匹配不同的网络类型
    case "$network_prefer_num" in
        "1") network_prefer_3g="1" ;;
        "2") network_prefer_4g="1" ;;
        "4")
            network_prefer_3g="1"
            network_prefer_4g="1"
        ;;
        "10")
            network_prefer_3g="1"
            network_prefer_4g="1"
        ;;
        *)
            json_add_string "error" "Invalid or unsupported GTACT response"
            return 1
        ;;
    esac

    json_add_object network_prefer
    json_add_string 3G $network_prefer_3g
    json_add_string 4G $network_prefer_4g
    json_close_object
}

#设置网络偏好
# $1:网络偏好配置
set_network_prefer_lte()
{
    network_prefer_3g=$(echo $1 |jq -r 'contains(["3G"])')
    network_prefer_4g=$(echo $1 |jq -r 'contains(["4G"])')
    count=$(echo $1 |jq -r 'length')
    case "$count" in
        "1")
            if [ "$network_prefer_3g" = "true" ]; then
                network_prefer_num="1"
            elif [ "$network_prefer_4g" = "true" ]; then
                network_prefer_num="2"
            fi
        ;;
        "2")
            if [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_4g" = "true" ]; then
                network_prefer_num="10"
            fi
        ;;
        *) network_prefer_num="10" ;;
    esac

    #设置模组
    res=$(cmd_gtact_set "$at_port" "$network_prefer_num")
    qmodem_select_result
    json_add_string "status" "$res"
    fibocom_gtact_set_result "$res"
    json_add_string raw "$1"
    json_add_string "network_prefer_num" "$network_prefer_num"
    json_add_string "network_prefer_3g" "$network_prefer_3g"
    json_add_string "network_prefer_4g" "$network_prefer_4g"
    json_close_object
}

get_network_prefer()
{
    case $platform in
        "qualcomm")
            get_network_prefer_nr
            ;;
        "unisoc")
            get_network_prefer_nr
            ;;
        "mediatek")
            get_network_prefer_nr
            ;;
        "lte")
            get_network_prefer_lte
            ;;
        *)
            get_network_prefer_nr
            ;;
    esac
}

set_network_prefer()
{
    case $platform in
        "qualcomm")
            set_network_prefer_nr $1
            ;;
        "unisoc")
            set_network_prefer_nr $1
            ;;
        "mediatek")
            set_network_prefer_nr $1
            ;;
        "lte")
            set_network_prefer_lte $1
            ;;
        *)
            set_network_prefer_nr $1
            ;;
    esac
}
#获取电压
# $1:AT串口
get_voltage()
{
    # FM350-GL M.2 does not report battery voltage via AT+CBC; skip to avoid slow AT timeouts.
    [ "$platform" = "mediatek" ] && return 0
	local voltage=$(cmd_cbc "$at_port" | grep "+CBC:" | awk -F',' '{print $2}' | sed 's/\r//g')
    [ -n "$voltage" ] && {
        voltage="${voltage}mV"
    }
    add_plain_info_entry "voltage" "$voltage" "Voltage"
}

fibocom_format_temp_raw()
{
    local _raw
    _raw=$(printf '%s' "$1" | tr -d '\r\n ')
    [ -n "$_raw" ] || return 0
    awk -v raw="$_raw" 'BEGIN {
        if (raw !~ /^-?[0-9]+(\.[0-9]+)?$/) exit 0
        v = raw + 0
        if (v >= 1000 || v <= -1000) v = v / 1000.0
        s = sprintf("%.1f", v)
        sub(/\.0$/, "", s)
        print s
    }'
}

#获取温度
# $1:AT串口
get_temperature()
{
    local _raw="" _parsed=""
    case "$platform" in
        "mediatek")
            # FM350-GL: +GTSENRDTEMP returns millidegrees Celsius; skip unsupported MTSM/GTLADC.
            _raw=$(cmd_gtsenrdtemp "$at_port" 2>/dev/null | awk -F',' '/\+GTSENRDTEMP:/ {gsub(/[ \r\t]/,"",$2); print $2; exit}')
            _parsed=$(fibocom_format_temp_raw "$_raw")
            ;;
        "unisoc")
            _raw=$(cmd_mtsm "$at_port" 2>/dev/null | awk -F':' '/\+MTSM:/ {gsub(/[ \r\t]/,"",$2); print $2; exit}')
            _parsed=$(fibocom_format_temp_raw "$_raw")
            ;;
        *)
            _raw=$(cmd_mtsm_1_6 "$at_port" 2>/dev/null | awk -F':' '/\+MTSM:/ {gsub(/[ \r\t]/,"",$2); print $2; exit}')
            [ -z "$_raw" ] && _raw=$(cmd_gtladc "$at_port" 2>/dev/null | awk '/cpu/ {gsub(/\r/,"",$2); print $2; exit}')
            [ -z "$_raw" ] && _raw=$(cmd_gtsenrdtemp "$at_port" 2>/dev/null | awk -F',' '/\+GTSENRDTEMP:/ {gsub(/[ \r\t]/,"",$2); print $2; exit}')
            [ -z "$_raw" ] && _raw=$(cmd_mtsm "$at_port" 2>/dev/null | awk -F':' '/\+MTSM:/ {gsub(/[ \r\t]/,"",$2); print $2; exit}')
            _parsed=$(fibocom_format_temp_raw "$_raw")
            ;;
    esac

    local temperature=""
    [ -n "$_parsed" ] && temperature="${_parsed}$(printf "\xc2\xb0")C"

    add_plain_info_entry "temperature" "$temperature" "Temperature"
}



#基本信息
base_info()
{
    m_debug "Fibocom base info"

    name=$(_fibocom_static_cache_get "name" "0" 2>/dev/null || true)
    if [ -z "$name" ]; then
        name=$(cmd_cgmm "$at_port" | grep "+CGMM: " | awk -F'"' '{print $2}')
        [ -n "$name" ] && _fibocom_static_cache_set "name" "$name" "0"
    fi
    manufacturer=$(_fibocom_static_cache_get "manufacturer" "0" 2>/dev/null || true)
    if [ -z "$manufacturer" ]; then
        manufacturer=$(cmd_cgmi "$at_port" | grep "+CGMI: " | awk -F'"' '{print $2}')
        [ -n "$manufacturer" ] && _fibocom_static_cache_set "manufacturer" "$manufacturer" "0"
    fi
    revision=$(_fibocom_static_cache_get "revision" "0" 2>/dev/null || true)
    if [ -z "$revision" ]; then
        if [ "$platform" = "mediatek" ]; then
            revision=$(cmd_gtpkgver_query "$at_port" 2>/dev/null | awk -F'"' '/\+GTPKGVER:/ {print $2; exit}')
        fi
        [ -z "$revision" ] && revision=$(cmd_cgmr "$at_port" | grep "+CGMR: " | awk -F'"' '{print $2}')
        [ -n "$revision" ] && _fibocom_static_cache_set "revision" "$revision" "0"
    fi

    class="Base Information"
    add_plain_info_entry "name" "$name" "Name"
    add_plain_info_entry "manufacturer" "$manufacturer" "Manufacturer"
    add_plain_info_entry "revision" "$revision" "Revision"
    add_plain_info_entry "at_port" "$at_port" "AT Port"
    get_temperature
    get_voltage
    get_connect_status
}

#获取SIM卡状态
# $1:SIM卡状态标志


fibocom_get_carrier()
{
    local carrier

    case "$platform" in
        "mediatek")
            carrier=$(cmd_gtcurcar_query "$at_port" | awk -F'"' '/^\+GTCURCAR:/ {print $2; exit}')
            ;;
    esac
    case "$(printf '%s' "$carrier" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')" in
        generic|unknown) carrier="" ;;
    esac
    if [ -z "$carrier" ]; then
        if [ "${_FIBOCOM_COPS_LOADED:-0}" = "1" ]; then
            carrier=$(printf '%s\n' "$_FIBOCOM_COPS_CACHE" | grep "+COPS" | awk -F'"' '{print $2}')
        else
            carrier=$(cmd_cops_query "$at_port" | grep "+COPS" | awk -F'"' '{print $2}')
        fi
    fi
    echo "$carrier"
}

#SIM卡信息
sim_info()
{
    m_debug "Fibocom sim info"
    local _cpin_raw _cimi_raw _sim_type_raw _sim_type="" _slot_key

    #SIM Slot（SIM卡卡槽）
    sim_slot=$(_fibocom_static_cache_get "sim_slot" "0" 2>/dev/null || true)
    if [ -z "$sim_slot" ]; then
        sim_slot=$(cmd_gtdualsim_query "$at_port" | grep "+GTDUALSIM" | awk -F'"' '{print $2}' | sed 's/SUB//g' | head -n 1)
        [ -n "$sim_slot" ] && _fibocom_static_cache_set "sim_slot" "$sim_slot" "0"
    fi
    _slot_key="${sim_slot:-0}"

    #IMEI（国际移动设备识别码）
    imei=$(_fibocom_static_cache_get "imei" "0" 2>/dev/null || true)
    if [ -z "$imei" ]; then
        imei=$(cmd_cgsn "$at_port" | grep "+CGSN: " | awk -F'"' '{print $2}')
        [ -n "$imei" ] && _fibocom_static_cache_set "imei" "$imei" "0"
    fi

    #SIM Status（SIM状态） - single AT+CPIN? query
    _cpin_raw=$(cmd_cpin_query "$at_port")
    sim_status_flag=$(printf '%s\n' "$_cpin_raw" | grep "+CPIN: " | head -n 1)
    [ -z "$sim_status_flag" ] && sim_status_flag=$(printf '%s\n' "$_cpin_raw" | grep "+CME" | head -n 1)
    sim_status=$(get_sim_status "$sim_status_flag")

    if [ "$sim_status" != "ready" ]; then
        class="SIM Information"
        add_plain_info_entry "SIM Status" "$sim_status" "SIM Status"
        add_plain_info_entry "SIM Slot" "$sim_slot" "SIM Slot"
        add_plain_info_entry "IMEI" "$imei" "International Mobile Equipment Identity"
        return
    fi

    #ISP（互联网服务提供商）
    _fibocom_ensure_cops_cache
    isp=$(fibocom_get_carrier)

    #SIM Type（USIM / eSIM）
    _sim_type=$(_fibocom_static_cache_get "sim_type" "$_slot_key" 2>/dev/null || true)
    if [ -z "$_sim_type" ] && [ "$platform" = "mediatek" ]; then
        _sim_type_raw=$(cmd_simtype_query "$at_port" 2>/dev/null | awk -F'[:,]' '/\+SIMTYPE:/ {gsub(/[ \r\t]/,"",$2); print $2; exit}')
        case "$_sim_type_raw" in
            0) _sim_type="USIM" ;;
            1) _sim_type="eSIM" ;;
        esac
        [ -n "$_sim_type" ] && _fibocom_static_cache_set "sim_type" "$_sim_type" "$_slot_key"
    fi

    #SIM Number（SIM卡号码，手机号）
    sim_number=$(_fibocom_static_cache_get "sim_number" "$_slot_key" 2>/dev/null || true)
    if [ -z "$sim_number" ]; then
        sim_number=$(cmd_cnum "$at_port" | qmodem_parse_cnum)
        [ -n "$sim_number" ] && _fibocom_static_cache_set "sim_number" "$sim_number" "$_slot_key"
    fi

    #IMSI（国际移动用户识别码） - cached & single AT+CIMI?
    imsi=$(_fibocom_static_cache_get "imsi" "$_slot_key" 2>/dev/null || true)
    if [ -z "$imsi" ]; then
        _cimi_raw=$(cmd_cimi "$at_port")
        imsi=$(printf '%s\n' "$_cimi_raw" | grep "+CIMI: " | awk -F' ' '{print $2}' | sed 's/"//g' | sed 's/\r//g' | head -n 1)
        [ -z "$imsi" ] && imsi=$(printf '%s\n' "$_cimi_raw" | grep "+CIMI: " | awk -F'"' '{print $2}' | head -n 1)
        [ -n "$imsi" ] && _fibocom_static_cache_set "imsi" "$imsi" "$_slot_key"
    fi

    #ICCID（集成电路卡识别码） - skip failing AT+ICCID on mediatek
    iccid=$(_fibocom_static_cache_get "iccid" "$_slot_key" 2>/dev/null || true)
    if [ -z "$iccid" ]; then
        if [ "$platform" != "mediatek" ]; then
            iccid=$(cmd_iccid "$at_port" | tr -d '\r' | grep -oE '\+ICCID:[[:space:]]*[-0-9]+' | awk '{print $2}' | tr -d '-')
        fi
        [ -z "$iccid" ] && iccid=$(cmd_ccid "$at_port" | tr -d '\r' | grep -oE '\+CCID:[[:space:]]*[-0-9]+' | awk '{print $2}' | tr -d '-')
        [ -n "$iccid" ] && _fibocom_static_cache_set "iccid" "$iccid" "$_slot_key"
    fi
    class="SIM Information"
    case "$sim_status" in
        "ready")
            add_plain_info_entry "SIM Status" "$sim_status" "SIM Status"
            add_plain_info_entry "ISP" "$isp" "Internet Service Provider"
            add_plain_info_entry "SIM Slot" "$sim_slot" "SIM Slot"
            [ -n "$_sim_type" ] && add_plain_info_entry "SIM Type" "$_sim_type" "SIM Type"
            qmodem_add_sim_number_entry "$sim_number" "$iccid"
            add_plain_info_entry "IMEI" "$imei" "International Mobile Equipment Identity"
            add_plain_info_entry "IMSI" "$imsi" "International Mobile Subscriber Identity"
            add_plain_info_entry "ICCID" "$iccid" "Integrate Circuit Card Identity"
        ;;
        "miss")
            add_plain_info_entry "SIM Status" "$sim_status" "SIM Status"
            add_plain_info_entry "IMEI" "$imei" "International Mobile Equipment Identity"
        ;;
        "unknown")
            add_plain_info_entry "SIM Status" "$sim_status" "SIM Status"
        ;;
        *)
            add_plain_info_entry "SIM Status" "$sim_status" "SIM Status"
            add_plain_info_entry "SIM Slot" "$sim_slot" "SIM Slot"
            add_plain_info_entry "IMEI" "$imei" "International Mobile Equipment Identity"
            add_plain_info_entry "IMSI" "$imsi" "International Mobile Subscriber Identity"
            add_plain_info_entry "ICCID" "$iccid" "Integrate Circuit Card Identity"
        ;;
    esac
}

get_imei()
{
    imei=$(cmd_cgsn "$at_port" | grep "+CGSN: " | awk -F'"' '{print $2}'| grep -E '[0-9]+')
    json_add_string "imei" "$imei"
}

set_imei()
{
    imei="$1"
    #重定向stderr
    case "$platform" in
        "mediatek")
            res=$(cmd_egmrext_set_imei "$at_port" "$imei") 2>&1
            ;;
        "lte")
            res=$(cmd_lctsn_set_imei "$at_port" "$imei") 2>&1
            ;;
        *)
            res=$(cmd_gtsn_set_imei "$at_port" "$imei") 2>&1
            ;;
    esac
    qmodem_select_result
    json_add_string "set_imei" "$res"
    json_close_object
    get_imei

}

#网络信息
network_info()
{
    m_debug "Fibocom network info"
    class="Network Information"
    #Network Type（网络类型） - skip unsupported AT+PSRAT? on mediatek
    network_type=""
    if [ "$platform" != "mediatek" ]; then
        network_type=$(cmd_psrat_query "$at_port" | grep "+PSRAT:" | sed 's/+PSRAT: //g' | sed 's/\r//g')
    fi

    [ -z "$network_type" ] && {
        _fibocom_ensure_cops_cache
        local rat_num
        rat_num=$(printf '%s\n' "$_FIBOCOM_COPS_CACHE" | grep "+COPS:" | awk -F',' '{print $4}' | sed 's/\r//g' | head -n 1)
        network_type=$(get_rat ${rat_num})
    }
    add_plain_info_entry "Network Type" "$network_type" "Network Type"
    case $platform in
        #qualcomm only command
        "qualcomm")
            #CSQ（信号强度）
            #速率统计
            response=$(cmd_gtstatis_query "$at_port" | grep "+GTSTATIS:" | sed 's/+GTSTATIS: //g' | sed 's/\r//g')

            #当前上传速率（单位，Byte/s）
            tx_rate=$(echo $response | awk -F',' '{print $2}')

            #当前下载速率（单位，Byte/s）
            rx_rate=$(echo $response | awk -F',' '{print $1}')
            if [ -z "$tx_rate" ] || [ -z "$rx_rate" ]; then
                return
            fi
            add_speed_entry rx $rx_rate
            add_speed_entry tx $tx_rate
        ;;
    esac
    qmodem_append_pdp_apn_info
}

get_lockband(){
    json_add_object "lockband"
    case $platform in
        "qualcomm")
            get_lockband_nr
            ;;
        "unisoc")
            get_lockband_nr
            ;;
        "mediatek")
            get_lockband_nr
            ;;
        "lte")
            get_lockband_lte
            ;;
        *)
            get_lockband_nr
            ;;
    esac
    json_close_object
}

#锁频信息
get_lockband_nr()
{
    m_debug "Fibocom get lockband info nr"
    get_lockband_config_res=$(cmd_gtact_query "$at_port")
    get_available_band_res=$(cmd_gtact_list_query "$at_port")
    fibocom_gtact_load_available_bands "$get_available_band_res"
    json_add_object "UMTS"
    json_add_array "available_band"
    json_close_array
    json_add_array "lock_band"
    json_close_array
    json_close_object
    json_add_object "LTE"
    json_add_array "available_band"
    json_close_array
    json_add_array "lock_band"
    json_close_array
    json_close_object
    json_add_object "NR"
    json_add_array "available_band"
    json_close_array
    json_add_array "lock_band"
    json_close_array
    json_close_object

    for i in $(echo "$ALL_UMTS_CODES" | tr ',' ' '); do
        fibocom_gtact_add_available_band "UMTS" "$i"
    done
    for i in $(echo "$ALL_LTE_CODES" | tr ',' ' '); do
        fibocom_gtact_add_available_band "LTE" "$i"
    done
    for i in $(echo "$ALL_NR_CODES" | tr ',' ' '); do
        fibocom_gtact_add_available_band "NR" "$i"
    done

    umts_bands=""
    lte_bands=""
    nr_bands=""
    fibocom_gtact_parse_current_bands "$get_lockband_config_res"

    for i in $(echo "$umts_bands" | tr ',' ' '); do
        fibocom_gtact_add_lock_band "$i"
    done
    for i in $(echo "$lte_bands" | tr ',' ' '); do
        fibocom_gtact_add_lock_band "$i"
    done
    for i in $(echo "$nr_bands" | tr ',' ' '); do
        fibocom_gtact_add_lock_band "$i"
    done
}

#锁频信息
get_lockband_lte()
{
    m_debug "Fibocom get lockband info lte"
    get_lockband_config_res=$(cmd_gtact_query "$at_port" |grep GTACT: | sed 's/\r//g')
    get_available_band_res=$(cmd_gtact_list_query "$at_port" |grep GTACT: | sed 's/\r//g')
    json_add_object "UMTS"
    json_add_array "available_band"
    json_close_array
    json_add_array "lock_band"
    json_close_array
    json_close_object
    json_add_object "LTE"
    json_add_array "available_band"
    json_close_array
    json_add_array "lock_band"
    json_close_array
    json_close_object
    #+GTACT: (1,2,4,10),(2,3),(),0,1,3,5,8,101,103,105,107,108,120,128,132,138,140,141
    #means avalible band = 1,3,5,8,101,103,105,107,108,120,128,132,138,140,141
    lockband_type=$(echo "$get_lockband_config_res" | cut -d: -f2 | cut -d, -f1|tr -d ' ')
    first_bandcfg=$(echo "$get_lockband_config_res" | cut -d, -f2)
    [ "$first_bandcfg" -eq 0 ] && select_all_band=1 || select_all_band=0
    [ "$lockband_type" -lt 10 ] && seq=2 || seq=4
    for i in $(echo "$get_available_band_res"| sed 's/\r//g' | awk -F"," '{for(j=9; j<=NF;j+=1) if ($j) print $j; else print 0;}' ); do
        if [ -z "$i" ]; then
            continue
        fi
        # $i < 100 UMTS, i >= 100 LTE
        if [ $i -lt 100 ]; then
            json_select "UMTS"
            json_select "available_band"
            add_avalible_band_entry  "$i" "UMTS_$i"
            json_select ".."
            json_select ".."
            if [ $select_all_band -eq 1 ]; then
                json_select "UMTS"
                json_select "lock_band"
                json_add_string "" "$i"
                json_select ".."
                json_select ".."
            fi
        else
            json_select "LTE"
            json_select "available_band"
            trim_first_letter=$(get_band "LTE" "$i")
            add_avalible_band_entry  "$i" "LTE_$trim_first_letter"
            json_select ".."
            json_select ".."
            if [ $select_all_band -eq 1 ]; then
                json_select "LTE"
                json_select "lock_band"
                json_add_string "" "$i"
                json_select ".."
                json_select ".."
            fi
        fi
    done
    
    for i in $(echo "$get_lockband_config_res" | sed 's/\r//g' | awk -F"," '{for(k='$seq'; k<=NF; k++) print $k}' ); do
        # i 0,100 UMTS
        # i 100,5000 LTE
        # i 5000,10000 NR
        if [ -z "$i" ]; then
            continue
        fi
        if [ $i -lt 100 ]; then
            json_select "UMTS"
            json_select "lock_band"
            json_add_string "" "$i"
            json_select ".."
            json_select ".."
        elif [ $i -lt 500 ]; then
            json_select "LTE"
            json_select "lock_band"
            json_add_string "" "$i"
            json_select ".."
            json_select ".."
        fi
    done
}

set_lockband()
{
    config=$1
    band_class=$(printf '%s' "$config" | jq -r 'if type == "object" and (.band_class | type) == "string" then .band_class else empty end' 2>/dev/null)
    if ! lock_band=$(qmodem_parse_lockband_param "$config"); then
        qmodem_select_result
        json_add_boolean "success" 0
        json_add_string "set_lockband" "ERROR: missing or invalid lock_band parameter"
        json_add_string "config" "$config"
        json_add_string "band_class" "$band_class"
        json_close_object
        return 1
    fi
    lock_band=$(printf '%s' "$lock_band" | tr -d ' \t\r\n')
    case $platform in
        "qualcomm")
            set_lockband_nr
            ;;
        "unisoc")
            set_lockband_nr
            ;;
        "mediatek")
            set_lockband_nr
            ;;
        "lte")
            set_lockband_lte
            ;;
        *)
            set_lockband_nr
            ;;
    esac
    qmodem_select_result
    if qmodem_at_ok "$res"; then
        json_add_boolean "success" 1
    else
        json_add_boolean "success" 0
    fi
    [ -n "$set_lockband_command" ] && json_add_string "command" "$set_lockband_command"
    json_add_string "set_lockband" "$res"
    json_add_string "config" "$config"
    json_add_string "band_class" "$band_class"
    json_add_string "lock_band" "$lock_band"
    json_close_object
}

#设置锁频
set_lockband_nr_mediatek()
{
    m_debug "Fibocom set lockband info"
    get_lockband_config_res=$(cmd_gtact_query "$at_port")
    network_prefer_config=$(echo $get_lockband_config_res |cut -d : -f 2| awk -F"," '{print $1}' |tr -d ' ')
    local lock_band="$network_prefer_config,6,3,$lock_band"
    res=$(cmd_gtact_set "$at_port" "$lock_band")
}

set_lockband_nr()
{
    m_debug "Fibocom set lockband info nr"

    get_lockband_config_res=$(cmd_gtact_query "$at_port" | grep "+GTACT:" | head -n1)
    get_available_band_res=$(cmd_gtact_list_query "$at_port" | grep "+GTACT:" | head -n1)
    fibocom_gtact_load_available_bands "$get_available_band_res"

    band_class=$(echo "$config" | jq -r '.band_class')

    umts_bands=""
    lte_bands=""
    nr_bands=""
    fibocom_gtact_parse_current_bands "$get_lockband_config_res"

    case "$band_class" in
        "UMTS")
            if [ -z "$lock_band" ]; then
                umts_bands="$ALL_UMTS_CODES"
            else
                umts_bands=$(fibocom_gtact_encode_list "UMTS" "$lock_band")
            fi
            ;;
        "LTE")
            if [ -z "$lock_band" ]; then
                lte_bands="$ALL_LTE_CODES"
            else
                lte_bands=$(fibocom_gtact_encode_list "LTE" "$lock_band")
            fi
            ;;
        "NR")
            if [ -z "$lock_band" ]; then
                nr_bands="$ALL_NR_CODES"
            else
                nr_bands=$(fibocom_gtact_encode_list "NR" "$lock_band")
            fi
            ;;
    esac

    gtact_params=$(fibocom_gtact_lock_params)

    res=$(cmd_gtact_set "$at_port" "$gtact_params")
    fibocom_gtact_settle
    set_lockband_command="AT+GTACT=$gtact_params"
}

set_lockband_lte()
{
    m_debug "Fibocom set lte lockband"
    get_lockband_config_res=$(cmd_gtact_query "$at_port")
    network_prefer_config=$(echo $get_lockband_config_res |cut -d : -f 2| awk -F"," '{ print $1}' |tr -d ' ')
    if [ -z "$lock_band" ]; then
        res=$(cmd_gtact_set "$at_port" "$network_prefer_config")
    else
        local lock_band_param="$network_prefer_config,,,$lock_band"
        res=$(cmd_gtact_set "$at_port" "$lock_band_param")
    fi
}

get_neighborcell()
{
    m_debug "Fibocom get neighborcell info"
    cell_type="undefined"
    json_add_object "neighborcell"
    json_add_array "NR"
    json_close_array
    json_add_array "LTE"
    json_close_array
    local nc_file="/tmp/neighborcell_${config_section:-default}"
    cmd_gtccinfo_query "$at_port" > "$nc_file"
    while IFS= read -r line; do
        line=$(printf '%s' "$line" | tr -d '\r')
        [ -n "$line" ] || continue
        case "$line" in
            "1,9"*|"2,9"*)
                local is_serving=0 tac_raw cid_raw arfcn_raw pci_raw band_num="" bw_raw=""
                local sinr_raw="" rxlev_raw="" rsrp_raw="" rsrq_raw=""
                local tac="" cellid="" arfcn="" pci="" band="" bandwidth="" ss_sinr="" rxlev="" ss_rsrp="" ss_rsrq=""
                tac_raw=$(printf '%s' "$line" | awk -F',' '{print $5}')
                cid_raw=$(printf '%s' "$line" | awk -F',' '{print $6}')
                arfcn_raw=$(printf '%s' "$line" | awk -F',' '{print $7}')
                pci_raw=$(printf '%s' "$line" | awk -F',' '{print $8}')
                case "$line" in
                    "1,9"*)
                        is_serving=1
                        band_num=$(printf '%s' "$line" | awk -F',' '{print $9}')
                        bw_raw=$(printf '%s' "$line" | awk -F',' '{print $10}')
                        sinr_raw=$(printf '%s' "$line" | awk -F',' '{print $11}')
                        rxlev_raw=$(printf '%s' "$line" | awk -F',' '{print $12}')
                        rsrp_raw=$(printf '%s' "$line" | awk -F',' '{print $13}')
                        rsrq_raw=$(printf '%s' "$line" | awk -F',' '{print $14}')
                        ;;
                    "2,9"*)
                        is_serving=0
                        sinr_raw=$(printf '%s' "$line" | awk -F',' '{print $9}')
                        rxlev_raw=$(printf '%s' "$line" | awk -F',' '{print $10}')
                        rsrp_raw=$(printf '%s' "$line" | awk -F',' '{print $11}')
                        rsrq_raw=$(printf '%s' "$line" | awk -F',' '{print $12}')
                        ;;
                esac
                fibocom_is_invalid_hex "$tac_raw" || tac=$(fibocom_hex_to_dec "$tac_raw")
                fibocom_is_invalid_hex "$cid_raw" || cellid=$(fibocom_hex_to_dec "$cid_raw")
                fibocom_is_invalid_hex "$arfcn_raw" || arfcn=$(fibocom_hex_to_dec "$arfcn_raw")
                fibocom_is_invalid_hex "$pci_raw" || pci=$(fibocom_hex_to_dec "$pci_raw")
                if [ -n "$band_num" ] && ! fibocom_is_invalid_sig "$band_num"; then
                    band=$(get_band "NR" "$band_num")
                fi
                [ -z "$band" ] && [ -n "$arfcn" ] && band=$(fibocom_arfcn_to_band "NR" "$arfcn")
                [ -n "$bw_raw" ] && bandwidth=$(get_bandwidth "NR" "$bw_raw")
                if [ "$platform" = "mediatek" ]; then
                    fibocom_is_invalid_sig "$sinr_raw" || ss_sinr="$sinr_raw"
                else
                    ss_sinr=$(get_sinr "NR" "$sinr_raw")
                fi
                rxlev=$(get_rxlev "NR" "$rxlev_raw")
                ss_rsrp=$(get_rsrp "NR" "$rsrp_raw")
                ss_rsrq=$(get_rsrq "NR" "$rsrq_raw")
                json_select "NR"
                json_add_object ""
                json_add_boolean "serving" "$is_serving"
                [ -n "$tac" ] && json_add_string "tac" "$tac"
                [ -n "$cellid" ] && json_add_string "cellid" "$cellid"
                [ -n "$arfcn" ] && json_add_string "arfcn" "$arfcn"
                [ -n "$pci" ] && json_add_string "pci" "$pci"
                [ -n "$band" ] && json_add_string "band" "$band"
                [ -n "$bandwidth" ] && json_add_string "bandwidth" "$bandwidth"
                [ -n "$ss_sinr" ] && json_add_string "ss_sinr" "$ss_sinr"
                [ -n "$rxlev" ] && json_add_string "rxlev" "$rxlev"
                [ -n "$ss_rsrp" ] && json_add_string "ss_rsrp" "$ss_rsrp"
                [ -n "$ss_rsrq" ] && json_add_string "rsrq" "$ss_rsrq"
                json_close_object
                json_select ".."
                ;;
            "1,4"*|"2,4"*)
                local is_serving=0 tac_raw cid_raw arfcn_raw pci_raw band_num="" bw_raw=""
                local sinr_raw="" rxlev_raw="" rsrp_raw="" rsrq_raw=""
                local tac="" cellid="" arfcn="" pci="" band="" bandwidth="" sinr="" rxlev="" rsrp="" rsrq=""
                tac_raw=$(printf '%s' "$line" | awk -F',' '{print $5}')
                cid_raw=$(printf '%s' "$line" | awk -F',' '{print $6}')
                arfcn_raw=$(printf '%s' "$line" | awk -F',' '{print $7}')
                pci_raw=$(printf '%s' "$line" | awk -F',' '{print $8}')
                case "$line" in
                    "1,4"*)
                        is_serving=1
                        band_num=$(printf '%s' "$line" | awk -F',' '{print $9}')
                        bw_raw=$(printf '%s' "$line" | awk -F',' '{print $10}')
                        sinr_raw=$(printf '%s' "$line" | awk -F',' '{print $11}')
                        rxlev_raw=$(printf '%s' "$line" | awk -F',' '{print $12}')
                        rsrp_raw=$(printf '%s' "$line" | awk -F',' '{print $13}')
                        rsrq_raw=$(printf '%s' "$line" | awk -F',' '{print $14}')
                        ;;
                    "2,4"*)
                        is_serving=0
                        bw_raw=$(printf '%s' "$line" | awk -F',' '{print $9}')
                        rxlev_raw=$(printf '%s' "$line" | awk -F',' '{print $10}')
                        rsrp_raw=$(printf '%s' "$line" | awk -F',' '{print $11}')
                        rsrq_raw=$(printf '%s' "$line" | awk -F',' '{print $12}')
                        ;;
                esac
                fibocom_is_invalid_hex "$tac_raw" || tac=$(fibocom_hex_to_dec "$tac_raw")
                fibocom_is_invalid_hex "$cid_raw" || cellid=$(fibocom_hex_to_dec "$cid_raw")
                fibocom_is_invalid_hex "$arfcn_raw" || arfcn=$(fibocom_hex_to_dec "$arfcn_raw")
                fibocom_is_invalid_hex "$pci_raw" || pci=$(fibocom_hex_to_dec "$pci_raw")
                if [ -n "$band_num" ] && ! fibocom_is_invalid_sig "$band_num"; then
                    band=$(get_band "LTE" "$band_num")
                fi
                [ -z "$band" ] && [ -n "$arfcn" ] && band=$(fibocom_arfcn_to_band "LTE" "$arfcn")
                [ -n "$bw_raw" ] && bandwidth=$(get_bandwidth "LTE" "$bw_raw")
                [ -n "$sinr_raw" ] && sinr=$(get_rssnr "$sinr_raw")
                rxlev=$(get_rxlev "LTE" "$rxlev_raw")
                rsrp=$(get_rsrp "LTE" "$rsrp_raw")
                rsrq=$(get_rsrq "LTE" "$rsrq_raw")
                json_select "LTE"
                json_add_object ""
                json_add_boolean "serving" "$is_serving"
                [ -n "$tac" ] && json_add_string "tac" "$tac"
                [ -n "$cellid" ] && json_add_string "cellid" "$cellid"
                [ -n "$arfcn" ] && json_add_string "arfcn" "$arfcn"
                [ -n "$pci" ] && json_add_string "pci" "$pci"
                [ -n "$band" ] && json_add_string "band" "$band"
                [ -n "$bandwidth" ] && json_add_string "bandwidth" "$bandwidth"
                [ -n "$sinr" ] && json_add_string "sinr" "$sinr"
                [ -n "$rxlev" ] && json_add_string "rxlev" "$rxlev"
                [ -n "$rsrp" ] && json_add_string "rsrp" "$rsrp"
                [ -n "$rsrq" ] && json_add_string "rsrq" "$rsrq"
                json_close_object
                json_select ".."
                ;;
        esac
    done < "$nc_file"

    result=`cmd_gtcelllock_query "$at_port" | grep "+GTCELLLOCK:" | sed 's/+GTCELLLOCK: //g' | sed 's/\r//g'`
    #$1:lockcell_status $2:cell_type $3:lock_type $4:arfcn $5:pci $6:scs $7:nr_band
    json_add_object "lockcell_status"
    if [ -n "$result" ]; then
        lockcell_status=$(echo "$result" | awk -F',' '{print $1}')
        if [ "$lockcell_status" = "1" ]; then
            lockcell_status="lock"
        else
            lockcell_status="unlock"
        fi
        cell_type=$(echo "$result" | awk -F',' '{print $2}')
        if [ "$cell_type" = "1" ]; then
            cell_type="NR"
        elif [ "$cell_type" = "0" ]; then
            cell_type="LTE"
        fi
        lock_type=$(echo "$result" | awk -F',' '{print $3}')
        if [ "$lock_type" = "1" ]; then
            lock_type="arfcn"
        elif [ "$lock_type" = "0" ]; then
            lock_type="pci"
        fi
        arfcn=$(echo "$result" | awk -F',' '{print $4}')
        pci=$(echo "$result" | awk -F',' '{print $5}')
        scs=$(echo "$result" | awk -F',' '{print $6}')
        nr_band=$(echo "$result" | awk -F',' '{print $7}')
        json_add_string "Status" "$lockcell_status"
        json_add_string "Rat" "$cell_type"
        json_add_string "Lock Type" "$lock_type"
        json_add_string "ARFCN" "$arfcn"
        json_add_string "PCI" "$pci"
        json_add_string "SCS" "$scs"
        json_add_string "NR BAND" "$nr_band"
    fi
    json_close_object
    qmodem_lockcell_boot_hook_add_json "$config_section"
    json_close_object
}

set_neighborcell(){
    json_param=$1
    rat=$(echo $json_param | jq -r '.rat')
    pci=$(echo $json_param | jq -r '.pci')
    arfcn=$(echo $json_param | jq -r '.arfcn')
    band=$(echo $json_param | jq -r '.band')
    scs=$(echo $json_param | jq -r '.scs')
    en_boot_hook=$(echo $json_param | jq -r '.en_boot_hook // empty')
    lockcell_all
    qmodem_select_result
    json_add_string "setlockcell" "$res"
    json_add_string "rat" "$rat"
    json_add_string "pci" "$pci"
    json_add_string "arfcn" "$arfcn"
    json_add_string "band" "$band"
    json_add_string "scs" "$scs"
    if qmodem_bool_enabled "$(uci -q get "qmodem.${config_section}.lockcell_boot_hook_enabled")"; then
        json_add_boolean "boot_hook_enabled" 1
    else
        json_add_boolean "boot_hook_enabled" 0
    fi
    json_close_object
}

lockcell_all(){
    if [ -z "$pci" ] && [ -z "$arfcn" ]; then
        res1=$(cmd_gtcelllock_set "$at_port" "0")
        res=$res1
        qmodem_lockcell_boot_hook_clear "$config_section"
    else
        if [ -z "$pci" ] && [ -n "$arfcn" ]; then
            lockpci_nr="AT+GTCELLLOCK=1,1,1,$arfcn"
            lockpci_lte="AT+GTCELLLOCK=1,0,1,$arfcn"
            
        elif [ -n "$pci" ] && [ -n "$arfcn" ]; then
            nr_band=$(fibocom_normalize_nr_band "$band")
            [ -z "$scs" ] && scs="1"
            lockpci_nr="AT+GTCELLLOCK=1,1,0,$arfcn,$pci,$scs,$nr_band"
            lockpci_lte="AT+GTCELLLOCK=1,0,0,$arfcn,$pci"
        fi
        if [ "$pci" = "0" ] && [ "$arfcn" = "0" ]; then
            lockpci_nr="AT+GTCELLLOCK=1"
            lockpci_lte="AT+GTCELLLOCK=1"
        fi
        if [ "$rat" = "1" ]; then
            lockcell_boot_cmd="$lockpci_nr"
        elif [ "$rat" = "0" ]; then
            lockcell_boot_cmd="$lockpci_lte"
        fi
        res=$(cmd_gtcelllock_set "$at_port" "${lockcell_boot_cmd#AT+GTCELLLOCK=}")
        qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lockcell_boot_cmd"
    fi
}

get_band()
{
    local band=$(echo "$2" | tr -d '\r" ')
    case $1 in
		"WCDMA") ;;
		"LTE")
            if fibocom_is_uint "$band" && [ "$band" -ge 100 ]; then
                band=$((band - 100))
            fi
            ;;
        "NR")
            if fibocom_is_uint "$band"; then
                if [ "$band" -ge 5000 ]; then
                    band="${band#50}"
                elif [ "$band" -ge 500 ]; then
                    band=$((band - 500))
                fi
            fi
            ;;
	esac
    echo "$band"
}

#获取带宽
# $1:网络类型
# $2:带宽数字
get_bandwidth()
{
    local network_type="$1"
    local bandwidth_num
    bandwidth_num=$(printf '%s' "$2" | tr -d '\r" ')

    local bandwidth=""
    case "$bandwidth_num" in ''|255) return 0 ;; esac
    case $network_type in
		"LTE")
            case $bandwidth_num in
                "0"|"6") bandwidth="1.4" ;;
                "1"|"15") bandwidth="3" ;;
                "2") bandwidth="5" ;;
                "3") bandwidth="10" ;;
                "4") bandwidth="15" ;;
                "5") bandwidth="20" ;;
                "25"|"50"|"75"|"100") bandwidth=$((bandwidth_num / 5)) ;;
                *) bandwidth="$bandwidth_num" ;;
            esac
        ;;
        "NR")
            case $bandwidth_num in
                "0") bandwidth="5" ;;
                "1") bandwidth="10" ;;
                "2") bandwidth="15" ;;
                "3") bandwidth="20" ;;
                "4") bandwidth="25" ;;
                "5") bandwidth="30" ;;
                "6") bandwidth="40" ;;
                "7") bandwidth="50" ;;
                "8") bandwidth="60" ;;
                "9") bandwidth="70" ;;
                "10") bandwidth="80" ;;
                "11") bandwidth="90" ;;
                "12") bandwidth="100" ;;
                "25"|"50"|"75"|"100"|"125"|"150"|"200"|"250"|"300"|"400"|"450"|"500"|"1000"|"2000") bandwidth=$((bandwidth_num / 5)) ;;
                *) bandwidth="$bandwidth_num" ;;
            esac
        ;;
	esac
    echo "$bandwidth"
}

#获取信噪比
# $1:网络类型
# $2:信噪比数字
get_sinr()
{
    local _v
    _v=$(printf '%s' "$2" | tr -d '\r" ')
    fibocom_is_invalid_sig "$_v" && return 0
    local sinr
    case $1 in
        "LTE") sinr=$(awk -v num="$_v" "BEGIN{ printf \"%.2f\", num * 0.5 - 23.5 }" | sed 's/\.*0*$//') ;;
        "NR") sinr=$(awk -v num="$_v" "BEGIN{ printf \"%.2f\", num * 0.5 - 23.5 }" | sed 's/\.*0*$//') ;;
	esac
    echo "$sinr"
}

#获取接收信号功率
# $1:网络类型
# $2:接收信号功率数字
get_rxlev()
{
    local _v
    _v=$(printf '%s' "$2" | tr -d '\r" ')
    fibocom_is_invalid_sig "$_v" && return 0
    local rxlev
    case $1 in
        "GSM") rxlev=$((_v-110)) ;;
        "WCDMA") rxlev=$((_v-121)) ;;
        "LTE") rxlev=$((_v-141)) ;;
        "NR") rxlev=$((_v-157)) ;;
	esac
    echo "$rxlev"
}

#获取参考信号接收功率
# $1:网络类型
# $2:参考信号接收功率数字
get_rsrp()
{
    local _v
    _v=$(printf '%s' "$2" | tr -d '\r" ')
    fibocom_is_invalid_sig "$_v" && return 0
    local rsrp
    case $1 in
        "LTE") rsrp=$((_v-141)) ;;
        "NR") rsrp=$((_v-157)) ;;
	esac
    echo "$rsrp"
}

#获取参考信号接收质量
# $1:网络类型
# $2:参考信号接收质量数字
get_rsrq()
{
    local _v
    _v=$(printf '%s' "$2" | tr -d '\r" ')
    fibocom_is_invalid_sig "$_v" && return 0
    local rsrq
    case $1 in
        "LTE") rsrq=$(awk -v num="$_v" "BEGIN{ printf \"%.2f\", num * 0.5 - 20 }" | sed 's/\.*0*$//') ;;
        "NR") rsrq=$(awk -v num="$_v" "BEGIN{ printf \"%.2f\", (num+1) * 0.5 - 44 }" | sed 's/\.*0*$//') ;;
	esac
    echo "$rsrq"
}

#获取信号干扰比
# $1:信号干扰比数字
get_rssnr()
{
    local _v
    _v=$(printf '%s' "$1" | tr -d '\r" ')
    fibocom_is_invalid_sig "$_v" && return 0
    #去掉小数点后的0
    local rssnr
    rssnr=$(awk -v num="$_v" "BEGIN{ printf \"%.2f\", num / 2 }" | sed 's/\.*0*$//')
    echo "$rssnr"
}

#获取Ec/Io
# $1:Ec/Io数字
get_ecio()
{
    local _v
    _v=$(printf '%s' "$1" | tr -d '\r" ')
    fibocom_is_invalid_sig "$_v" && return 0
    local ecio
    ecio=$(awk -v num="$_v" "BEGIN{ printf \"%.2f\", num * 0.5 - 24.5 }" | sed 's/\.*0*$//')
    echo "$ecio"
}

#小区信息
cell_info()
{
    m_debug "Fibocom cell info"

    response=$(cmd_gtccinfo_query "$at_port")

    ca_response=$(cmd_gtcainfo_query "$at_port")

    local rat=$(echo "$response" | grep "service" | awk -F' ' '{print $1}')

    #适配联发科平台（FM350-GL）
    [ -z "$rat" ] && {
        _fibocom_ensure_cops_cache
        rat_num=$(printf '%s\n' "$_FIBOCOM_COPS_CACHE" | grep "+COPS:" | awk -F',' '{print $4}' | sed 's/\r//g' | head -n 1)
        rat=$(get_rat ${rat_num})
    }
    
    #CSQ（信号强度）
    csqinfo=$(cmd_csq "$at_port" | grep "+CSQ:" | sed 's/+CSQ: //g' | sed 's/\r//g')
    
    #RSSI（信号强度指示）
    rssi_num=$(echo $csqinfo | awk -F',' '{print $1}')
    rssi=$(get_rssi $rssi_num)
    [ -n "$rssi" ] && [ "$rssi" != "unknown" ] && rssi_actual="$rssi" || rssi_actual=""
    ca_count=1
    scc_pci=""
    scc_arfcn=""
    scc_band=""
    scc_dl_bandwidth=""
    scc_ul_bandwidth=""
    pcc_dl_mimo=""
    pcc_ul_mimo=""
    pcc_dl_mod=""
    pcc_ul_mod=""
    local _pcc_line
    _pcc_line=$(printf '%s\n' "$ca_response" | tr -d '\r' | grep '^PCC:' | head -n 1)
    if [ -n "$_pcc_line" ]; then
        local _p_dl_mimo _p_ul_mimo _p_dl_mod _p_ul_mod
        _p_dl_mimo=$(printf '%s' "$_pcc_line" | awk -F',' '{gsub(/[ \t]/,"",$6); print $6}')
        _p_ul_mimo=$(printf '%s' "$_pcc_line" | awk -F',' '{gsub(/[ \t]/,"",$7); print $7}')
        _p_dl_mod=$(printf '%s' "$_pcc_line" | awk -F',' '{gsub(/[ \t]/,"",$8); print $8}')
        _p_ul_mod=$(printf '%s' "$_pcc_line" | awk -F',' '{gsub(/[ \t]/,"",$9); print $9}')
        ! fibocom_is_invalid_sig "$_p_dl_mimo" && [ "$_p_dl_mimo" != "0" ] && pcc_dl_mimo="${_p_dl_mimo}x"
        ! fibocom_is_invalid_sig "$_p_ul_mimo" && [ "$_p_ul_mimo" != "0" ] && pcc_ul_mimo="${_p_ul_mimo}x"
        ! fibocom_is_invalid_sig "$_p_dl_mod" && pcc_dl_mod=$(fibocom_modulation_name "$_p_dl_mod")
        ! fibocom_is_invalid_sig "$_p_ul_mod" && pcc_ul_mod=$(fibocom_modulation_name "$_p_ul_mod")
    fi
    local gtcc_lines="$response"
    for response in $response; do
        #排除+GTCCINFO:、NR service cell:还有空行
        [ -n "$response" ] && [[ "$response" = *","* ]] && {

            case $rat in
                "NR")
                    network_mode="NR5G-SA Mode"
                    IFS=$'\n'
                    for ca_res in $ca_response; do
                        if echo "$ca_res" | grep -q "SCC"; then
                            ca_count=$((ca_count+1))
                            scc_ul_ca=$(echo "$ca_res" | awk -F',' '{print $2}')
                            scc_band_num=$(echo "$ca_res" | awk -F',' '{print $3}')
                            scc_pci_new=$(echo "$ca_res" | awk -F',' '{print $4}')
                            scc_pci_new=$(fibocom_hex_to_dec "$scc_pci_new")
                            if [ -z "$scc_pci" ]; then
                                scc_pci="$scc_pci_new"
                            else
                                scc_pci="$scc_pci / $scc_pci_new"
                            fi
                            scc_arfcn_new=$(echo "$ca_res" | awk -F',' '{print $5}')
                            scc_arfcn_new=$(fibocom_hex_to_dec "$scc_arfcn_new")
                            if [ -z "$scc_arfcn" ]; then
                                scc_arfcn="$scc_arfcn_new"
                            else
                                scc_arfcn="$scc_arfcn / $scc_arfcn_new"
                            fi
                            scc_band_new=$(get_band "NR" ${scc_band_num})
                            if [ -z "$scc_band" ]; then
                                scc_band="$scc_band_new"
                            else
                                scc_band="$scc_band / $scc_band_new"
                            fi
                            scc_dl_bandwidth_num=$(echo "$ca_res" | awk -F',' '{print $6}')
                            scc_dl_bandwidth_new=$(get_bandwidth "NR" ${scc_dl_bandwidth_num})
                            if [ -z "$scc_dl_bandwidth" ]; then
                                scc_dl_bandwidth="$scc_dl_bandwidth_new"
                            else
                                scc_dl_bandwidth="$scc_dl_bandwidth / $scc_dl_bandwidth_new"
                            fi
                            scc_ul_bandwidth_num=$(echo "$ca_res" | awk -F',' '{gsub(/[ \r\t]/,"",$7); print $7}')
                            scc_ul_bandwidth_new=""
                            if [ -n "$scc_ul_bandwidth_num" ] && [ "$scc_ul_bandwidth_num" != "255" ]; then
                                scc_ul_bandwidth_new=$(get_bandwidth "NR" "$scc_ul_bandwidth_num")
                            elif [ "$scc_ul_ca" = "1" ]; then
                                scc_ul_bandwidth_new="$scc_dl_bandwidth_new"
                            fi
                            [ -z "$scc_ul_bandwidth_new" ] && scc_ul_bandwidth_new="-"
                            if [ -z "$scc_ul_bandwidth" ]; then
                                scc_ul_bandwidth="$scc_ul_bandwidth_new"
                            else
                                scc_ul_bandwidth="$scc_ul_bandwidth / $scc_ul_bandwidth_new"
                            fi
                        fi
                    done
                    IFS=' '
                    [ $ca_count -gt 1 ] && network_mode="$network_mode with $ca_count CA"
                    nr_mcc=$(echo "$response" | awk -F',' '{print $3}')
                    nr_mnc=$(echo "$response" | awk -F',' '{print $4}')
                    nr_tac=$(echo "$response" | awk -F',' '{print $5}')
                    fibocom_is_invalid_hex "$nr_tac" && nr_tac="" || nr_tac=$(fibocom_hex_to_dec "$nr_tac")
                    nr_cell_id=$(echo "$response" | awk -F',' '{print $6}')
                    fibocom_is_invalid_hex "$nr_cell_id" && nr_cell_id="" || nr_cell_id=$(fibocom_hex_to_dec "$nr_cell_id")
                    nr_arfcn=$(echo "$response" | awk -F',' '{print $7}')
                    fibocom_is_invalid_hex "$nr_arfcn" && nr_arfcn="" || nr_arfcn=$(fibocom_hex_to_dec "$nr_arfcn")
                    nr_physical_cell_id=$(echo "$response" | awk -F',' '{print $8}')
                    fibocom_is_invalid_hex "$nr_physical_cell_id" && nr_physical_cell_id="" || nr_physical_cell_id=$(fibocom_hex_to_dec "$nr_physical_cell_id")
                    nr_band_num=$(echo "$response" | awk -F',' '{print $9}')
                    nr_band=$(get_band "NR" ${nr_band_num})
                    [ -z "$nr_band" ] && [ -n "$nr_arfcn" ] && nr_band=$(fibocom_arfcn_to_band "NR" "$nr_arfcn")
                    nr_serving_bandwidth_num=$(echo "$response" | awk -F',' '{print $10}')
                    nr_dl_bandwidth_num=$(echo "$ca_response" | grep "PCC" | sed 's/\r//g' | awk -F',' '{print $4}')
                    [ -z "$nr_dl_bandwidth_num" ] && nr_dl_bandwidth_num="$nr_serving_bandwidth_num"
                    nr_dl_bandwidth=$(get_bandwidth "NR" ${nr_dl_bandwidth_num})
                    nr_ul_bandwidth_num=$(echo "$ca_response" | grep "PCC" | sed 's/\r//g' | awk -F',' '{print $5}')
                    [ -z "$nr_ul_bandwidth_num" ] && nr_ul_bandwidth_num="$nr_serving_bandwidth_num"
                    nr_ul_bandwidth=$(get_bandwidth "NR" ${nr_ul_bandwidth_num})
                    nr_sinr_num=$(echo "$response" | awk -F',' '{print $11}')
                    nr_sinr=$(get_sinr "NR" ${nr_sinr_num})
                    nr_rxlev_num=$(echo "$response" | awk -F',' '{print $12}')
                    nr_rxlev=$(get_rxlev "NR" ${nr_rxlev_num})
                    nr_rsrp_num=$(echo "$response" | awk -F',' '{print $13}')
                    nr_rsrp=$(get_rsrp "NR" ${nr_rsrp_num})
                    nr_rsrq_num=$(echo "$response" | awk -F',' '{print $14}' | sed 's/\r//g')
                    nr_rsrq=$(get_rsrq "NR" ${nr_rsrq_num})
                ;;
                "LTE-NR")
                    network_mode="EN-DC Mode"
                    local gtcc_line gtcc_rat
                    for gtcc_line in $gtcc_lines; do
                        case "$gtcc_line" in *,*) ;; *) continue ;; esac
                        gtcc_rat=$(printf '%s' "$gtcc_line" | awk -F',' '{gsub(/[ \r\t]/,"",$2); print $2}')
                        if [ "$gtcc_rat" = "4" ] && [ -z "${endc_lte_mcc:-}" ]; then
                            endc_lte_mcc=$(echo "$gtcc_line" | awk -F',' '{print $3}')
                            endc_lte_mnc=$(echo "$gtcc_line" | awk -F',' '{print $4}')
                            endc_lte_tac=$(echo "$gtcc_line" | awk -F',' '{print $5}')
                            fibocom_is_invalid_hex "$endc_lte_tac" && endc_lte_tac="" || endc_lte_tac=$(fibocom_hex_to_dec "$endc_lte_tac")
                            endc_lte_cell_id=$(echo "$gtcc_line" | awk -F',' '{print $6}')
                            fibocom_is_invalid_hex "$endc_lte_cell_id" && endc_lte_cell_id="" || endc_lte_cell_id=$(fibocom_hex_to_dec "$endc_lte_cell_id")
                            endc_lte_earfcn=$(echo "$gtcc_line" | awk -F',' '{print $7}')
                            fibocom_is_invalid_hex "$endc_lte_earfcn" && endc_lte_earfcn="" || endc_lte_earfcn=$(fibocom_hex_to_dec "$endc_lte_earfcn")
                            endc_lte_physical_cell_id=$(echo "$gtcc_line" | awk -F',' '{print $8}')
                            fibocom_is_invalid_hex "$endc_lte_physical_cell_id" && endc_lte_physical_cell_id="" || endc_lte_physical_cell_id=$(fibocom_hex_to_dec "$endc_lte_physical_cell_id")
                            endc_lte_band_num=$(echo "$gtcc_line" | awk -F',' '{print $9}')
                            endc_lte_band=$(get_band "LTE" "${endc_lte_band_num}")
                            [ -z "$endc_lte_band" ] && [ -n "$endc_lte_earfcn" ] && endc_lte_band=$(fibocom_arfcn_to_band "LTE" "$endc_lte_earfcn")
                            ul_bandwidth_num=$(echo "$gtcc_line" | awk -F',' '{print $10}')
                            endc_lte_ul_bandwidth=$(get_bandwidth "LTE" "${ul_bandwidth_num}")
                            endc_lte_dl_bandwidth="$endc_lte_ul_bandwidth"
                            endc_lte_rssnr_num=$(echo "$gtcc_line" | awk -F',' '{print $11}')
                            endc_lte_rssnr=$(get_rssnr "${endc_lte_rssnr_num}")
                            endc_lte_rxlev_num=$(echo "$gtcc_line" | awk -F',' '{print $12}')
                            endc_lte_rxlev=$(get_rxlev "LTE" "${endc_lte_rxlev_num}")
                            endc_lte_rsrp_num=$(echo "$gtcc_line" | awk -F',' '{print $13}')
                            endc_lte_rsrp=$(get_rsrp "LTE" "${endc_lte_rsrp_num}")
                            endc_lte_rsrq_num=$(echo "$gtcc_line" | awk -F',' '{print $14}' | tr -d '\r')
                            endc_lte_rsrq=$(get_rsrq "LTE" "${endc_lte_rsrq_num}")
                        elif [ "$gtcc_rat" = "9" ] && [ -z "${endc_nr_mcc:-}" ]; then
                            endc_nr_mcc=$(echo "$gtcc_line" | awk -F',' '{print $3}')
                            endc_nr_mnc=$(echo "$gtcc_line" | awk -F',' '{print $4}')
                            endc_nr_tac=$(echo "$gtcc_line" | awk -F',' '{print $5}')
                            fibocom_is_invalid_hex "$endc_nr_tac" && endc_nr_tac="" || endc_nr_tac=$(fibocom_hex_to_dec "$endc_nr_tac")
                            endc_nr_cell_id=$(echo "$gtcc_line" | awk -F',' '{print $6}')
                            fibocom_is_invalid_hex "$endc_nr_cell_id" && endc_nr_cell_id="" || endc_nr_cell_id=$(fibocom_hex_to_dec "$endc_nr_cell_id")
                            endc_nr_arfcn=$(echo "$gtcc_line" | awk -F',' '{print $7}')
                            fibocom_is_invalid_hex "$endc_nr_arfcn" && endc_nr_arfcn="" || endc_nr_arfcn=$(fibocom_hex_to_dec "$endc_nr_arfcn")
                            endc_nr_physical_cell_id=$(echo "$gtcc_line" | awk -F',' '{print $8}')
                            fibocom_is_invalid_hex "$endc_nr_physical_cell_id" && endc_nr_physical_cell_id="" || endc_nr_physical_cell_id=$(fibocom_hex_to_dec "$endc_nr_physical_cell_id")
                            endc_nr_band_num=$(fibocom_normalize_nr_band "$(echo "$gtcc_line" | awk -F',' '{print $9}')")
                            endc_nr_band=$(get_band "NR" "${endc_nr_band_num}")
                            [ -z "$endc_nr_band" ] && [ -n "$endc_nr_arfcn" ] && endc_nr_band=$(fibocom_arfcn_to_band "NR" "$endc_nr_arfcn")
                            nr_dl_bandwidth_num=$(echo "$gtcc_line" | awk -F',' '{print $10}')
                            endc_nr_dl_bandwidth=$(get_bandwidth "NR" "${nr_dl_bandwidth_num}")
                            endc_nr_sinr_num=$(echo "$gtcc_line" | awk -F',' '{print $11}')
                            endc_nr_sinr=$(get_sinr "NR" "${endc_nr_sinr_num}")
                            endc_nr_rxlev_num=$(echo "$gtcc_line" | awk -F',' '{print $12}')
                            endc_nr_rxlev=$(get_rxlev "NR" "${endc_nr_rxlev_num}")
                            endc_nr_rsrp_num=$(echo "$gtcc_line" | awk -F',' '{print $13}')
                            endc_nr_rsrp=$(get_rsrp "NR" "${endc_nr_rsrp_num}")
                            endc_nr_rsrq_num=$(echo "$gtcc_line" | awk -F',' '{print $14}' | tr -d '\r')
                            endc_nr_rsrq=$(get_rsrq "NR" "${endc_nr_rsrq_num}")
                        fi
                    done
                    ;;
                "LTE"|"eMTC"|"NB-IoT")
                    network_mode="LTE Mode"
                    lte_mcc=$(echo "$response" | awk -F',' '{print $3}')
                    lte_mnc=$(echo "$response" | awk -F',' '{print $4}')
                    lte_tac=$(echo "$response" | awk -F',' '{print $5}')
                    fibocom_is_invalid_hex "$lte_tac" && lte_tac="" || lte_tac=$(fibocom_hex_to_dec "$lte_tac")
                    lte_cell_id=$(echo "$response" | awk -F',' '{print $6}')
                    fibocom_is_invalid_hex "$lte_cell_id" && lte_cell_id="" || lte_cell_id=$(fibocom_hex_to_dec "$lte_cell_id")
                    lte_earfcn=$(echo "$response" | awk -F',' '{print $7}')
                    fibocom_is_invalid_hex "$lte_earfcn" && lte_earfcn="" || lte_earfcn=$(fibocom_hex_to_dec "$lte_earfcn")
                    lte_physical_cell_id=$(echo "$response" | awk -F',' '{print $8}')
                    fibocom_is_invalid_hex "$lte_physical_cell_id" && lte_physical_cell_id="" || lte_physical_cell_id=$(fibocom_hex_to_dec "$lte_physical_cell_id")
                    lte_band_num=$(echo "$response" | awk -F',' '{print $9}')
                    lte_band=$(get_band "LTE" ${lte_band_num})
                    [ -z "$lte_band" ] && [ -n "$lte_earfcn" ] && lte_band=$(fibocom_arfcn_to_band "LTE" "$lte_earfcn")
                    ul_bandwidth_num=$(echo "$response" | awk -F',' '{print $10}')
                    lte_ul_bandwidth=$(get_bandwidth "LTE" ${ul_bandwidth_num})
                    lte_dl_bandwidth="$lte_ul_bandwidth"
                    lte_rssnr_num=$(echo "$response" | grep "," | head -n1 | awk -F',' '{print $11}')
                    lte_rssnr=$(get_rssnr "${lte_rssnr_num}")
                    lte_rxlev_num=$(echo "$response" | awk -F',' '{print $12}')
                    lte_rxlev=$(get_rxlev "LTE" ${lte_rxlev_num})
                    lte_rsrp_num=$(echo "$response" | awk -F',' '{print $13}')
                    lte_rsrp=$(get_rsrp "LTE" ${lte_rsrp_num})
                    lte_rsrq_num=$(echo "$response" | awk -F',' '{print $14}' | sed 's/\r//g')
                    lte_rsrq=$(get_rsrq "LTE" ${lte_rsrq_num})
                    lte_rssi="$rssi_actual"
                ;;
                "WCDMA"|"UMTS")
                    network_mode="WCDMA Mode"
                    wcdma_mcc=$(echo "$response" | awk -F',' '{print $3}')
                    wcdma_mnc=$(echo "$response" | awk -F',' '{print $4}')
                    wcdma_lac=$(echo "$response" | awk -F',' '{print $5}')
                    wcdma_cell_id=$(echo "$response" | awk -F',' '{print $6}')
                    wcdma_uarfcn=$(echo "$response" | awk -F',' '{print $7}')
                    wcdma_psc=$(echo "$response" | awk -F',' '{print $8}')
                    wcdma_band_num=$(echo "$response" | awk -F',' '{print $9}')
                    wcdma_band=$(get_band "WCDMA" ${wcdma_band_num})
                    wcdma_ecno=$(echo "$response" | awk -F',' '{print $10}')
                    wcdma_rscp=$(echo "$response" | awk -F',' '{print $11}')
                    wcdma_rac=$(echo "$response" | awk -F',' '{print $12}')
                    wcdma_rxlev_num=$(echo "$response" | awk -F',' '{print $13}')
                    wcdma_rxlev=$(get_rxlev "WCDMA" ${wcdma_rxlev_num})
                    wcdma_reserved=$(echo "$response" | awk -F',' '{print $14}')
                    wcdma_ecio_num=$(echo "$response" | awk -F',' '{print $15}' | sed 's/\r//g')
                    wcdma_ecio=$(get_ecio ${wcdma_ecio_num})
                ;;
            esac

            #联发科平台特殊处理（FM350-GL）
            [ "$platform" = "mediatek" ] && {
                if fibocom_is_invalid_sig "$nr_sinr_num"; then
                    nr_sinr=""
                else
                    nr_sinr="${nr_sinr_num}"
                fi
                if fibocom_is_invalid_sig "$endc_nr_sinr_num"; then
                    endc_nr_sinr=""
                else
                    endc_nr_sinr="${endc_nr_sinr_num}"
                fi
            }

            #只选择第一个，然后退出
            break
        }
    done
    class="Cell Information"
    add_plain_info_entry "network_mode" "$network_mode" "Network Mode"
    case $network_mode in
    "NR5G-SA Mode"*)
        # Use helper function for 5G
        extra_info="NR5G-SA"
        set_5g_cell_info "$nr_mcc" "$nr_mnc" "$nr_tac" "$nr_cell_id" "$nr_arfcn" \
            "$nr_physical_cell_id" "$nr_band" "${nr_ul_bandwidth}M" "${nr_dl_bandwidth}M" \
            "$nr_rsrp" "$nr_rsrq" "$nr_sinr" "" "$nr_rxlev"
        add_plain_info_entry "SCS" "$nr_scs" "SCS"
        add_plain_info_entry "Srxlev" "$nr_srxlev" "Serving Cell Receive Level"
        [ -n "$pcc_dl_mimo" ] && add_plain_info_entry "DL MIMO" "$pcc_dl_mimo" "DL MIMO"
        [ -n "$pcc_ul_mimo" ] && add_plain_info_entry "UL MIMO" "$pcc_ul_mimo" "UL MIMO"
        [ -n "$pcc_dl_mod" ] && add_plain_info_entry "DL Modulation" "$pcc_dl_mod" "DL Modulation"
        [ -n "$pcc_ul_mod" ] && add_plain_info_entry "UL Modulation" "$pcc_ul_mod" "UL Modulation"
        # Add CA info if present
        if [ $ca_count -gt 1 ]; then
            add_ca_info "5G" "$scc_arfcn" "$scc_pci" "$scc_band" "${scc_ul_bandwidth}M" "${scc_dl_bandwidth}M"
            case "$scc_ul_bandwidth" in *[0-9]*) add_plain_info_entry "UL CA" "Yes" "UL CA" ;; esac
        fi
        ;;
    "EN-DC Mode"*)
        # LTE part
        add_plain_info_entry "LTE" "LTE" ""
        extra_info="LTE"
        set_4g_cell_info "$endc_lte_mcc" "$endc_lte_mnc" "$endc_lte_tac" "$endc_lte_cell_id" \
            "$endc_lte_earfcn" "$endc_lte_physical_cell_id" "$endc_lte_band" \
            "${endc_lte_ul_bandwidth}M" "${endc_lte_dl_bandwidth}M" "$endc_lte_rsrp" "$endc_lte_rsrq" \
            "" "$endc_lte_rssnr" "$endc_lte_rxlev"
        add_plain_info_entry "CQI" "$endc_lte_cql" "Channel Quality Indicator"
        add_plain_info_entry "TX Power" "$endc_lte_tx_power" "TX Power"
        add_plain_info_entry "Srxlev" "$endc_lte_srxlev" "Serving Cell Receive Level"
        # NR5G-NSA part
        add_plain_info_entry "NR5G-NSA" "NR5G-NSA" ""
        extra_info="NR5G-NSA"
        set_5g_cell_info "$endc_nr_mcc" "$endc_nr_mnc" "$endc_nr_tac" "$endc_nr_cell_id" \
            "$endc_nr_arfcn" "$endc_nr_physical_cell_id" "$endc_nr_band" "" "${endc_nr_dl_bandwidth}M" \
            "$endc_nr_rsrp" "$endc_nr_rsrq" "$endc_nr_sinr" "" "$endc_nr_rxlev"
        add_plain_info_entry "SCS" "$endc_nr_scs" "SCS"
        ;;
    "LTE Mode"*)
        extra_info="LTE"
        set_4g_cell_info "$lte_mcc" "$lte_mnc" "$lte_tac" "$lte_cell_id" "$lte_earfcn" \
            "$lte_physical_cell_id" "$lte_band" "${lte_ul_bandwidth}M" "${lte_dl_bandwidth}M" \
            "$lte_rsrp" "$lte_rsrq" "" "$lte_rssnr" "$lte_rxlev"
        add_bar_info_entry "RSSI" "$lte_rssi" "Received Signal Strength Indicator" -120 -20 dBm
        add_plain_info_entry "CQI" "$lte_cql" "Channel Quality Indicator"
        add_plain_info_entry "TX Power" "$lte_tx_power" "TX Power"
        add_plain_info_entry "Srxlev" "$lte_srxlev" "Serving Cell Receive Level"
        [ -n "$pcc_dl_mimo" ] && add_plain_info_entry "DL MIMO" "$pcc_dl_mimo" "DL MIMO"
        [ -n "$pcc_ul_mimo" ] && add_plain_info_entry "UL MIMO" "$pcc_ul_mimo" "UL MIMO"
        [ -n "$pcc_dl_mod" ] && add_plain_info_entry "DL Modulation" "$pcc_dl_mod" "DL Modulation"
        [ -n "$pcc_ul_mod" ] && add_plain_info_entry "UL Modulation" "$pcc_ul_mod" "UL Modulation"
        ;;
    "WCDMA Mode")
        extra_info="WCDMA"
        set_3g_cell_info "$wcdma_mcc" "$wcdma_mnc" "$wcdma_lac" "$wcdma_cell_id" \
            "$wcdma_uarfcn" "$wcdma_psc" "$wcdma_band" "" "" "$wcdma_rscp" "" "$wcdma_ecio" \
            "$wcdma_rxlev" "$wcdma_rac"
        add_plain_info_entry "Ec/No" "$wcdma_ecno" "Ec/No"
        add_plain_info_entry "Physical Channel" "$wcdma_phych" "Physical Channel"
        add_plain_info_entry "Spreading Factor" "$wcdma_sf" "Spreading Factor"
        add_plain_info_entry "Slot" "$wcdma_slot" "Slot"
        add_plain_info_entry "Speech Code" "$wcdma_speech_code" "Speech Code"
        add_plain_info_entry "Compression Mode" "$wcdma_com_mod" "Compression Mode"
        ;;
    esac
}

get_current_band()
{
    local response ca_response rat network_mode status line

    response=$(cmd_gtccinfo_query "$at_port")
    ca_response=$(cmd_gtcainfo_query "$at_port")
    rat=$(echo "$response" | grep "service" | awk -F' ' '{print $1}' | head -n 1)

    [ -z "$rat" ] && {
        local rat_num
        rat_num=$(cmd_cops_query "$at_port" | grep "+COPS:" | awk -F',' '{print $4}' | sed 's/\r//g')
        rat=$(get_rat "$rat_num")
    }

    case "$rat" in
        "NR")
            network_mode="NR5G-SA"
            ;;
        "LTE-NR")
            network_mode="EN-DC"
            ;;
        "LTE"|"eMTC"|"NB-IoT")
            network_mode="LTE"
            ;;
        "WCDMA"|"UMTS")
            network_mode="WCDMA"
            ;;
        *)
            network_mode="$rat"
            status="not_registered"
            ;;
    esac
    [ -z "$status" ] && status="ok"

    json_add_object "current_band"
    json_add_string "status" "$status"
    json_add_string "vendor" "$_Vendor"
    json_add_string "network_mode" "$network_mode"
    json_add_array "cells"

    while IFS= read -r line; do
        [ -n "$line" ] || continue
        [[ "$line" = *","* ]] || continue

        case "$rat" in
            "NR")
                qmodem_add_current_band_cell "pcc" "NR" \
                    "$(get_band "NR" "$(echo "$line" | awk -F',' '{print $9}')")" \
                    "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $7}')")" \
                    "NR-ARFCN" \
                    "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $8}')")" \
                    "$(get_bandwidth "NR" "$(echo "$ca_response" | grep "PCC" | awk -F',' '{print $5}' | head -n 1)")" \
                    "$(get_bandwidth "NR" "$(echo "$ca_response" | grep "PCC" | awk -F',' '{print $4}' | head -n 1)")" \
                    ""
                ;;
            "LTE-NR")
                case "$(echo "$line" | awk -F',' '{print $2}')" in
                    "4")
                        qmodem_add_current_band_cell "pcc" "LTE" \
                            "$(get_band "LTE" "$(echo "$line" | awk -F',' '{print $9}')")" \
                            "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $7}')")" \
                            "EARFCN" \
                            "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $8}')")" \
                            "$(get_bandwidth "LTE" "$(echo "$line" | awk -F',' '{print $10}')")" \
                            "$(get_bandwidth "LTE" "$(echo "$line" | awk -F',' '{print $10}')")" \
                            ""
                        ;;
                    "9")
                        qmodem_add_current_band_cell "nsa" "NR" \
                            "$(get_band "NR" "$(echo "$line" | awk -F',' '{print $9}')")" \
                            "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $7}')")" \
                            "NR-ARFCN" \
                            "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $8}')")" \
                            "" \
                            "$(get_bandwidth "NR" "$(echo "$line" | awk -F',' '{print $10}')")" \
                            ""
                        ;;
                esac
                continue
                ;;
            "LTE"|"eMTC"|"NB-IoT")
                qmodem_add_current_band_cell "pcc" "LTE" \
                    "$(get_band "LTE" "$(echo "$line" | awk -F',' '{print $9}')")" \
                    "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $7}')")" \
                    "EARFCN" \
                    "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $8}')")" \
                    "$(get_bandwidth "LTE" "$(echo "$line" | awk -F',' '{print $10}')")" \
                    "$(get_bandwidth "LTE" "$(echo "$line" | awk -F',' '{print $10}')")" \
                    ""
                ;;
            "WCDMA"|"UMTS")
                qmodem_add_current_band_cell "pcc" "WCDMA" \
                    "$(get_band "WCDMA" "$(echo "$line" | awk -F',' '{print $9}')")" \
                    "$(echo "$line" | awk -F',' '{print $7}')" \
                    "UARFCN" \
                    "$(echo "$line" | awk -F',' '{print $8}')" \
                    "" \
                    "" \
                    ""
                ;;
        esac

        break
    done <<EOF
$(echo "$response")
EOF

    case "$rat" in
        "NR"|"LTE-NR")
            while IFS= read -r line; do
                [ -n "$line" ] || continue
                echo "$line" | grep -q "SCC" || continue

                qmodem_add_current_band_cell "scc" "NR" \
                    "$(get_band "NR" "$(echo "$line" | awk -F',' '{print $3}')")" \
                    "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $5}')")" \
                    "NR-ARFCN" \
                    "$(fibocom_hex_to_dec "$(echo "$line" | awk -F',' '{print $4}')")" \
                    "" \
                    "$(get_bandwidth "NR" "$(echo "$line" | awk -F',' '{print $6}')")" \
                    ""
            done <<EOF
$(echo "$ca_response")
EOF
            ;;
    esac

    json_close_array
    json_close_object
}

get_current_band_capabilities()
{
    json_add_object "current_band_capabilities"
    json_add_boolean "supported" 1
    json_add_string "vendor" "$_Vendor"
    json_add_string "method" "AT+GTCCINFO?"
    json_add_string "schema" "current_band"
    json_close_object
}

# get sim switch capabilities
sim_switch_capabilities(){
    case $platform in
        "qualcomm") sim_switch="1" ;;
        "mediatek") sim_switch="1" ;;
        *) sim_switch="0" ;;
    esac
    json_add_string "supportSwitch" "$sim_switch"
    json_add_array "simSlots"
    json_add_string "" "0"
    json_add_string "" "1"
    json_close_array
}

get_sim_slot(){
	local expect_response="+GTDUALSIM"
    response=$(cmd_gtdualsim_query "$at_port" |grep $expect_response)
    case $platform in
        "qualcomm")
            sim_slot=$(echo "$response" | awk -F': ' '{print $2}' | awk -F',' '{print $1}' | tr -d '\r')
            ;;
        "mediatek")
            sim_slot=$(echo "$response" | awk -F': ' '{print $2}' | awk -F',' '{print $1}' | xargs)
            ;;
        *)
            sim_slot="unknown"
            ;;
    esac
    json_add_string "sim_slot" "$sim_slot"
}

set_sim_slot(){
    local sim_slot_param=$1 rc=1
    response=$(cmd_gtdualsim_set "$at_port" "$sim_slot_param")
    if printf '%s\n' "$response" | tr -d '\r' | grep -q '^OK$'; then
        json_add_boolean "success" 1
        rc=0
    else
        json_add_boolean "success" 0
    fi
    json_add_string "result" "$response"
    return "$rc"
}

fibocom_usage_to_bytes()
{
    local value="$1"
    local unit="$2"

    case "$value" in
        ''|*[!0-9.]*)
            echo 0
            return
            ;;
    esac

    case "$unit" in
        0) multiplier=1 ;;
        1) multiplier=1024 ;;
        2) multiplier=1048576 ;;
        3) multiplier=1073741824 ;;
        4) multiplier=1099511627776 ;;
        *) multiplier=1 ;;
    esac

    awk -v value="$value" -v multiplier="$multiplier" 'BEGIN { printf "%.0f", value * multiplier }'
}

fibocom_get_netdev_usage_stats()
{
    local netdev rx_bytes tx_bytes updated_at

    netdev=$(uci -q get "qmodem.${config_section}.network")
    [ -z "$netdev" ] && [ -n "$modem_path" ] && netdev=$(ls "$(find "$modem_path" -name net 2>/dev/null | tail -n1)" 2>/dev/null | head -n1)
    [ -z "$netdev" ] && return 1

    rx_bytes=$(cat "/sys/class/net/${netdev}/statistics/rx_bytes" 2>/dev/null)
    tx_bytes=$(cat "/sys/class/net/${netdev}/statistics/tx_bytes" 2>/dev/null)

    case "$rx_bytes" in ''|*[!0-9]*) rx_bytes=0 ;; esac
    case "$tx_bytes" in ''|*[!0-9]*) tx_bytes=0 ;; esac

    [ "$rx_bytes" = "0" ] && [ "$tx_bytes" = "0" ] && return 1

    updated_at=$(date +%s)
    json_add_boolean "available" 1
    json_add_int "updated_at" "$updated_at"
    json_add_int "total_rx_bytes" "$rx_bytes"
    json_add_int "total_tx_bytes" "$tx_bytes"
    json_add_string "source" "netdev"
    json_add_string "netdev" "$netdev"
    return 0
}

get_usage_stats()
{
    local response usage_value usage_unit total_bytes updated_at

    response=$(cmd_gtusagerec_query "$at_port")
    usage_value=$(echo "$response" | awk -F'[:, ]+' '/\+GTUSAGEREC:/ {gsub(/\r/, "", $2); print $2; exit}')
    usage_unit=$(echo "$response" | awk -F'[:, ]+' '/\+GTUSAGEREC:/ {gsub(/\r/, "", $3); print $3; exit}')
    total_bytes=$(fibocom_usage_to_bytes "$usage_value" "$usage_unit")

    if echo "$response" | grep -q "+GTUSAGEREC:"; then
        updated_at=$(date +%s)
        json_add_boolean "available" 1
        json_add_int "updated_at" "$updated_at"
        json_add_int "total_rx_bytes" "$total_bytes"
        json_add_int "total_tx_bytes" 0
        json_add_string "total_bytes" "$total_bytes"
        json_add_string "raw_value" "$usage_value"
        json_add_string "raw_unit" "$usage_unit"
        json_add_string "source" "modem"
    else
        fibocom_get_netdev_usage_stats && return
        json_add_boolean "available" 0
        json_add_int "updated_at" 0
        json_add_int "total_rx_bytes" 0
        json_add_int "total_tx_bytes" 0
        json_add_string "error" "$response"
    fi
}

write_usage_stats()
{
    local response

    response=$(cmd_gtusagerec "$at_port")
    echo "$response" | grep -qi "OK"
}

clear_usage_stats()
{
    local response

    response=$(cmd_gtusagerec "$at_port" "0")
    if echo "$response" | grep -qi "OK"; then
        json_add_boolean "result" 1
    else
        json_add_boolean "result" 0
    fi
}
