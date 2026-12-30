#!/bin/sh
# Copyright (C) 2025 sfwtw <sfwtw@qq.com>
_Vendor="telit"
_Author="sfwtw"
_Maintainer="sfwtw <sfwtw@qq.com>"
source "${QMODEM_HOME:-/usr/share/qmodem}/generic.sh"
source "${QMODEM_HOME:-/usr/share/qmodem}/cmds/telit.sh"
debug_subject="telit_ctrl"

vendor_get_disabled_features()
{
    json_add_string "" "IMEI"
    json_add_string "" "NeighborCell"
}

get_mode()
{
    local mode_num=$(cmd_usbcfg_query "$at_port" | tr -d '\r' | grep "#USBCFG:" | awk -F': ' '{print $2}')
    case "$mode_num" in
        "0") mode="rndis" ;;
        "1") mode="qmi" ;;
        "2") mode="mbim" ;;
        "3") mode="ecm" ;;
        *) mode="${mode_num}" ;;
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

set_mode()
{
    local mode=$1
    case $mode in
        "rndis") mode="0" ;;
        "qmi") mode="1" ;;
        "mbim") mode="2" ;;
        "ecm") mode="3" ;;
        *)
            qmodem_select_result
            json_add_boolean "success" 0
            json_add_string "status" "Invalid mode: $mode"
            json_close_object
            return 1
            ;;
    esac
    res=$(cmd_usbcfg_set "$at_port" "$mode")
    qmodem_select_result
    json_add_string "set_mode" "$res"
    json_close_object
}

get_network_prefer()
{
    local response=$(cmd_ws46_query "$at_port" | grep "+WS46:" | awk -F': ' '{print $2}' | sed 's/\r//g')
    
    network_prefer_3g="0";
    network_prefer_4g="0";
    network_prefer_5g="0";

    #匹配不同的网络类型
    local auto=$(echo "${response}" | grep "38")
    if [ -n "$auto" ]; then
        network_prefer_3g="1"
        network_prefer_4g="1"
        network_prefer_5g="1"
    else
        local wcdma=$(echo "${response}" | grep "22" || echo "${response}" | grep "31" || echo "${response}" | grep "38" || echo "${response}" | grep "40")
        local lte=$(echo "${response}" | grep "28" || echo "${response}" | grep "31" || echo "${response}" | grep "37" || echo "${response}" | grep "38")
        local nr=$(echo "${response}" | grep "36" || echo "${response}" | grep "37" || echo "${response}" | grep "38" || echo "${response}" | grep "40")
        if [ -n "$wcdma" ]; then
            network_prefer_3g="1"
        fi
        if [ -n "$lte" ]; then
            network_prefer_4g="1"
        fi
        if [ -n "$nr" ]; then
            network_prefer_5g="1"
        fi
    fi
    json_add_object network_prefer
    json_add_string 3G $network_prefer_3g
    json_add_string 4G $network_prefer_4g
    json_add_string 5G $network_prefer_5g
    json_close_object
}

set_network_prefer()
{
    network_prefer_3g=$(echo $1 |jq -r 'contains(["3G"])')
    network_prefer_4g=$(echo $1 |jq -r 'contains(["4G"])')
    network_prefer_5g=$(echo $1 |jq -r 'contains(["5G"])')
    length=$(echo $1 |jq -r 'length')

    case "$length" in
        "1")
            if [ "$network_prefer_3g" = "true" ]; then
                network_prefer_config="22"
            elif [ "$network_prefer_4g" = "true" ]; then
                network_prefer_config="28"
            elif [ "$network_prefer_5g" = "true" ]; then
                network_prefer_config="36"
            fi
        ;;
        "2")
            if [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_4g" = "true" ]; then
                network_prefer_config="31"
            elif [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                network_prefer_config="40"
            elif [ "$network_prefer_4g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                network_prefer_config="37"
            fi
        ;;
        "3") network_prefer_config="38" ;;
        *) network_prefer_config="38" ;;
    esac

    local res
    res=$(cmd_ws46_set "$at_port" "$network_prefer_config" 2>&1)
    qmodem_select_result
    json_add_string "set_network_prefer" "$res"
    json_close_object
}

get_voltage()
{
    local voltage=$(cmd_cbc "$at_port" | grep "#CBC:" | awk -F',' '{print $2}' | sed 's/\r//g')
    [ -n "$voltage" ] && {
        voltage=$(awk "BEGIN {printf \"%.2f\", $voltage / 100}")
        add_plain_info_entry "voltage" "$voltage V" "Voltage" 
    }
}

get_temperature()
{   
    local temp
    QTEMP=$(cmd_tempsens "$at_port" | grep "#TEMPSENS: TSENS,")
    temp=$(echo $QTEMP | awk -F',' '{print $2}' | sed 's/\r//g')
    if [ -n "$temp" ]; then
        temp="${temp}$(printf "\xc2\xb0")C"
    fi
    add_plain_info_entry "temperature" "$temp" "Temperature"
}

base_info()
{
    m_debug  "Telit base info"

    #Name（名称）
    name=$(cmd_cgmm "$at_port" | sed -n '3p' | sed 's/\r//g')
    #Manufacturer（制造商）
    manufacturer=$(cmd_cgmi "$at_port" | sed -n '3p' | sed 's/\r//g')
    #Revision（固件版本）
    revision=$(cmd_cgmr "$at_port" | sed -n '3p' | sed 's/\r//g')
    class="Base Information"
    add_plain_info_entry "name" "$name" "Name"
    add_plain_info_entry "manufacturer" "$manufacturer" "Manufacturer"
    add_plain_info_entry "revision" "$revision" "Revision"
    add_plain_info_entry "at_port" "$at_port" "AT Port"
    get_temperature
    get_voltage
    get_connect_status
}

sim_info()
{
    m_debug  "Telit sim info"
    
    #SIM Slot（SIM卡卡槽）
    sim_slot=$(cmd_qss_query "$at_port" | grep "#QSS:" | awk -F',' '{print $3}' | sed 's/\r//g')
    if [ "$sim_slot" = "0" ]; then
        sim_slot="1"
    elif [ "$sim_slot" = "1" ]; then
        sim_slot="2"
    fi
    #IMEI（国际移动设备识别码）
    imei=$(cmd_cgsn "$at_port" | sed -n '3p' | sed 's/\r//g')

    #SIM Status（SIM状态）
    sim_status_flag=$(cmd_cpin_query "$at_port" | sed -n '3p')
    sim_status=$(get_sim_status "$sim_status_flag")

    if [ "$sim_status" != "ready" ]; then
        class="SIM Information"
        add_plain_info_entry "SIM Status" "$sim_status" "SIM Status"
        add_plain_info_entry "SIM Slot" "$sim_slot" "SIM Slot"
        add_plain_info_entry "IMEI" "$imei" "International Mobile Equipment Identity"
        return
    fi

    #ISP（互联网服务提供商）
    isp=$(cmd_cops_query "$at_port" | sed -n '3p' | awk -F'"' '{print $2}')
    # if [ "$isp" = "CHN-CMCC" ] || [ "$isp" = "CMCC" ]|| [ "$isp" = "46000" ]; then
    #     isp="中国移动"
    # # elif [ "$isp" = "CHN-UNICOM" ] || [ "$isp" = "UNICOM" ] || [ "$isp" = "46001" ]; then
    # elif [ "$isp" = "CHN-UNICOM" ] || [ "$isp" = "CUCC" ] || [ "$isp" = "46001" ]; then
    #     isp="中国联通"
    # # elif [ "$isp" = "CHN-CT" ] || [ "$isp" = "CT" ] || [ "$isp" = "46011" ]; then
    # elif [ "$isp" = "CHN-TELECOM" ] || [ "$isp" = "CTCC" ] || [ "$isp" = "46011" ]; then
    #     isp="中国电信"
    # fi

    #SIM Number（SIM卡号码，手机号）
    sim_number=$(cmd_cnum "$at_port" | qmodem_parse_cnum)

    #IMSI（国际移动用户识别码）
    imsi=$(cmd_cimi "$at_port" | sed -n '3p' | sed 's/\r//g')

    #ICCID（集成电路卡识别码）
    iccid=$(cmd_iccid "$at_port" | tr -d '\r' | grep -oE '\+ICCID:[[:space:]]*[-0-9]+' | awk '{print $2}' | tr -d '-')
    class="SIM Information"
    case "$sim_status" in
        "ready")
            add_plain_info_entry "SIM Status" "$sim_status" "SIM Status" 
            add_plain_info_entry "ISP" "$isp" "Internet Service Provider"
            add_plain_info_entry "SIM Slot" "$sim_slot" "SIM Slot"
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

network_info()
{
    m_debug  "Telit network info"

    network_type=$(cmd_cametrics "$at_port" | grep "#CAMETRICS:" | awk -F',' '{print $3}')

    response=$(cmd_cqi "$at_port" | grep "#CQI:" | sed 's/#CQI: //g' | sed 's/\r//g')

    if [ -n "$response" ]; then
        cqi=$(echo "$response" | cut -d',' -f1)
        second_value=$(echo "$response" | cut -d',' -f2)
        [ "$cqi" = "31" ] && cqi="$second_value"
    fi

    class="Network Information"
    add_plain_info_entry "Network Type" "$network_type" "Network Type"
    add_plain_info_entry "CQI DL" "$cqi" "Channel Quality Indicator for Downlink"
    qmodem_append_pdp_apn_info
}

lte_hex_to_bands() {
    local raw_value="$1"
    local range_tag="${2:-1_64}"
    local base=1
    [ "$range_tag" = "65_128" ] && base=65
    printf '%s' "$raw_value" | awk -v base="$base" '
        BEGIN { hexchars = "0123456789ABCDEF" }
        { s = s $0 }
        END {
            gsub(/[() \t\r\n]+/, "", s)
            if (s == "") exit 0
            n = split(s, tok, ",")
            for (i = 1; i <= n; i++) {
                t = tok[i]
                if (t == "") continue
                sub(/^.*-/, "", t)
                t = toupper(t)
                if (substr(t, 1, 2) == "0X") t = substr(t, 3)
                if (t == "" || t ~ /[^0-9A-F]/ || length(t) > 16) continue
                len = length(t)
                for (j = 0; j < len; j++) {
                    c = substr(t, len - j, 1)
                    v = index(hexchars, c) - 1
                    for (b = 0; b < 4 && v > 0; b++) {
                        if (v % 2 == 1) seen[base + j * 4 + b] = 1
                        v = int(v / 2)
                    }
                }
            }
            out = ""
            for (k = base; k < base + 64; k++) {
                if (seen[k]) out = (out == "" ? "B" k : out " B" k)
            }
            if (out != "") print out
        }
    '
    return 0
}

lte_bands_to_hex() {
    local bands="$1"
    printf '%s' "$bands" | awk '
        BEGIN { hexchars = "0123456789ABCDEF" }
        { s = s " " $0 }
        END {
            n = split(s, tok, "[,/: \t\r\n]+")
            for (i = 1; i <= n; i++) {
                t = tok[i]
                sub(/^[bB]/, "", t)
                if (t ~ /^[0-9]+$/) {
                    v = t + 0
                    if (v >= 1 && v <= 64) lo[v - 1] = 1
                    else if (v >= 65 && v <= 128) hi[v - 65] = 1
                }
            }
            out_lo = ""; out_hi = ""; s_lo = 0; s_hi = 0
            for (nib = 15; nib >= 0; nib--) {
                v1 = (lo[nib*4] ? 1 : 0) + (lo[nib*4+1] ? 2 : 0) + (lo[nib*4+2] ? 4 : 0) + (lo[nib*4+3] ? 8 : 0)
                v2 = (hi[nib*4] ? 1 : 0) + (hi[nib*4+1] ? 2 : 0) + (hi[nib*4+2] ? 4 : 0) + (hi[nib*4+3] ? 8 : 0)
                if (v1 > 0 || s_lo) { out_lo = out_lo substr(hexchars, v1 + 1, 1); s_lo = 1 }
                if (v2 > 0 || s_hi) { out_hi = out_hi substr(hexchars, v2 + 1, 1); s_hi = 1 }
            }
            if (out_lo == "") out_lo = "0"
            if (out_hi == "") out_hi = "0"
            print out_lo "," out_hi
        }
    '
}

nr_hex_to_bands() {
    local raw_value="$1"
    local range_tag="${2:-1_64}"
    local base=1
    [ "$range_tag" = "65_128" ] && base=65
    printf '%s' "$raw_value" | awk -v base="$base" '
        BEGIN { hexchars = "0123456789ABCDEF" }
        { s = s $0 }
        END {
            gsub(/[() \t\r\n]+/, "", s)
            if (s == "") exit 0
            n = split(s, tok, ",")
            for (i = 1; i <= n; i++) {
                t = tok[i]
                if (t == "") continue
                sub(/^.*-/, "", t)
                t = toupper(t)
                if (substr(t, 1, 2) == "0X") t = substr(t, 3)
                if (t == "" || t ~ /[^0-9A-F]/ || length(t) > 16) continue
                len = length(t)
                for (j = 0; j < len; j++) {
                    c = substr(t, len - j, 1)
                    v = index(hexchars, c) - 1
                    for (b = 0; b < 4 && v > 0; b++) {
                        if (v % 2 == 1) seen[base + j * 4 + b] = 1
                        v = int(v / 2)
                    }
                }
            }
            out = ""
            for (k = base; k < base + 64; k++) {
                if (seen[k]) out = (out == "" ? "N" k : out " N" k)
            }
            if (out != "") print out
        }
    '
    return 0
}

nr_bands_to_hex() {
    local bands="$1"
    printf '%s' "$bands" | awk '
        BEGIN { hexchars = "0123456789ABCDEF" }
        { s = s " " $0 }
        END {
            n = split(s, tok, "[,/: \t\r\n]+")
            for (i = 1; i <= n; i++) {
                t = tok[i]
                sub(/^[nN]/, "", t)
                if (t ~ /^[0-9]+$/) {
                    v = t + 0
                    if (v >= 1 && v <= 64) lo[v - 1] = 1
                    else if (v >= 65 && v <= 128) hi[v - 65] = 1
                }
            }
            out_lo = ""; out_hi = ""; s_lo = 0; s_hi = 0
            for (nib = 15; nib >= 0; nib--) {
                v1 = (lo[nib*4] ? 1 : 0) + (lo[nib*4+1] ? 2 : 0) + (lo[nib*4+2] ? 4 : 0) + (lo[nib*4+3] ? 8 : 0)
                v2 = (hi[nib*4] ? 1 : 0) + (hi[nib*4+1] ? 2 : 0) + (hi[nib*4+2] ? 4 : 0) + (hi[nib*4+3] ? 8 : 0)
                if (v1 > 0 || s_lo) { out_lo = out_lo substr(hexchars, v1 + 1, 1); s_lo = 1 }
                if (v2 > 0 || s_hi) { out_hi = out_hi substr(hexchars, v2 + 1, 1); s_hi = 1 }
            }
            if (out_lo == "") out_lo = "0"
            if (out_hi == "") out_hi = "0"
            print out_lo "," out_hi
        }
    '
}

_telit_bnd_extract_group() {
    local line="$1" idx="$2"
    printf '%s' "$line" | awk -v target="$idx" '
        { s = s $0 }
        END {
            gsub(/\r/, "", s)
            p = index(s, "#BND:")
            if (p == 0) exit 0
            s = substr(s, p + 5)
            cur = 0
            while (1) {
                l = index(s, "(")
                if (l == 0) exit 0
                s = substr(s, l + 1)
                r = index(s, ")")
                if (r == 0) exit 0
                cur++
                if (cur == target) {
                    print substr(s, 1, r - 1)
                    exit 0
                }
                s = substr(s, r + 1)
            }
        }
    '
}

_telit_bnd_range_union_hex() {
    local grp="$1"
    printf '%s' "$grp" | awk '
        BEGIN { hexchars = "0123456789ABCDEF" }
        { s = s $0 }
        END {
            gsub(/[[:space:]\r()]+/, "", s)
            if (s == "") exit 0
            n = split(s, tok, ",")
            for (i = 1; i <= n; i++) {
                t = tok[i]
                if (t == "") exit 0
                sub(/^.*-/, "", t)
                t = toupper(t)
                if (substr(t, 1, 2) == "0X") t = substr(t, 3)
                if (t == "" || t ~ /[^0-9A-F]/ || length(t) > 16) exit 0
                len = length(t)
                for (j = 0; j < len; j++) {
                    c = substr(t, len - j, 1)
                    v = index(hexchars, c) - 1
                    for (b = 0; b < 4 && v > 0; b++) {
                        if (v % 2 == 1) bit[j * 4 + b] = 1
                        v = int(v / 2)
                    }
                }
            }
            out = ""
            started = 0
            for (nib = 15; nib >= 0; nib--) {
                val = (bit[nib*4] ? 1 : 0) + (bit[nib*4+1] ? 2 : 0) + (bit[nib*4+2] ? 4 : 0) + (bit[nib*4+3] ? 8 : 0)
                if (val > 0 || started) {
                    out = out substr(hexchars, val + 1, 1)
                    started = 1
                }
            }
            if (out == "") out = "0"
            print out
        }
    '
}

_telit_clean_hex() {
    local raw="$1"
    printf '%s' "$raw" | awk '
        { s = s $0 }
        END {
            gsub(/\r/, "", s)
            sub(/[[:space:]]*OK[[:space:]]*$/, "", s)
            gsub(/[[:space:]]+/, "", s)
            s = toupper(s)
            if (substr(s, 1, 2) == "0X") s = substr(s, 3)
            if (s ~ /^[0-9A-F]+$/ && length(s) <= 16) print s
        }
    '
}

get_lockband()
{
    json_add_object "lockband"
    m_debug "Telit get lockband info"
    get_lockband_config_res=$(cmd_bnd_query "$at_port" | tr -d '\r' | grep '#BND:' | head -n1 | sed 's/[[:space:]]*OK[[:space:]]*$//')
    get_available_band_res=$(cmd_bnd_list_query "$at_port" | tr -d '\r' | grep '#BND:' | head -n1)
    json_add_object "LTE"
    json_add_array "available_band"
    json_close_array
    json_add_array "lock_band"
    json_close_array
    json_close_object
    json_add_object "NR_NSA"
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
    lte_avalible_band_1_64=$(_telit_bnd_extract_group "$get_available_band_res" 3)
    lte_avalible_band_65_128=$(_telit_bnd_extract_group "$get_available_band_res" 4)
    lte_avalible_band="$(lte_hex_to_bands "$lte_avalible_band_1_64" "1_64") $(lte_hex_to_bands "$lte_avalible_band_65_128" "65_128")"
    nsa_nr_avalible_band_1_64=$(_telit_bnd_extract_group "$get_available_band_res" 5)
    nsa_nr_avalible_band_65_128=$(_telit_bnd_extract_group "$get_available_band_res" 6)
    nsa_nr_avalible_band="$(nr_hex_to_bands "$nsa_nr_avalible_band_1_64" "1_64") $(nr_hex_to_bands "$nsa_nr_avalible_band_65_128" "65_128")"
    sa_nr_avalible_band_1_64=$(_telit_bnd_extract_group "$get_available_band_res" 7)
    sa_nr_avalible_band_65_128=$(_telit_bnd_extract_group "$get_available_band_res" 8)
    sa_nr_avalible_band="$(nr_hex_to_bands "$sa_nr_avalible_band_1_64" "1_64") $(nr_hex_to_bands "$sa_nr_avalible_band_65_128" "65_128")"
    for i in $(echo "$lte_avalible_band" | awk -F" " '{for(j=1; j<=NF; j++) print $j}'); do
        json_select "LTE"
        json_select "available_band"
        add_avalible_band_entry  "$i" "$i"
        json_select ..
        json_select ..
    done
    for i in $(echo "$nsa_nr_avalible_band" | awk -F" " '{for(j=1; j<=NF; j++) print $j}'); do
        json_select "NR_NSA"
        json_select "available_band"
        add_avalible_band_entry  "$i" "$i"
        json_select ..
        json_select ..
    done
    for i in $(echo "$sa_nr_avalible_band" | awk -F" " '{for(j=1; j<=NF; j++) print $j}'); do
        json_select "NR"
        json_select "available_band"
        add_avalible_band_entry  "$i" "$i"
        json_select ..
        json_select ..
    done

    lte_band_1_64=$(echo "$get_lockband_config_res" | awk -F "," '{print $3}')
    lte_band_65_128=$(echo "$get_lockband_config_res" | awk -F "," '{print $4}')
    lte_band="$(lte_hex_to_bands "$lte_band_1_64" "1_64") $(lte_hex_to_bands "$lte_band_65_128" "65_128")"
    nsa_nr_band_1_64=$(echo "$get_lockband_config_res" | awk -F "," '{print $5}')
    nsa_nr_band_65_128=$(echo "$get_lockband_config_res" | awk -F "," '{print $6}')
    nsa_nr_band="$(nr_hex_to_bands "$nsa_nr_band_1_64" "1_64") $(nr_hex_to_bands "$nsa_nr_band_65_128" "65_128")"
    sa_nr_band_1_64=$(echo "$get_lockband_config_res" | awk -F "," '{print $7}')
    sa_nr_band_65_128=$(echo "$get_lockband_config_res" | awk -F "," '{print $8}' | sed 's/\r//g' | sed 's/ OK//g')
    sa_nr_band="$(nr_hex_to_bands "$sa_nr_band_1_64" "1_64") $(nr_hex_to_bands "$sa_nr_band_65_128" "65_128")"
    for i in $(echo "$lte_band" | tr -d '\r' | awk -F" " '{for(j=1; j<=NF; j++) print $j}'); do
        if [ -n "$i" ]; then
            json_select "LTE"
            json_select "lock_band"
            json_add_string "" "$i"
            json_select ..
            json_select ..
        fi
    done
    for i in $(echo "$nsa_nr_band" | tr -d '\r' | awk -F" " '{for(j=1; j<=NF; j++) print $j}'); do
        if [ -n "$i" ]; then
            json_select "NR_NSA"
            json_select "lock_band"
            json_add_string "" "$i"
            json_select ..
            json_select ..
        fi
    done
    for i in $(echo "$sa_nr_band" | tr -d '\r' | awk -F" " '{for(j=1; j<=NF; j++) print $j}'); do
        if [ -n "$i" ]; then
            json_select "NR"
            json_select "lock_band"
            json_add_string "" "$i"
            json_select ..
            json_select ..
        fi
    done
    json_close_object
}

_telit_validate_bands() {
    local raw="$1"
    local prefix="$2"
    printf '%s' "$raw" | awk -v pfx="$prefix" '
        { s = s " " $0 }
        END {
            n = split(s, tok, "[,/: \t\r\n]+")
            cnt = 0
            out = ""
            for (i = 1; i <= n; i++) {
                t = tok[i]
                if (t == "") continue
                if (pfx == "B") sub(/^[bB]/, "", t)
                else if (pfx == "N") sub(/^[nN]/, "", t)
                if (t !~ /^[0-9]+$/) exit 1
                v = t + 0
                if (v < 1 || v > 128) exit 1
                cnt++
                if (!seen[v]++) out = (out == "" ? v : out "," v)
            }
            if (cnt == 0) exit 1
            print out
        }
    '
}

set_lockband()
{
    m_debug  "telit set lockband info"
    config=$1
    #{"band_class":"NR","lock_band":"41,78,79"}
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
    local valid_lock_band=""
    case "$band_class" in
        "LTE")
            orig=$(cmd_bnd_query "$at_port")
            orig_line=$(printf '%s\n' "$orig" | tr -d '\r' | grep '#BND:' | head -n1 | sed 's/[[:space:]]*OK[[:space:]]*$//')
            orig_nf=$(printf '%s' "$orig_line" | awk -F',' '{ print NF }')
            nr_tail=""
            if [ -z "$orig_line" ] || ! printf '%s' "$orig_nf" | grep -Eq '^(4|6|8)$'; then
                res="ERROR: unable to read current Telit band configuration"
            else
                orig_f3=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $3}')")
                orig_f4=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $4}')")
                orig_ok=1
                [ -z "$orig_f3" ] || [ -z "$orig_f4" ] && orig_ok=0
                if [ "$orig_nf" = "6" ]; then
                    orig_f5=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $5}')")
                    orig_f6=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $6}')")
                    if [ -z "$orig_f5" ] || [ -z "$orig_f6" ]; then
                        orig_ok=0
                    else
                        nr_tail=",$orig_f5,$orig_f6"
                    fi
                elif [ "$orig_nf" = "8" ]; then
                    orig_f5=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $5}')")
                    orig_f6=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $6}')")
                    orig_f7=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $7}')")
                    orig_f8=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $8}')")
                    if [ -z "$orig_f5" ] || [ -z "$orig_f6" ] || [ -z "$orig_f7" ] || [ -z "$orig_f8" ]; then
                        orig_ok=0
                    else
                        nr_tail=",$orig_f5,$orig_f6,$orig_f7,$orig_f8"
                    fi
                fi
                if [ "$orig_ok" -ne 1 ]; then
                    res="ERROR: unable to read current Telit band configuration"
                elif [ -z "$lock_band" ]; then
                    avail=$(cmd_bnd_list_query "$at_port" | tr -d '\r' | grep '#BND:' | head -n1)
                    lte_hex_1_64=$(_telit_bnd_range_union_hex "$(_telit_bnd_extract_group "$avail" 3)")
                    lte_hex_65_128=$(_telit_bnd_range_union_hex "$(_telit_bnd_extract_group "$avail" 4)")
                    if [ -z "$lte_hex_1_64" ] || [ -z "$lte_hex_65_128" ]; then
                        res="ERROR: unable to determine available bands for unlock"
                    else
                        res=$(cmd_bnd_set "$at_port" "$lte_hex_1_64,$lte_hex_65_128$nr_tail")
                    fi
                else
                    if ! valid_lock_band=$(_telit_validate_bands "$lock_band" "B"); then
                        res="ERROR: invalid bands specified for $band_class"
                    else
                        lte_hex=$(lte_bands_to_hex "$valid_lock_band")
                        if [ "$lte_hex" = "0,0" ]; then
                            res="ERROR: no valid bands specified for $band_class"
                        else
                            lte_hex_1_64=$(printf '%s' "$lte_hex" | cut -d',' -f1)
                            lte_hex_65_128=$(printf '%s' "$lte_hex" | cut -d',' -f2)
                            res=$(cmd_bnd_set "$at_port" "$lte_hex_1_64,$lte_hex_65_128$nr_tail")
                        fi
                    fi
                fi
            fi
            ;;
        "NR_NSA")
            orig=$(cmd_bnd_query "$at_port")
            orig_line=$(printf '%s\n' "$orig" | tr -d '\r' | grep '#BND:' | head -n1 | sed 's/[[:space:]]*OK[[:space:]]*$//')
            orig_lte=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $3}')")
            orig_lte_ext=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $4}')")
            orig_sa_nr_1_64=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $7}')")
            orig_sa_nr_65_128=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $8}')")
            if [ -z "$orig_lte" ] || [ -z "$orig_lte_ext" ] || [ -z "$orig_sa_nr_1_64" ] || [ -z "$orig_sa_nr_65_128" ]; then
                res="ERROR: unable to read current Telit band configuration"
            elif [ -z "$lock_band" ]; then
                avail=$(cmd_bnd_list_query "$at_port" | tr -d '\r' | grep '#BND:' | head -n1)
                nsa_nr_1_64=$(_telit_bnd_range_union_hex "$(_telit_bnd_extract_group "$avail" 5)")
                nsa_nr_65_128=$(_telit_bnd_range_union_hex "$(_telit_bnd_extract_group "$avail" 6)")
                if [ -z "$nsa_nr_1_64" ] || [ -z "$nsa_nr_65_128" ]; then
                    res="ERROR: unable to determine available bands for unlock"
                else
                    res=$(cmd_bnd_set "$at_port" "$orig_lte,$orig_lte_ext,$nsa_nr_1_64,$nsa_nr_65_128,$orig_sa_nr_1_64,$orig_sa_nr_65_128")
                fi
            else
                if ! valid_lock_band=$(_telit_validate_bands "$lock_band" "N"); then
                    res="ERROR: invalid bands specified for $band_class"
                else
                    nr_hex=$(nr_bands_to_hex "$valid_lock_band")
                    if [ "$nr_hex" = "0,0" ]; then
                        res="ERROR: no valid bands specified for $band_class"
                    else
                        nsa_nr_1_64=$(printf '%s' "$nr_hex" | cut -d',' -f1)
                        nsa_nr_65_128=$(printf '%s' "$nr_hex" | cut -d',' -f2)
                        res=$(cmd_bnd_set "$at_port" "$orig_lte,$orig_lte_ext,$nsa_nr_1_64,$nsa_nr_65_128,$orig_sa_nr_1_64,$orig_sa_nr_65_128")
                    fi
                fi
            fi
            ;;
        "NR")
            orig=$(cmd_bnd_query "$at_port")
            orig_line=$(printf '%s\n' "$orig" | tr -d '\r' | grep '#BND:' | head -n1 | sed 's/[[:space:]]*OK[[:space:]]*$//')
            orig_lte=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $3}')")
            orig_lte_ext=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $4}')")
            orig_nsa_nr_1_64=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $5}')")
            orig_nsa_nr_65_128=$(_telit_clean_hex "$(printf '%s' "$orig_line" | awk -F "," '{print $6}')")
            if [ -z "$orig_lte" ] || [ -z "$orig_lte_ext" ] || [ -z "$orig_nsa_nr_1_64" ] || [ -z "$orig_nsa_nr_65_128" ]; then
                res="ERROR: unable to read current Telit band configuration"
            elif [ -z "$lock_band" ]; then
                avail=$(cmd_bnd_list_query "$at_port" | tr -d '\r' | grep '#BND:' | head -n1)
                nr_1_64=$(_telit_bnd_range_union_hex "$(_telit_bnd_extract_group "$avail" 7)")
                nr_65_128=$(_telit_bnd_range_union_hex "$(_telit_bnd_extract_group "$avail" 8)")
                if [ -z "$nr_1_64" ] || [ -z "$nr_65_128" ]; then
                    res="ERROR: unable to determine available bands for unlock"
                else
                    res=$(cmd_bnd_set "$at_port" "$orig_lte,$orig_lte_ext,$orig_nsa_nr_1_64,$orig_nsa_nr_65_128,$nr_1_64,$nr_65_128")
                fi
            else
                if ! valid_lock_band=$(_telit_validate_bands "$lock_band" "N"); then
                    res="ERROR: invalid bands specified for $band_class"
                else
                    nr_hex=$(nr_bands_to_hex "$valid_lock_band")
                    if [ "$nr_hex" = "0,0" ]; then
                        res="ERROR: no valid bands specified for $band_class"
                    else
                        nr_1_64=$(printf '%s' "$nr_hex" | cut -d',' -f1)
                        nr_65_128=$(printf '%s' "$nr_hex" | cut -d',' -f2)
                        res=$(cmd_bnd_set "$at_port" "$orig_lte,$orig_lte_ext,$orig_nsa_nr_1_64,$orig_nsa_nr_65_128,$nr_1_64,$nr_65_128")
                    fi
                fi
            fi
            ;;
        *)
            res="ERROR: unsupported band class $band_class"
            ;;
    esac
    qmodem_select_result
    if qmodem_at_ok "$res"; then
        json_add_boolean "success" 1
    else
        json_add_boolean "success" 0
    fi
    json_add_string "set_lockband" "$res"
    json_add_string "config" "$config"
    json_add_string "band_class" "$band_class"
    json_add_string "lock_band" "$lock_band"
    json_close_object
}

calc_average() {
    local values="$1"
    local sum=0
    local count=0
    
    for val in $values; do
        if [ -n "$val" ] && [ "$val" != "NA" ]; then
            sum=$(echo "$sum + $val" | bc -l)
            count=$((count + 1))
        fi
    done
    
    if [ $count -gt 0 ]; then
        printf "%.1f" $(echo "$sum / $count" | bc -l)
    else
        echo "NA"
    fi
}

convert_band_number() {
    local band_num=$1
    case "$band_num" in
        120) echo "B1" ;;
        121) echo "B2" ;;
        122) echo "B3" ;;
        123) echo "B4" ;;
        124) echo "B5" ;;
        125) echo "B6" ;;
        126) echo "B7" ;;
        127) echo "B8" ;;
        128) echo "B9" ;;
        129) echo "B10" ;;
        130) echo "B11" ;;
        131) echo "B12" ;;
        132) echo "B13" ;;
        133) echo "B14" ;;
        134) echo "B17" ;;
        135) echo "B33" ;;
        136) echo "B34" ;;
        137) echo "B35" ;;
        138) echo "B36" ;;
        139) echo "B37" ;;
        140) echo "B38" ;;
        141) echo "B39" ;;
        142) echo "B40" ;;
        143) echo "B18" ;;
        144) echo "B19" ;;
        145) echo "B20" ;;
        146) echo "B21" ;;
        147) echo "B24" ;;
        148) echo "B25" ;;
        149) echo "B41" ;;
        150) echo "B42" ;;
        151) echo "B43" ;;
        152) echo "B23" ;;
        153) echo "B26" ;;
        154) echo "B32" ;;
        155) echo "B125" ;;
        156) echo "B126" ;;
        157) echo "B127" ;;
        158) echo "B28" ;;
        159) echo "B29" ;;
        160) echo "B30" ;;
        161) echo "B66" ;;
        162) echo "B250" ;;
        163) echo "B46" ;;
        166) echo "B71" ;;
        167) echo "B47" ;;
        168) echo "B48" ;;
        250) echo "N1" ;;
        251) echo "N2" ;;
        252) echo "N3" ;;
        253) echo "N5" ;;
        254) echo "N7" ;;
        255) echo "N8" ;;
        256) echo "N20" ;;
        257) echo "N28" ;;
        258) echo "N38" ;;
        259) echo "N41" ;;
        260) echo "N50" ;;
        261) echo "N51" ;;
        262) echo "N66" ;;
        263) echo "N70" ;;
        264) echo "N71" ;;
        265) echo "N74" ;;
        266) echo "N75" ;;
        267) echo "N76" ;;
        268) echo "N77" ;;
        269) echo "N78" ;;
        270) echo "N79" ;;
        271) echo "N80" ;;
        272) echo "N81" ;;
        273) echo "N82" ;;
        274) echo "N83" ;;
        275) echo "N84" ;;
        276) echo "N85" ;;
        277) echo "N257" ;;
        278) echo "N258" ;;
        279) echo "N259" ;;
        280) echo "N260" ;;
        281) echo "N261" ;;
        282) echo "N12" ;;
        283) echo "N25" ;;
        284) echo "N34" ;;
        285) echo "N39" ;;
        286) echo "N40" ;;
        287) echo "N65" ;;
        288) echo "N86" ;;
        289) echo "N48" ;;
        290) echo "N14" ;;
        291) echo "N13" ;;
        292) echo "N18" ;;
        293) echo "N26" ;;
        294) echo "N30" ;;
        295) echo "N29" ;;
        296) echo "N53" ;;
        *) echo "$band_num" ;;
    esac
}

cell_info()
{
    m_debug  "Telit cell info"

    ca_response=$(cmd_cainfoext_query "$at_port")

    info_line=$(echo "$ca_response" | grep -o "#CAINFOEXT: [^$]*" | head -1)
    ca_count=$(echo "$info_line" | awk -F',' '{print $1}' | awk -F': ' '{print $2}')
    network_type_raw=$(echo "$info_line" | awk -F',' '{print $2}')
    network_mode=$(echo "$network_type_raw" | tr -d ' ')

    [ "$ca_count" -gt 1 ] && network_mode="$network_mode with $ca_count CA"
    pcc_line=$(echo "$ca_response" | grep "PCC-")
    band_number=$(echo "$pcc_line" | grep -o "BandClass: [^,]*" | awk -F': ' '{print $2}')
    band=$(convert_band_number "$band_number")
    bw=$(echo "$pcc_line" | grep -o "BW: [^,]*" | awk -F': ' '{print $2}')
    if [ -z "$bw" ]; then
        dl_bw_raw=$(echo "$pcc_line" | grep -o "DL_BW: [^,]*" | awk -F': ' '{print $2}')
        case "$dl_bw_raw" in
            "0") bw="1.4 MHz" ;;
            "1") bw="3 MHz" ;;
            "2") bw="5 MHz" ;;
            "3") bw="10 MHz" ;;
            "4") bw="15 MHz" ;;
            "5") bw="20 MHz" ;;
            *) bw="$dl_bw_raw" ;;
        esac
    fi
    arfcn=$(echo "$pcc_line" | grep -o "CH: [^,]*" | awk -F': ' '{print $2}')
    [ -z "$arfcn" ] && arfcn=$(echo "$pcc_line" | grep -o "RX_CH: [^,]*" | awk -F': ' '{print $2}')
    pci=$(echo "$pcc_line" | grep -o "PCI: [^,]*" | awk -F': ' '{print $2}')
    rsrp=$(echo "$pcc_line" | grep -o "RSRP: [^,]*" | awk -F': ' '{print $2}')
    rsrq=$(echo "$pcc_line" | grep -o "RSRQ: [^,]*" | awk -F': ' '{print $2}')
    rssi=$(echo "$pcc_line" | grep -o "RSSI: [^,]*" | awk -F': ' '{print $2}')
    sinr_raw=$(echo "$pcc_line" | grep -o "SINR: [^,]*" | awk -F': ' '{print $2}')
    sinr=$(printf "%.1f" $(echo "-20 + ($sinr_raw * 0.2)" | bc -l))
    tac=$(echo "$pcc_line" | grep -o "TAC: [^,]*" | awk -F': ' '{print $2}')
    tx_power=$(echo "$pcc_line" | grep -o "TX_PWR: [^,]*" | awk -F': ' '{print $2}')
    [ -n "$tx_power" ] && tx_power=$(printf "%.1f" $(echo "$tx_power / 10" | bc -l))
    [ -z "$tx_power" ] && tx_power="0"
    ul_mod=$(echo "$pcc_line" | grep -o "UL_MOD: [^,]*" | awk -F': ' '{print $2}')
    dl_mod=$(echo "$pcc_line" | grep -o "DL_MOD: [^,]*" | awk -F': ' '{print $2}' | sed 's/[^0-9]//g')
    case "$ul_mod" in
        "0") ul_mod="BPSK" ;;
        "1") ul_mod="QPSK" ;;
        "2") ul_mod="16QAM" ;;
        "3") ul_mod="64QAM" ;;
        "4") ul_mod="256QAM" ;;
        *) ul_mod="$ul_mod" ;;
    esac

    case "$dl_mod" in
        "0") dl_mod="BPSK" ;;
        "1") dl_mod="QPSK" ;;
        "2") dl_mod="16QAM" ;;
        "3") dl_mod="64QAM" ;;
        "4") dl_mod="256QAM" ;;
        *) dl_mod="$dl_mod" ;;
    esac

    if [ "$ca_count" -gt 1 ]; then
        scc_band=""
        scc_bw=""
        scc_arfcn=""
        scc_pci=""
        scc_rsrp=""
        scc_rssi=""
        scc_rsrq=""
        scc_sinr=""
        for i in $(seq 0 $((ca_count-2))); do
            scc_line=$(echo "$ca_response" | grep -A 1 "SCC$i-" | tr '\r\n' ' ')
            if [ -n "$scc_line" ]; then
                scc_band_number=$(echo "$scc_line" | grep -o "BandClass: [^,]*" | awk -F': ' '{print $2}')
                scc_band_new=$(convert_band_number "$scc_band_number")
                if [ -z "$scc_band" ]; then
                    scc_band="$scc_band_new"
                else
                    scc_band="$scc_band / $scc_band_new"
                fi
                scc_bw_new=$(echo "$scc_line" | grep -o "BW: [^,]*" | awk -F': ' '{print $2}')
                if [ -z "$scc_bw_new" ]; then
                    scc_dl_bw=$(echo "$scc_line" | grep -o "DL_BW: [^,]*" | awk -F': ' '{print $2}')
                    case "$scc_dl_bw" in
                        "0") scc_bw_new="1.4 MHz" ;;
                        "1") scc_bw_new="3 MHz" ;;
                        "2") scc_bw_new="5 MHz" ;;
                        "3") scc_bw_new="10 MHz" ;;
                        "4") scc_bw_new="15 MHz" ;;
                        "5") scc_bw_new="20 MHz" ;;
                        *) scc_bw_new="$scc_dl_bw" ;;
                    esac
                fi
                if [ -z "$scc_bw" ]; then
                    scc_bw="$scc_bw_new"
                else
                    scc_bw="$scc_bw / $scc_bw_new"
                fi
                scc_arfcn_new=$(echo "$scc_line" | grep -o "CH: [^,]*" | awk -F': ' '{print $2}')
                [ -z "$scc_arfcn_new" ] && scc_arfcn_new=$(echo "$scc_line" | grep -o "RX_CH: [^,]*" | awk -F': ' '{print $2}')
                if [ -z "$scc_arfcn" ]; then
                    scc_arfcn="$scc_arfcn_new"
                else
                    scc_arfcn="$scc_arfcn / $scc_arfcn_new"
                fi
                scc_pci_new=$(echo "$scc_line" | grep -o "PCI: [^,]*" | awk -F': ' '{print $2}')
                if [ -z "$scc_pci" ]; then
                    scc_pci="$scc_pci_new"
                else
                    scc_pci="$scc_pci / $scc_pci_new"
                fi
                scc_rsrp_new=$(echo "$scc_line" | grep -o "RSRP: [^,]*" | awk -F': ' '{print $2}')
                scc_rsrp="$scc_rsrp $scc_rsrp_new"
                scc_rssi_new=$(echo "$scc_line" | grep -o "RSSI: [^,]*" | awk -F': ' '{print $2}')
                scc_rssi="$scc_rssi $scc_rssi_new"
                scc_rsrq_new=$(echo "$scc_line" | grep -o "RSRQ: [^,]*" | awk -F': ' '{print $2}')
                scc_rsrq="$scc_rsrq $scc_rsrq_new"
                scc_sinr_raw=$(echo "$scc_line" | grep -o "SINR: [^,]*" | awk -F': ' '{print $2}')
                scc_sinr_new=$(printf "%.1f" $(echo "-20 + ($scc_sinr_raw * 0.2)" | bc -l))
                scc_sinr="$scc_sinr $scc_sinr_new"
            fi
        done
        arfcn="$arfcn / $scc_arfcn"
        band="$band / $scc_band"
        bw="$bw / $scc_bw"
        pci="$pci / $scc_pci"
        # rsrp=$(calc_average "$rsrp $scc_rsrp")
        # rssi=$(calc_average "$rssi $scc_rssi")
        # rsrq=$(calc_average "$rsrq $scc_rsrq")
        # sinr=$(calc_average "$sinr $scc_sinr")
    fi

    class="Cell Information"
    add_plain_info_entry "network_mode" "$network_mode" "Network Mode"
    add_plain_info_entry "Band" "$band" "Band"
    add_plain_info_entry "Bandwidth" "$bw" "Bandwidth"
    add_plain_info_entry "ARFCN" "$arfcn" "Absolute Radio-Frequency Channel Number"
    add_plain_info_entry "Physical Cell ID" "$pci" "Physical Cell ID"
    add_plain_info_entry "TAC" "$tac" "Tracking Area Code"
    add_plain_info_entry "DL/UL MOD" "$dl_mod / $ul_mod" "DL/UL MOD"
    add_plain_info_entry "TX Power" "$tx_power" "TX Power"
    add_bar_info_entry "RSRP" "$rsrp" "Reference Signal Received Power" -140 -44 dBm
    add_bar_info_entry "RSRQ" "$rsrq" "Reference Signal Received Quality" -19.5 -3 dB
    add_bar_info_entry "RSSI" "$rssi" "Received Signal Strength Indicator" -120 -20 dBm
    add_bar_info_entry "SINR" "$sinr" "Signal to Interference plus Noise Ratio" 0 30 dB
}
