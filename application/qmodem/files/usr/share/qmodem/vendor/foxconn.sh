#!/bin/sh
# Copyright (C) 2025 x-shark
_Vendor="foxconn"
_Author="x-shark"
_Maintainer="x-shark <unknown>"
source "${QMODEM_HOME:-/usr/share/qmodem}/generic.sh"
source "${QMODEM_HOME:-/usr/share/qmodem}/cmds/foxconn.sh"
debug_subject="foxconn_ctrl"

name=$(uci -q get qmodem.$config_section.name)
case "$name" in
    "t99w640")
        at_pre="AT+"
    ;;
    "t99w368")
        at_pre="AT+"
    ;;
    *)
        at_pre="AT^"
    ;;
esac

get_imei(){
    imei=$(cmd_ati "$at_port" | awk -F': ' '/^IMEI:/ {print $2}' | xargs)
    json_add_string imei $imei
}

set_imei(){
    imei=$1
    case "$imei" in
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
        *)
            qmodem_select_result
            json_add_string "status" "error"
            json_add_string "error" "invalid IMEI: must be 15 digits"
            json_add_string "set_imei" "ERROR: invalid IMEI"
            json_close_object
            return 1
            ;;
    esac
    # 添加 80A 前缀
    extended="80A${imei}"
    swapped=""
    len=${#extended}
    i=0
    while [ $i -lt $len ]; do
        pair=$(echo "$extended" | cut -c$((i+1))-$((i+2)))
        if [ ${#pair} -eq 2 ]; then
            swapped="${swapped}$(printf '%s' "$pair" | cut -c2)$(printf '%s' "$pair" | cut -c1)"
        elif [ ${#pair} -eq 1 ]; then
            swapped="${swapped}$(printf '%s' "$pair" | cut -c1)"
        fi
        i=$((i+2))
    done

    # 两位分组加逗号，并转小写
    formatted=$(echo "$swapped" | sed 's/../&,/g' | sed 's/,$//' | tr 'A-Z' 'a-z')

    cmd_nv_550_clear "$at_port" "$at_pre" >/dev/null 2>&1
    res=$(cmd_nv_550_set "$at_port" "$at_pre" "$formatted")
    qmodem_select_result
    json_add_string "set_imei" "$res"
    json_close_object
    get_imei
}

get_mode(){
    local mode_num
    local mode
    cfg=$(cmd_pciemode_query "$at_port" "$at_pre")
    config_type=`echo -e "$cfg" | grep -o '[0-9]'`
    if [ "$config_type" = "1" ]; then
        mode_num="0"
    json_add_int disable_mode_btn 1

    else
          ucfg=$(cmd_usbswitch_query "$at_port" "$at_pre")
          config_type=$(echo "$ucfg" | grep USBSWITCH: |cut -d':' -f2|xargs)
          if [ "$config_type" = "9025" ]; then
             mode_num="1"
          elif [ "$config_type" = "90D5" ]; then
             mode_num="0"
        fi
    fi
    case "$platform" in
        "qualcomm")
            case "$mode_num" in
                "0") mode="mbim" ;;
                "1") mode="rmnet" ;;
                *) mode="${mode_num}" ;;
            esac
        ;;
        *)
            mode="${mode_num}"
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
    local mode=$1
    case "$platform" in
        "qualcomm")
            case "$mode" in
                "mbim") mode_num="90d5" ;;
                "rmnet") mode_num="9025" ;;
                *) mode_num="90d5" ;;
            esac
        ;;
        *)
            mode_num="90d5"
        ;;
    esac
    #设置模组
    res=$(cmd_usbswitch_set "$at_port" "$at_pre" "$mode_num")
    qmodem_select_result
    json_add_string "set_mode" "$res"
    json_close_object
}

get_network_prefer(){
    res=$(cmd_slmode_query "$at_port" "$at_pre"| grep -o '[0-9]\+' | tr -d '\n' | tr -d ' ')
# (RAT index): 
# 0 Automatically 
# 1 WCDMA Only
# 2 LTE Only 
# 3 WCDMA And LTE 
# 4 NR5G Only 
# 5 WCDMA And NR5G 
# 6 LTE And NR5G 
# 7 WCDMA And LTE And NR5G
    local network_prefer_3g="0"
    local network_prefer_4g="0"
    local network_prefer_5g="0"
   case $res in
        "10")
            network_prefer_3g="1"
            network_prefer_4g="1"
            network_prefer_5g="1"
            ;;
        "11")
            network_prefer_3g="1"
            ;;
        "12")
            network_prefer_4g="1"
            ;;
        "13")
            network_prefer_3g="1"
            network_prefer_4g="1"
            ;;
        "14")
            network_prefer_5g="1"
            ;;
        "15")
            network_prefer_3g="1"
            network_prefer_5g="1"
            ;;
        "16")
            network_prefer_4g="1"
            network_prefer_5g="1"
            ;;
        "17")
            network_prefer_3g="1"
            network_prefer_4g="1"
            network_prefer_5g="1"
            ;;
        *)
            network_prefer_3g="0"
            network_prefer_4g="0"
            network_prefer_5g="0"
            ;;
    esac
    json_add_object network_prefer
    json_add_string 3G $network_prefer_3g
    json_add_string 4G $network_prefer_4g
    json_add_string 5G $network_prefer_5g
    json_close_object
}

set_network_prefer(){
    local network_prefer_3g=$(echo $1 |jq -r 'contains(["3G"])')
    local network_prefer_4g=$(echo $1 |jq -r 'contains(["4G"])')
    local network_prefer_5g=$(echo $1 |jq -r 'contains(["5G"])')
    count=$(echo $1 | jq -r 'length')
    case "$count" in
        "1")
            if [ "$network_prefer_3g" = "true" ]; then
                code="11"
            elif [ "$network_prefer_4g" = "true" ]; then
                code="12"
            elif [ "$network_prefer_5g" = "true" ]; then
                code="14"
            fi
            ;;
        "2")
            if [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_4g" = "true" ]; then
                code="13"
            elif [ "$network_prefer_4g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                code="16"
            elif [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                code="15"
            fi
            ;;
        "3")
            code="17"
            ;;
        *)
            code="10"
            ;;
    esac
    res=$(cmd_slmode_set "$at_port" "$at_pre" "$(echo "$code" | awk '{print substr($0,1,1) "," substr($0,2,1)}')")
    qmodem_select_result
    json_add_string "code" "$code"
    json_add_string "set_network_prefer" "$res"
    json_close_object
}



get_lockband(){
    json_add_object "lockband"
    case $platform in
        "qualcomm")
            get_lockband_nr
            ;;
    esac
    json_close_object
}

sim_info()
{
    class="SIM Information"

    #IMEI（国际移动设备识别码）
    imei=$(cmd_ati "$at_port" | awk -F': ' '/^IMEI:/ {print $2}' | xargs)
    
    sim_slot=$(cmd_switch_slot_query "$at_port" "$at_pre" | grep ENABLE|grep -o 'SIM[0-9]*')

    #SIM Status（SIM状态）
    sim_status=$(cmd_cpin_query "$at_port" | tr -d '\r' | grep "+CPIN:" | head -n 1 | sed 's/.*+CPIN:[[:space:]]*//; s/[[:space:]]*$//' | tr 'A-Z' 'a-z')
    [ -z "$sim_status" ] && sim_status="miss"

    if [ "$sim_status" != "ready" ]; then
        add_plain_info_entry "SIM Status" "$sim_status" "SIM Status"
        [ -n "$sim_slot" ] && add_plain_info_entry "SIM Slot" "$sim_slot" "SIM Slot"
        [ -n "$imei" ] && add_plain_info_entry "IMEI" "$imei" "International Mobile Equipment Identity"
        return
    fi
    
    # Only T99W368 returns unreadable text operator names; force numeric COPS
    # format just for that model so existing Foxconn models keep their current
    # behaviour.
    case "$name" in
        "t99w368")
            cmd_cops_numeric "$at_port" > /dev/null 2>&1
            ;;
    esac
    isp=$(cmd_cops_query "$at_port" | sed -n '2p' | awk -F'"' '{print $2}')

    sim_number=$(cmd_cnum "$at_port" | qmodem_parse_cnum)

    #IMSI（国际移动用户识别码）
    imsi=$(cmd_cimi "$at_port" | sed -n '2p' | sed 's/\r//g')

    #ICCID（集成电路卡识别码）
    iccid=$(cmd_iccid "$at_port" | sed -n '2p' | sed 's/\r//g'|sed 's/[^0-9]*//g')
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

base_info(){
        #Name（名称）
    baseinfos=$(cmd_ati "$at_port")
    name=$(echo "$baseinfos"| awk -F': ' '/^Manufacturer:/ {print $2}' |xargs)
    #Manufacturer（制造商）
    manufacturer=$(echo "$baseinfos"|awk -F': ' '/^Manufacturer:/ {print $2}' |xargs)
    #Revision（固件版本）
    revision=$(echo "$baseinfos"|awk -F': ' '/^Revision:/ {print $2}' | xargs)
    class="Base Information"
    add_plain_info_entry "manufacturer" "$manufacturer" "Manufacturer"
    add_plain_info_entry "revision" "$revision" "Revision"
    add_plain_info_entry "at_port" "$at_port" "AT Port"
    get_connect_status
    _get_temperature
    _get_voltage
}

network_info() {
    class="Network Information"
    [ -z "$network_type" ] && {
        local rat_num=$(cmd_cops_query "$at_port" | grep "+COPS:" | awk -F',' '{print $4}' | sed 's/\r//g')
        network_type=$(get_rat ${rat_num})
    }
    #at_command='AT+debug?'
    #response=$(at $at_port $at_command)
    #lte_sinr=$(echo "$response"|awk -F'lte_snr:' '{print $2}'|awk '{print $1}|xargs)
    add_plain_info_entry "Network Type" "$network_type" "Network Type"
    qmodem_append_pdp_apn_info
}

vendor_get_disabled_features(){
    json_add_string "" "NeighborCell"
}

get_lockband_nr()
{
    m_debug  "Quectel sdx55 get lockband info"
    get_lockbans=$(cmd_band_pref_query "$at_port" "$at_pre")

    # WCDMA
    wcdma_enable=$(echo "$get_lockbans" | grep "WCDMA,Enable Bands" | cut -d':' -f2 | tr -d ' ' | tr ',' ' ')
    wcdma_disable=$(echo "$get_lockbans" | grep "WCDMA,Disable Bands" | cut -d':' -f2 | tr -d ' ' | tr ',' ' ')
    wcdma_enable=$(echo "$wcdma_enable" | tr ' ' '\n' | grep -v '^$')
    wcdma_disable=$(echo "$wcdma_disable" | tr ' ' '\n' | grep -v '^$')
    wcdma_all=$(echo "$wcdma_enable $wcdma_disable" | tr ' ' '\n' | grep -v '^$' | sort -n | uniq)

    # LTE
    lte_enable=$(echo "$get_lockbans" | grep "LTE,Enable Bands" | cut -d':' -f2 | tr -d ' ' | tr ',' ' ')
    lte_disable=$(echo "$get_lockbans" | grep "LTE,Disable Bands" | cut -d':' -f2 | tr -d ' ' | tr ',' ' ')
    lte_enable=$(echo "$lte_enable" | tr ' ' '\n' | grep -v '^$')
    lte_disable=$(echo "$lte_disable" | tr ' ' '\n' | grep -v '^$')
    lte_all=$(echo "$lte_enable $lte_disable" | tr ' ' '\n' | grep -v '^$' | sort -n | uniq)

    # NR5G_NSA
    nr_nsa_enable=$(echo "$get_lockbans" | grep "NR5G_NSA,Enable Bands" | cut -d':' -f2 | tr -d ' ' | tr ',' ' ')
    nr_nsa_disable=$(echo "$get_lockbans" | grep "NR5G_NSA,Disable Bands" | cut -d':' -f2 | tr -d ' ' | tr ',' ' ')
    nr_nsa_enable=$(echo "$nr_nsa_enable" | tr ' ' '\n' | grep -v '^$')
    nr_nsa_disable=$(echo "$nr_nsa_disable" | tr ' ' '\n' | grep -v '^$')
    nr_nsa_all=$(echo "$nr_nsa_enable $nr_nsa_disable" | tr ' ' '\n' | grep -v '^$' | sort -n | uniq)

    # NR5G_SA
    nr_sa_enable=$(echo "$get_lockbans" | grep "NR5G_SA,Enable Bands" | cut -d':' -f2 | tr -d ' ' | tr ',' ' ')
    nr_sa_disable=$(echo "$get_lockbans" | grep "NR5G_SA,Disable Bands" | cut -d':' -f2 | tr -d ' ' | tr ',' ' ')
    nr_sa_enable=$(echo "$nr_sa_enable" | tr ' ' '\n' | grep -v '^$')
    nr_sa_disable=$(echo "$nr_sa_disable" | tr ' ' '\n' | grep -v '^$')
    nr_sa_all=$(echo "$nr_sa_enable $nr_sa_disable" | tr ' ' '\n' | grep -v '^$' | sort -n | uniq)

    # UMTS
    json_add_object "UMTS"
    json_add_array "available_band"
    for i in $wcdma_all; do
        echo "$i" | grep -Eq '^[0-9]+$' && add_avalible_band_entry "$i" "UMTS_$i"
    done
    json_close_array
    json_add_array "lock_band"
    for i in $wcdma_enable; do
        echo "$i" | grep -Eq '^[0-9]+$' && json_add_string "" "$i"
    done
    json_close_array
    json_close_object

    # LTE
    json_add_object "LTE"
    json_add_array "available_band"
    for i in $lte_all; do
        echo "$i" | grep -Eq '^[0-9]+$' && add_avalible_band_entry "$i" "LTE_B$i"
    done
    json_close_array
    json_add_array "lock_band"
    for i in $lte_enable; do
        echo "$i" | grep -Eq '^[0-9]+$' && json_add_string "" "$i"
    done
    json_close_array
    json_close_object

    # NR_NSA
    json_add_object "NR_NSA"
    json_add_array "available_band"
    for i in $nr_nsa_all; do
        echo "$i" | grep -Eq '^[0-9]+$' && add_avalible_band_entry "$i" "NR_NSA_N$i"
    done
    json_close_array
    json_add_array "lock_band"
    for i in $nr_nsa_enable; do
        echo "$i" | grep -Eq '^[0-9]+$' && json_add_string "" "$i"
    done
    json_close_array
    json_close_object

    # NR_SA
    json_add_object "NR_SA"
    json_add_array "available_band"
    for i in $nr_sa_all; do
        echo "$i" | grep -Eq '^[0-9]+$' && add_avalible_band_entry "$i" "NR_SA_N$i"
    done
    json_close_array
    json_add_array "lock_band"
    for i in $nr_sa_enable; do
        echo "$i" | grep -Eq '^[0-9]+$' && json_add_string "" "$i"
    done
    json_close_array
    json_close_object
}

set_lockband_nr(){
    local target_rat="" eff_bands="$lock_band" qres en dis
    case "$band_class" in
        "UMTS") target_rat="WCDMA" ;;
        "LTE") target_rat="LTE" ;;
        "NR"|"NR_SA"|"NR_NSA") target_rat="NR5G" ;;
        *)
            res="ERROR: unsupported band class $band_class"
            return
            ;;
    esac
    if [ -z "$eff_bands" ]; then
        qres=$(cmd_band_pref_query "$at_port" "$at_pre")
        if [ "$target_rat" = "NR5G" ]; then
            en=$(printf '%s\n' "$qres" | grep -E "NR5G_(NSA|SA),Enable Bands" | cut -d':' -f2 | tr -d ' \r' | tr ',' '\n')
            dis=$(printf '%s\n' "$qres" | grep -E "NR5G_(NSA|SA),Disable Bands" | cut -d':' -f2 | tr -d ' \r' | tr ',' '\n')
        else
            en=$(printf '%s\n' "$qres" | grep "${target_rat},Enable Bands" | cut -d':' -f2 | tr -d ' \r' | tr ',' '\n')
            dis=$(printf '%s\n' "$qres" | grep "${target_rat},Disable Bands" | cut -d':' -f2 | tr -d ' \r' | tr ',' '\n')
        fi
        eff_bands=$(printf '%s\n%s\n' "$en" "$dis" | grep -E '^[0-9]+$' | sort -n | uniq | tr '\n' ',')
        eff_bands="${eff_bands%,}"
        if [ -z "$eff_bands" ]; then
            res="ERROR: unable to determine available bands for unlock"
            return
        fi
    else
        local max_b=128
        [ "$target_rat" = "NR5G" ] && max_b=512
        if ! eff_bands=$(printf '%s' "$eff_bands" | awk -v mx="$max_b" '
            { s = s " " $0 }
            END {
                n = split(s, tok, "[,/: \t\r\n]+")
                cnt = 0; out = ""
                for (i = 1; i <= n; i++) {
                    if (tok[i] == "") continue
                    if (tok[i] !~ /^[0-9]+$/) exit 1
                    v = tok[i] + 0
                    if (v < 1 || v > mx) exit 1
                    cnt++
                    if (!seen[v]++) out = (out == "" ? v : out "," v)
                }
                if (cnt == 0) exit 1
                print out
            }
        '); then
            res="ERROR: invalid bands specified for $band_class"
            return
        fi
    fi
    res=$(cmd_band_pref_lock "$at_port" "$at_pre" "$target_rat" "$eff_bands")
}

set_lockband()
{
    m_debug  "foxconn set lockband info"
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
    case "$platform" in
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
    json_add_string "set_lockband" "$res"
    json_add_string "config" "$config"
    json_add_string "band_class" "$band_class"
    json_add_string "lock_band" "$lock_band"
    json_close_object
}

_get_voltage(){
    voltage=$(cmd_pcvolt_query "$at_port" | grep -o 'Power supply voltage: [0-9]* mV'|grep -o '[0-9]*' )
    [ -n "$voltage" ] && {
        add_plain_info_entry "voltage" "$voltage mV" "Voltage" 
    }
}

_get_temperature(){
    temperature=$(cmd_temp_query "$at_port" "$at_pre" | sed -n 's/.*TSENS: \([0-9]*\)C.*/\1/p' )
    [ -n "$temperature" ] && {
        add_plain_info_entry "temperature" "$temperature C" "Temperature" 
    }
}

_add_avalible_band(){
    add_avalible_band_entry $1 $1
}

_add_lock_band(){
    json_add_string "" $1
}

_foxconn_hex_mask_to_bands()
{
    printf '%s' "$1" | awk '
        BEGIN { hexchars = "0123456789ABCDEF" }
        { s = s $0 }
        END {
            gsub(/[[:space:]\r]+/, "", s)
            s = toupper(s)
            if (substr(s, 1, 2) == "0X") s = substr(s, 3)
            if (s == "" || s ~ /[^0-9A-F]/ || length(s) > 16) exit 0
            n = length(s)
            out = ""
            for (i = 0; i < n; i++) {
                v = index(hexchars, substr(s, n - i, 1)) - 1
                for (b = 0; b < 4 && v > 0; b++) {
                    if (v % 2 == 1) {
                        band = i * 4 + b + 1
                        out = (out == "" ? band : out " " band)
                    }
                    v = int(v / 2)
                }
            }
            if (out != "") print out
        }
    '
}

_mask_to_band()
{
    func=$1
    low_band=$2
    high_band=$3
    for band in $(_foxconn_hex_mask_to_bands "$low_band"); do
        $func "$band"
    done
    [ -z "$high_band" ] && return
    for band in $(_foxconn_hex_mask_to_bands "$high_band"); do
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

process_signal_value() {
    local value="$1"
    local numbers=$(echo "$value" | grep -oE '[-+]?[0-9]+(\.[0-9]+)?')
    local count=0
    local total=0

    for num in $numbers; do
        total=$(echo "$total + $num" | bc -l)
        count=$((count+1))
    done

    if [ $count -gt 0 ]; then
        echo "scale=2; $total / $count" | bc -l | sed 's/^\./0./' | sed 's/^-\./-0./'
    else
        echo ""
    fi
}

cell_info(){
    class="Cell Information"
    response=$(cmd_debug_query "$at_port" "$at_pre")
    network_mode=$(echo "$response"|awk -F'RAT:' '{print $2}'|xargs)
    #add_plain_info_entry "network_mode" "$network_mode" "Network Mode"

    case $network_mode in
    "LTE")
        lte_mcc=$(echo "$response"|awk -F'mcc:' '{print $2}'|awk -F',' '{print $1}'|xargs)
        lte_mnc=$(echo "$response"|awk -F'mnc:' '{print $2}'|xargs)
        lte_earfcn=$(echo "$response"|awk -F'channel:' '{print $2}'|awk -F' ' '{print $1}'|xargs)
        lte_physical_cell_id=$(echo "$response"|awk -F'pci:' '{print $2}'|awk -F' ' '{print $1}'|xargs)
        lte_cell_id=$(echo "$response"|awk -F'lte_cell_id:' '{print $2}'|xargs)
        lte_band=$(echo "$response"|awk -F'lte_band:' '{print $2}'|awk -F' ' '{print $1}'|xargs)
        lte_freq_band_ind=$(echo "$response"|awk -F'lte_band_width:' '{print $2}'|xargs)
        lte_sinr=$(echo "$response"|awk -F'lte_snr:' '{print $2}'|awk '{print $1}'|xargs)
        lte_sinr=$(process_signal_value "$lte_sinr")
        lte_rsrq=$(echo "$response"|awk -F'rsrq:' '{print $2}'|xargs)
        lte_rsrq=$(process_signal_value "$lte_rsrq")
        lte_rssi=$(echo "$response"|awk -F'lte_rssi:' '{print $2}'|awk -F',' '{print $1}'|xargs)
        lte_rssi=$(process_signal_value "$lte_rssi")
        lte_tac=$(echo "$response"|awk -F'lte_tac:' '{print $2}'|xargs)
        lte_tx_power=$(echo "$response"|awk -F'lte_tx_pwr:' '{print $2}'|xargs)

        add_plain_info_entry "MCC" "$lte_mcc" "Mobile Country Code"
        add_plain_info_entry "MNC" "$lte_mnc" "Mobile Network Code"
        #add_plain_info_entry "Duplex Mode" "$lte_duplex_mode" "Duplex Mode"
        add_plain_info_entry "Cell ID" "$lte_cell_id" "Cell ID"
        add_plain_info_entry "Physical Cell ID" "$lte_physical_cell_id" "Physical Cell ID"
        add_plain_info_entry "EARFCN" "$lte_earfcn" "E-UTRA Absolute Radio Frequency Channel Number"
        add_plain_info_entry "Freq band indicator" "$lte_freq_band_ind" "Freq band indicator"
        add_plain_info_entry "Band" "$lte_band" "Band"
        #add_plain_info_entry "UL Bandwidth" "$lte_ul_bandwidth" "UL Bandwidth"
        #add_plain_info_entry "DL Bandwidth" "$lte_dl_bandwidth" "DL Bandwidth"
        add_plain_info_entry "TAC" "$lte_tac" "Tracking Area Code"
        add_bar_info_entry "RSRQ" "$lte_rsrq" "Reference Signal Received Quality" -19.5 -3 dB
        add_bar_info_entry "RSSI" "$lte_rssi" "Received Signal Strength Indicator" -120 -20 dBm
        add_bar_info_entry "SINR" "$lte_sinr" "Signal to Interference plus Noise Ratio" 0 30 dB
        #add_plain_info_entry "RxLev" "$lte_rxlev" "Received Signal Level"
        add_plain_info_entry "RSSNR" "$lte_rssnr" "Radio Signal Strength Noise Ratio"
        #add_plain_info_entry "CQI" "$lte_cql" "Channel Quality Indicator"
        add_plain_info_entry "TX Power" "$lte_tx_power" "TX Power"
        #add_plain_info_entry "Srxlev" "$lte_srxlev" "Serving Cell Receive Level"
        ;;
    "NR5G_SA")
        has_ca=$(echo "$response" | grep -c "nr_scc1:")
        nr_display_mode="$network_mode"
        
        nr_mcc=$(echo "$response"|awk -F'mcc:' '{print $2}'|awk -F',' '{print $1}'|xargs)
        nr_mnc=$(echo "$response"|awk -F'mnc:' '{print $2}'|xargs)
        nr_earfcn=$(echo "$response"|awk -F'channel:' '{print $2}'|awk -F' ' '{print $1}'|xargs)
        nr_physical_cell_id=$(echo "$response"|awk -F'pci:' '{print $2}'|awk -F' ' '{print $1}'|xargs)
        nr_cell_id=$(echo "$response"|awk -F'nr_cell_id:' '{print $2}'|xargs)
        nr_band=$(echo "$response"|awk -F'nr_band:' '{print $2}'|awk -F' ' '{print $1}'|xargs)
        nr_band_width=$(echo "$response"|awk -F'nr_band_width:' '{print $2}'|awk -F' ' '{print $1}'|xargs)
        nr_freq_band_ind=$(echo "$response"|awk -F'lte_band_width:' '{print $2}'|xargs)
        nr_sinr=$(echo "$response"|awk -F'nr_snr:' '{print $2}'|awk '{print $1}'|xargs)
        nr_sinr=$(process_signal_value "$nr_sinr")
        nr_rsrq=$(echo "$response"|awk -F'rsrq:' '{print $2}'|xargs)
        nr_rsrq=$(process_signal_value "$nr_rsrq")
        nr_rsrp=$(echo "$response"|awk -F'rsrp:' '{print $2}'|awk '{print $1}'|xargs)
        nr_rsrp=$(process_signal_value "$nr_rsrp")
        nr_rssi=$(echo "$response"|awk -F'nr_rssi:' '{print $2}'|awk -F',' '{print $1}'|xargs)
        nr_rssi=$(process_signal_value "$nr_rssi")
        nr_tac=$(echo "$response"|awk -F'nr_tac:' '{print $2}'|xargs)
        nr_tx_power=$(echo "$response"|awk -F'nr_tx_pwr:' '{print $2}'|xargs)

        if [ "$has_ca" -gt 0 ]; then
            nr_display_mode="NR5G_SA-CA"

            scc1_band=$(echo "$response" | awk -F'nr_scc1:' '{print $2}' | awk -F'nr_band:' '{print $2}' | awk -F' ' '{print $1}' | xargs)
            scc1_band_width=$(echo "$response" | awk -F'nr_scc1:' '{print $2}' | awk -F'nr_band_width:' '{print $2}' | awk -F' ' '{print $1}' | xargs)

            nr_band="$nr_band $scc1_band"
            nr_band_width="$nr_band_width $scc1_band_width"
        fi

        add_plain_info_entry "Network Mode" "$nr_display_mode" "Network Mode"
        add_plain_info_entry "Band" "$nr_band" "Band"
        add_plain_info_entry "DL Bandwidth" "$nr_band_width" "DL Bandwidth"
        add_plain_info_entry "MCC" "$nr_mcc" "Mobile Country Code"
        add_plain_info_entry "MNC" "$nr_mnc" "Mobile Network Code"
        #add_plain_info_entry "Duplex Mode" "$lte_duplex_mode" "Duplex Mode"
        add_plain_info_entry "Cell ID" "$nr_cell_id" "Cell ID"
        add_plain_info_entry "Physical Cell ID" "$nr_physical_cell_id" "Physical Cell ID"
        add_plain_info_entry "EARFCN" "$nr_earfcn" "E-UTRA Absolute Radio Frequency Channel Number"
        add_plain_info_entry "Freq band indicator" "$nr_freq_band_ind" "Freq band indicator"
        add_plain_info_entry "TAC" "$nr_tac" "Tracking Area Code"
        add_bar_info_entry "RSRQ" "$nr_rsrq" "Reference Signal Received Quality" -19.5 -3 dB
        add_bar_info_entry "RSRP" "$nr_rsrp" "Reference Signal Received Power" -140 -44 dBm
        add_bar_info_entry "SINR" "$nr_sinr" "Signal to Interference plus Noise Ratio" 0 30 dB
        add_plain_info_entry "TX Power" "$nr_tx_power" "TX Power"
        ;;
    esac
}
