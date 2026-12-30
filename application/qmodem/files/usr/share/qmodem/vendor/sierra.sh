#!/bin/sh
# Copyright (C) 2025 Fujr <fjrcn@outlook.com>
_Vendor="sierra"
_Author="Fujr"
_Maintainer="Fujr <fjrcn@outlook.com>"
source "${QMODEM_HOME:-/usr/share/qmodem}/generic.sh"
source "${QMODEM_HOME:-/usr/share/qmodem}/cmds/sierra.sh"
debug_subject="quectel_ctrl"
unlock_advance(){
    [ -z "$sierra_pass" ] && sierra_pass="A710"
    cmd_entercnd "$at_port" "$sierra_pass" > /dev/null
}

get_imei(){
    imei=$(cmd_cgsn "$at_port" | grep -o '[0-9]\{15\}')
    json_add_string imei $imei
}

set_imei(){
    local imei="$1" res
    res=$(cmd_egmr_set_imei "$at_port" "$imei")
    qmodem_select_result
    json_add_string "set_imei" "$res"
    json_close_object
}

get_mode(){
    cfg=$(cmd_usbcomp_query "$at_port")
    config_type=`echo -e "$cfg" | grep -o 'Config Type:  [0-9]'`
    config_type=${config_type:14}
    interface_mask=`echo -e "$cfg" | grep -o 'Interface bitmask: [0-9a-fA-F]*'`
    interface_mask=${interface_mask:18}
    _mask_to_mode $interface_mask
    if [ "$mbim_port" = "1" ]; then
        mode="mbim"
    elif [ "$rmnet_port" = "1" ]; then
        mode="rmnet"
    fi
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
    local mode="$1" interface_mask="" res
    case "$mode" in
        "mbim")
            interface_mask=0x00001009
            ;;
        "rmnet")
            interface_mask=0x00000109
            ;;
        *)
            qmodem_select_result
            json_add_boolean "success" 0
            json_add_string "status" "Invalid mode: $mode"
            json_close_object
            return 1
            ;;
    esac
    res=$(cmd_usbcomp_set "$at_port" "$interface_mask")
    qmodem_select_result
    json_add_string "set_mode" "$res"
    json_add_string "mode" "$mode"
    json_close_object
}

get_network_prefer(){
    res=$(cmd_selrat_query "$at_port" | grep -o "!SELRAT: [0-9A-Fa-f]*")
# (RAT index): 
# • 00 – Automatic 
# • 01 – UMTS 3G only 
# • 04 – LTE only 
# • 05 – 5G only 
# • 0E – UMTS and LTE only 
# • 0F – LTE and NR5G only 
# • 10 – WCDMA and NR5G only 
   code=${res:9}
    local network_prefer_3g="0"
    local network_prefer_4g="0"
    local network_prefer_5g="0"
   case $code in
        "00")
            network_prefer_3g="1"
            network_prefer_4g="1"
            network_prefer_5g="1"
            ;;
        "01")
            network_prefer_3g="1"
            ;;
        "06")
            network_prefer_4g="1"
            ;;
        "20")
            network_prefer_5g="1"
            ;;
        "11")
            network_prefer_3g="1"
            network_prefer_4g="1"
            ;;
        "21")
            network_prefer_4g="1"
            network_prefer_5g="1"
            ;;
        "22")
            network_prefer_3g="1"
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
                code="01"
            elif [ "$network_prefer_4g" = "true" ]; then
                code="06"
            elif [ "$network_prefer_5g" = "true" ]; then
                code="20"
            fi
            ;;
        "2")
            if [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_4g" = "true" ]; then
                code="11"
            elif [ "$network_prefer_4g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                code="21"
            elif [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                code="22"
            fi
            ;;
        "3")
            code="00"
            ;;
        *)
            code="00"
            ;;
    esac
    res=$(cmd_selrat_set "$at_port" "$code")
    qmodem_select_result
    json_add_string "code" "$code"
    json_add_string "set_network_prefer" "$res"
    json_close_object
}

get_lockband(){
    json_add_object "lockband"
    case $platform in
        "qualcomm")
            _get_lockband_nr
            ;;
        *)
            _get_lockband_nr
            ;;
    esac
    json_close_object
}

set_lockband(){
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
            _set_lockband_nr
            ;;
        *)
            _set_lockband_nr
            ;;
    esac
}

sim_info()
{
    class="SIM Information"
    
	slot=$(cmd_uims_query "$at_port" | grep -o '!UIMS: [0-9]*' | grep -o '[0-9]*')
    sim_slot=$(($slot+1))

    #SIM Status（SIM状态）
    sim_status=$(cmd_cpin_query "$at_port" | tr -d '\r' | sed -n 's/^[[:space:]]*+CPIN:[[:space:]]*//p' | head -n 1 | sed 's/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')
    add_plain_info_entry "SIM Status" "$sim_status" "SIM Status" 
    add_plain_info_entry "SIM Slot" "$sim_slot" "SIM Slot"
    if [ "$sim_status" = "ready" ]; then
        sim_number=$(cmd_cnum "$at_port" | qmodem_parse_cnum)
        iccid=$(cmd_iccid "$at_port" | tr -d '\r' | grep -i 'ICCID:' | head -n 1 | sed 's/.*[Ii][Cc][Cc][Ii][Dd]:[[:space:]]*//' | tr -d ' -' | grep -oE '^[0-9A-Fa-f]{10,24}' || true)
        qmodem_add_sim_number_entry "$sim_number" "$iccid"
        add_plain_info_entry "ICCID" "$iccid" "Integrate Circuit Card Identity"
    fi
}

base_info(){
        #Name（名称）
    name=$(cmd_cgmm "$at_port" | sed -n '2p' | sed 's/\r//g')
    #Manufacturer（制造商）
    manufacturer=$(cmd_cgmi "$at_port" | sed -n '2p' | sed 's/\r//g')
    #Revision（固件版本）
    revision=$(cmd_ati "$at_port" | grep "Revision:" | sed 's/Revision: //g' | sed 's/\r//g')
    # at_command="AT+CGMR"
    # revision=$(cmd_ati "$at_port" | sed -n '2p' | sed 's/\r//g')
    class="Base Information"
    add_plain_info_entry "name" "$name" "Name"
    add_plain_info_entry "manufacturer" "$manufacturer" "Manufacturer"
    add_plain_info_entry "revision" "$revision" "Revision"
    add_plain_info_entry "at_port" "$at_port" "AT Port"
    get_connect_status
    _get_temperature
    _get_voltage
}

network_info(){
    class="Network Information"
    res=$(cmd_gstatus_query "$at_port" 2>/dev/null | grep -i -v "!GSTATUS" | grep -v "OK")
    [ -n "$res" ] && _parse_gstatus "$res" "network"
    qmodem_append_pdp_apn_info
}

vendor_get_disabled_features(){
    json_add_string "" "IMEI"
    json_add_string "" "NeighborCell"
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
                band_bin=$(echo "obase=2; ibase=16; $(printf '%s' "$band_hex" | tr -d '\r' | tr 'a-f' 'A-F')" | bc)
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
        if qmodem_at_ok "$res"; then
            json_add_boolean "success" 1
        else
            json_add_boolean "success" 0
        fi
        json_add_string "result" "$res"
        json_add_string "cmd" "$cmd"
        json_close_object
        return
    fi
    local max_b=128
    case $band_class in
        "GW")
            band_class=0
            max_b=64
            ;;
        "LTE")
            band_class=1
            ;;
        "NRNSA")
            band_class=3
            ;;
        "NRSA")
            band_class=4
            ;;
        *)
            res="ERROR: unsupported band class $band_class"
            qmodem_select_result
            json_add_boolean "success" 0
            json_add_string "result" "$res"
            json_add_string "cmd" ""
            json_close_object
            return
            ;;
    esac
    local valid_lock_band
    if ! valid_lock_band=$(printf '%s' "$lock_band" | awk -v mx="$max_b" '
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
        qmodem_select_result
        json_add_boolean "success" 0
        json_add_string "result" "$res"
        json_add_string "cmd" ""
        json_close_object
        return
    fi
    bandlist=$(_band_list_to_mask "$valid_lock_band")
    [ "$band_class" -eq 0 ] && bandlist="${bandlist%%,*}"
    cmd="AT!BAND=0F,1,\"Custom\",$band_class,${bandlist}"
    res=$(cmd_band_set_custom "$at_port" "$band_class" "$bandlist" | tr -d '\r')
    if qmodem_at_ok "$res"; then
        r=$(cmd_band_reset "$at_port" "0F")
    else
        r=$(cmd_band_reset "$at_port" "00")
    fi
    qmodem_select_result
    if qmodem_at_ok "$res"; then
        json_add_boolean "success" 1
    else
        json_add_boolean "success" 0
    fi
    json_add_string "result" "$res"
    json_add_string "cmd" "$cmd"
    json_close_object
}

_get_voltage(){
    voltage=$(cmd_pcvolt_query "$at_port" | grep -o 'Power supply voltage: [0-9]* mV'|grep -o '[0-9]*' )
    [ -n "$voltage" ] && {
        add_plain_info_entry "voltage" "$voltage mV" "Voltage" 
    }
}

_get_temperature(){
    temperature=$(cmd_pctemp_query "$at_port" | grep -o 'Temperature: [0-9]*\.[0-9]*'|grep -o '[0-9]*\.[0-9]*' )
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

_sierra_hex_mask_to_bands()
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
    for band in $(_sierra_hex_mask_to_bands "$low_band"); do
        $func "$band"
    done
    [ -z "$high_band" ] && return
    for band in $(_sierra_hex_mask_to_bands "$high_band"); do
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

_mask_to_mode()
{
    mask=$1
# RmNet – 0x00000100 bin: 000100000000
# MBIM – 0x00001000 bin: 0001000000000000
    hex_to_bin=$(echo "obase=2; ibase=16; $(printf '%s' "$mask" | tr -d '\r' | tr 'a-f' 'A-F')" | bc)
    #paddding to 16 bits
    hex_to_bin=$(printf "%016d" $hex_to_bin)
    adb_port=${hex_to_bin: -1}
    diag_port=${hex_to_bin: -2:1}
    modem_port=${hex_to_bin: -4:1}
    rmnet_port=${hex_to_bin: -9:1}
    mbim_port=${hex_to_bin: -13:1}
}

_parse_gstatus(){
    local data="$1"
    local section="${2:-all}"
    IFS=$'\t\r\n'
    for line in $data; do
        line=${line//[$'\t\r\n']}
        case "$line" in
            *:*) ;;
            *) continue ;;
        esac
        key=${line%%:*}
        value=${line#*:}
        key=$(printf '%s' "$key" | xargs)
        value=$(printf '%s' "$value" | xargs)
        if [ -z "$key" ] || [ -z "$value" ] || [ "$value" = "---" ]; then
            continue
        fi

        case "$key" in
            OK|!GSTATUS|Temperature)
                continue
                ;;
            *SINR*|*RSRP*|*RSRQ*|*RSSI*|*Band*|*Bandwidth*|*Channel*|*TAC*|*PCI*|*Cell*|*EARFCN*|*ARFCN*|*Tx\ Power*|*Rx*)
                [ "$section" = "network" ] && continue
                case "$key" in
                    *SINR*) add_bar_info_entry "SINR" "$value" "$key" 0 30 dB ;;
                    *RSRP*) add_bar_info_entry "RSRP" "$value" "$key" -140 -44 dBm ;;
                    *RSRQ*) add_bar_info_entry "RSRQ" "$value" "$key" -19.5 -3 dB ;;
                    *RSSI*) add_bar_info_entry "RSSI" "$value" "$key" -120 -20 dBm ;;
                    *) add_plain_info_entry "$key" "$value" "$key" ;;
                esac
                ;;
            *)
                [ "$section" = "cell" ] && continue
                add_plain_info_entry "$key" "$value" "$key"
                ;;
        esac
    done
    unset IFS
}



cell_info()
{
    local gstatus
    class="Cell Information"
    gstatus=$(cmd_gstatus_query "$at_port" 2>/dev/null | grep -i -v "!GSTATUS" | grep -v "OK")
    [ -n "$gstatus" ] && _parse_gstatus "$gstatus" "cell"
}
