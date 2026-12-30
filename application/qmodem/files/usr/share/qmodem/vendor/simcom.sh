#!/bin/sh
# Copyright (C) 2025 sfwtw <sfwtw@qq.com>
_Vendor="simcom"
_Author="sfwtw,fujr"
_Maintainer="sfwtw <sfwtw@qq.com>"
source "${QMODEM_HOME:-/usr/share/qmodem}/generic.sh"
source "${QMODEM_HOME:-/usr/share/qmodem}/cmds/simcom.sh"
debug_subject="quectel_ctrl"
#return raw data
get_imei(){
    imei=$(cmd_cgsn "$at_port" | grep -o "[0-9]\{15\}")
    json_add_string "imei" "$imei"
}

#return raw data
set_imei(){
    local imei="$1"
    res=$(cmd_simei_set "$at_port" "$imei")
    qmodem_select_result
    json_add_string "set_imei" "$res"
    json_close_object
    get_imei
}

#获取拨号模式
# $1:AT串口
# $2:平台
get_mode()
{
    case "$platform" in
        "qualcomm")
            local mode_num=$(cmd_cusbcfg_query "$at_port" | grep "USBID: " | sed 's/USBID: 0X1E0E,0X//g' | sed 's/\r//g')
            local mode
            pcie_cfg=$(cmd_cpciemode_query "$at_port")
            pcie_mode=$(echo "$pcie_cfg"|grep +CPCIEMODE: |cut -d':' -f2|xargs)
            if [ "$pcie_mode" = "EP" ] && [ "$mode_num" = "902B" ]; then
                mode_num="9001"
            json_add_int disable_mode_btn 1
            fi
            case "$mode_num" in
                "9001") mode="qmi" ;;
                "9011") mode="rndis" ;;
                *) mode="${mode_num}" ;;
            esac
        ;;
        "lte")
            config=$(cmd_myconfig_query "$at_port" | grep "MYCONFIG: " | sed 's/\r//g')
            param1=$(echo "$config" | cut -d',' -f2 | xargs)
            param2=$(echo "$config" | cut -d',' -f3 | xargs)
            case $param1 in
                "0") mode="rndis" ;;
                "1") mode="ecm" ;;
                "2") mode="auto" ;;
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

#设置拨号模式
set_mode()
{
    #获取拨号模式配置
    local mode=$1
    case "$platform" in
        "qualcomm")
            case "$mode" in
                "qmi") mode_num="9001" ;;
                "rndis") mode_num="9011" ;;
                *)
                    qmodem_select_result
                    json_add_boolean "success" 0
                    json_add_string "status" "0"
                    json_add_string "error" "Unsupported mode: $mode"
                    json_close_object
                    return 1
                    ;;
            esac
            #设置模组
            res=$(cmd_cusbcfg_set_usbid "$at_port" "$mode_num")
            qmodem_select_result
            json_add_string "set_mode" "$res"
            json_close_object
        ;;
        "lte")
            case "$mode" in
                "ecm") param1="1" ;;
                "rndis") param1="0" ;;
                "auto") param1="2" ;;
                *)
                    qmodem_select_result
                    json_add_boolean "success" 0
                    json_add_string "status" "0"
                    json_add_string "error" "Unsupported mode: $mode"
                    json_close_object
                    return 1
                    ;;
            esac
            res=$(cmd_myconfig_set_usbnetmode "$at_port" "$param1")
            qmodem_select_result
            json_add_string "set_mode" "$res"
            json_close_object
        ;;
        *)
            qmodem_select_result
            json_add_boolean "success" 0
            json_add_string "status" "0"
            json_add_string "error" "Unsupported platform: $platform"
            json_close_object
            return 1
        ;;
    esac

}

#获取网络偏好
# $1:AT串口
get_network_prefer()
{
    case "$platform" in
        "qualcomm")
            get_network_prefer_nr
        ;;
        *)
            get_network_prefer_nr
        ;;
    esac
    json_add_object network_prefer
    json_add_string 3G $network_prefer_3g
    json_add_string 4G $network_prefer_4g
    case $platform in
        "qualcomm")
            json_add_string 5G $network_prefer_5g
        ;;
    esac
    json_close_object
    
}

get_network_prefer_nr()
{
    local response=$(cmd_cnmp_query "$at_port" | grep "+CNMP:" | awk -F': ' '{print $2}' | sed 's/\r//g')
    
    network_prefer_3g="0";
    network_prefer_4g="0";
    network_prefer_5g="0";

    #匹配不同的网络类型
    local auto=$(echo "${response}" | grep -E "^2$")
    if [ -n "$auto" ]; then
        network_prefer_3g="1"
        network_prefer_4g="1"
        network_prefer_5g="1"
    else
        local wcdma=$(echo "${response}" | grep "14" || echo "${response}" | grep "54" || echo "${response}" | grep "55")
        local lte=$(echo "${response}" | grep "38" || echo "${response}" | grep "54" || echo "${response}" | grep "109")
        local nr=$(echo "${response}" | grep "71" || echo "${response}" | grep "55" || echo "${response}" | grep "109")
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
}

#设置网络偏好
# $1:AT串口
# $2:网络偏好配置
set_network_prefer()
{
    network_prefer_3g=$(echo $1 |jq -r 'contains(["3G"])')
    network_prefer_4g=$(echo $1 |jq -r 'contains(["4G"])')
    network_prefer_5g=$(echo $1 |jq -r 'contains(["5G"])')
    length=$(echo $1 |jq -r 'length')

    case "$platform" in
        "qualcomm")
            set_network_prefer_nr $at_port $network_prefer
        ;;
        *)
            set_network_prefer_nr $at_port $network_prefer
        ;;
    esac
}

set_network_prefer_nr()
{
    case "$length" in
        "1")
            if [ "$network_prefer_3g" = "true" ]; then
                network_prefer_config="14"
            elif [ "$network_prefer_4g" = "true" ]; then
                network_prefer_config="38"
            elif [ "$network_prefer_5g" = "true" ]; then
                network_prefer_config="71"
            fi
        ;;
        "2")
            if [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_4g" = "true" ]; then
                network_prefer_config="54"
            elif [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                network_prefer_config="55"
            elif [ "$network_prefer_4g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                network_prefer_config="109"
            fi
        ;;
        "3") network_prefer_config="2" ;;
        *) network_prefer_config="2" ;;
    esac

    #设置模组
    local res
    res=$(cmd_cnmp_set "$at_port" "$network_prefer_config" 2>&1)
    qmodem_select_result
    json_add_string "set_network_prefer" "$res"
    json_close_object
}

#获取电压
# $1:AT串口
get_voltage()
{
    local voltage=$(cmd_cbc "$at_port" | grep "+CBC:" | sed 's/+CBC: //g' | sed 's/V//g' | sed 's/\r//g')
    [ -n "$voltage" ] && {
        add_plain_info_entry "voltage" "$voltage V" "Voltage" 
    }
}

#获取温度
#return raw data
get_temperature()
{   
    #Temperature（温度）
    local temp
    local line=1
    QTEMP=$(cmd_cpmutemp "$at_port" | grep "+CPMUTEMP:")
    temp=$(echo $QTEMP | awk -F': ' '{print $2}' | sed 's/\r//g')
    if [ -n "$temp" ]; then
        temp="${temp}$(printf "\xc2\xb0")C"
    fi
    add_plain_info_entry "temperature" "$temp" "Temperature"
}



#基本信息
base_info()
{
    m_debug  "Quectel base info"

    #Name（名称）
    name=$(cmd_cgmm "$at_port" | sed -n '2p' | sed 's/\r//g')
    #Manufacturer（制造商）
    manufacturer=$(cmd_cgmi "$at_port" | sed -n '2p' | sed 's/\r//g')
    #Revision（固件版本）
    revision=$(cmd_simcomati "$at_port" | grep "Revision:" | sed 's/Revision: //g' | sed 's/\r//g')
    # at_command="AT+CGMR"
    # revision=$(at $at_port $at_command | sed -n '2p' | sed 's/\r//g')
    class="Base Information"
    add_plain_info_entry "name" "$name" "Name"
    add_plain_info_entry "manufacturer" "$manufacturer" "Manufacturer"
    add_plain_info_entry "revision" "$revision" "Revision"
    add_plain_info_entry "at_port" "$at_port" "AT Port"
    get_temperature
    get_voltage
    get_connect_status
}


#SIM卡信息
sim_info()
{
    m_debug  "Quectel sim info"
    
    #SIM Slot（SIM卡卡槽）
    sim_slot=$(cmd_smsimcfg_query "$at_port" | grep "+SMSIMCFG:" | awk -F',' '{print $2}' | sed 's/\r//g')

    #IMEI（国际移动设备识别码）
    imei=$(cmd_cgsn "$at_port" | sed -n '2p' | sed 's/\r//g')

    #SIM Status（SIM状态）
    sim_status_flag=$(cmd_cpin_query "$at_port" | sed -n '2p')
    sim_status=$(get_sim_status "$sim_status_flag")

    if [ "$sim_status" != "ready" ]; then
        class="SIM Information"
        add_plain_info_entry "SIM Status" "$sim_status" "SIM Status"
        add_plain_info_entry "SIM Slot" "$sim_slot" "SIM Slot"
        add_plain_info_entry "IMEI" "$imei" "International Mobile Equipment Identity"
        return
    fi

    #ISP（互联网服务提供商）
    isp=$(cmd_cops_query "$at_port" | sed -n '2p' | awk -F'"' '{print $2}')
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
    imsi=$(cmd_cimi "$at_port" | sed -n '2p' | sed 's/\r//g')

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

#网络信息
network_info()
{
    m_debug  "Simcom network info"

    network_type=$(cmd_cpsi_query "$at_port" | grep "+CPSI:" | awk -F',' '{print $1}' | sed 's/+CPSI: //g')

    [ -z "$network_type" ] && {
        local rat_num=$(cmd_cops_query "$at_port" | grep "+COPS:" | awk -F',' '{print $4}' | sed 's/\r//g')
        network_type=$(get_rat ${rat_num})
    }

    class="Network Information"
    add_plain_info_entry "Network Type" "$network_type" "Network Type"
    qmodem_append_pdp_apn_info
}

#获取频段
# $1:网络类型
# $2:频段数字
get_band()
{
    local band
    band=$(echo "$1" | sed 's/[^0-9]//g')
    echo "$band"
}

_sc_sanitize_bands()
{
    printf '%s' "$1" | awk -v mx="$2" -v sep="$3" '
        { s = s " " $0 }
        END {
            n = split(s, tok, "[,/: \t\r\n]+")
            out = ""
            for (i = 1; i <= n; i++) {
                if (tok[i] ~ /^[0-9]+$/) {
                    v = tok[i] + 0
                    if (v >= 1 && v <= mx && !seen[v]++)
                        out = (out == "" ? v : out sep v)
                }
            }
            print out
        }
    '
}

_sc_validate_lock_bands()
{
    printf '%s' "$1" | awk -v mx="$2" -v sep="$3" '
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
                if (!seen[v]++) out = (out == "" ? v : out sep v)
            }
            if (cnt == 0) exit 1
            print out
        }
    '
}

normalize_hex_width()
{
    local value="$1"
    local width="$2"
    printf '%s' "$value" | awk -v w="$width" '
        { s = s $0 }
        END {
            gsub(/[[:space:]\r]+/, "", s)
            if (s == "") s = "0"
            u = toupper(s)
            if (substr(u, 1, 2) == "0X") u = substr(u, 3)
            if (u == "" || u ~ /[^0-9A-F]/) u = "0"
            while (length(u) < (w + 0)) u = "0" u
            print "0x" u
        }
    '
}

get_lockband_nr()
{
    local at_port="$1"
    local wcdma_avalible_band lte_avalible_band nsa_nr_avalible_band sa_nr_avalible_band
    m_debug  "Quectel sdx55 get lockband info"
    wcdma_avalible_band="1,2,3,4,5,6,8,9,19"
    lte_avalible_band="1,2,3,4,5,7,8,12,13,14,17,18,19,20,25,26,28,29,30,32,34,38,39,40,41,42,43,48,66,71"
    nsa_nr_avalible_band="1,2,3,5,7,8,12,20,28,38,40,41,48,66,71,77,78,79"
    sa_nr_avalible_band="1,2,3,5,7,8,12,20,28,38,40,41,48,66,71,77,78,79"
    local _uci_sa _uci_nsa _uci_lte _uci_wcdma
    _uci_sa=$(uci -q get "qmodem.$config_section.sa_band")
    if [ -n "$(printf '%s' "$_uci_sa" | tr -d ' \t\r\n')" ]; then
        sa_nr_avalible_band=$(_sc_sanitize_bands "$_uci_sa" 512 ",")
    fi
    _uci_nsa=$(uci -q get "qmodem.$config_section.nsa_band")
    if [ -n "$(printf '%s' "$_uci_nsa" | tr -d ' \t\r\n')" ]; then
        nsa_nr_avalible_band=$(_sc_sanitize_bands "$_uci_nsa" 512 ",")
    fi
    _uci_lte=$(uci -q get "qmodem.$config_section.lte_band")
    if [ -n "$(printf '%s' "$_uci_lte" | tr -d ' \t\r\n')" ]; then
        lte_avalible_band=$(_sc_sanitize_bands "$_uci_lte" 256 ",")
    fi
    _uci_wcdma=$(uci -q get "qmodem.$config_section.wcdma_band")
    if [ -n "$(printf '%s' "$_uci_wcdma" | tr -d ' \t\r\n')" ]; then
        wcdma_avalible_band=$(_sc_sanitize_bands "$_uci_wcdma" 64 ",")
    fi
    gw_band=$(cmd_csyssel_query "$at_port" w_band |grep -e "+CSYSSEL: " )
    lte_band=$(cmd_csyssel_query "$at_port" lte_band|grep -e "+CSYSSEL: ")
    nsa_nr_band=$(cmd_csyssel_query "$at_port" nsa_nr5g_band|grep -e "+CSYSSEL: ")
    sa_nr_band=$(cmd_csyssel_query "$at_port" nr5g_band|grep -e "+CSYSSEL: ")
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
    json_add_object "NR_NSA"
    json_add_array "available_band"
    json_close_array
    json_add_array "lock_band"
    json_close_array
    json_close_object
    for i in $(echo "$wcdma_avalible_band" | awk -F"," '{for(j=1; j<=NF; j++) print $j}'); do
        json_select "UMTS"
        json_select "available_band"
        add_avalible_band_entry  "$i" "UMTS_$i"
        json_select ..
        json_select ..
    done
    for i in $(echo "$lte_avalible_band" | awk -F"," '{for(j=1; j<=NF; j++) print $j}'); do
        json_select "LTE"
        json_select "available_band"
        add_avalible_band_entry  "$i" "LTE_B$i"
        json_select ..
        json_select ..
    done
    for i in $(echo "$nsa_nr_avalible_band" | awk -F"," '{for(j=1; j<=NF; j++) print $j}'); do
        json_select "NR_NSA"
        json_select "available_band"
        add_avalible_band_entry  "$i" "NSA_NR_N$i"
        json_select ..
        json_select ..
    done
    for i in $(echo "$sa_nr_avalible_band" | awk -F"," '{for(j=1; j<=NF; j++) print $j}'); do
        json_select "NR"
        json_select "available_band"
        add_avalible_band_entry  "$i" "SA_NR_N$i"
        json_select ..
        json_select ..
    done
    #+QNWPREFCFG: "nr5g_band",1:3:7:20:28:40:41:71:77:78:79
    for i in $(echo "$gw_band" | cut -d, -f2 |tr -d '\r' | awk -F":" '{for(j=1; j<=NF; j++) print $j}'); do
        if [ -n "$i" ]; then
            json_select "UMTS"
            json_select "lock_band"
            json_add_string "" "$i"
            json_select ..
            json_select ..
        fi
    done
    for i in $(echo "$lte_band" | cut -d, -f2|tr -d '\r' | awk -F":" '{for(j=1; j<=NF; j++) print $j}'); do
        if [ -n "$i" ]; then
            json_select "LTE"
            json_select "lock_band"
            json_add_string "" "$i"
            json_select ..
            json_select ..
        fi
    done
    for i in $(echo "$nsa_nr_band" | cut -d, -f2|tr -d '\r' | awk -F":" '{for(j=1; j<=NF; j++) print $j}'); do
        if [ -n "$i" ]; then
            json_select "NR_NSA"
            json_select "lock_band"
            json_add_string "" "$i"
            json_select ..
            json_select ..
        fi
    done
    for i in $(echo "$sa_nr_band" | cut -d, -f2|tr -d '\r' | awk -F":" '{for(j=1; j<=NF; j++) print $j}'); do
        if [ -n "$i" ]; then
            json_select "NR"
            json_select "lock_band"
            json_add_string "" "$i"
            json_select ..
            json_select ..
        fi
    done
}

convert2band()
{
    local hex_band="$1"
    printf '%s' "$hex_band" | awk '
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
                c = substr(s, n - i, 1)
                v = index(hexchars, c) - 1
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

convert2hex_lte()
{
    local band_list="$1"
    printf '%s' "$band_list" | awk '
        BEGIN { hexchars = "0123456789ABCDEF" }
        { s = s " " $0 }
        END {
            n = split(s, tok, "[,/: \t\r\n]+")
            for (i = 1; i <= n; i++) {
                if (tok[i] ~ /^[0-9]+$/) {
                    v = tok[i] + 0
                    if (v >= 1 && v <= 64) bit[v - 1] = 1
                }
            }
            out = ""
            started = 0
            for (nib = 15; nib >= 0; nib--) {
                val = 0
                if (bit[nib * 4]) val += 1
                if (bit[nib * 4 + 1]) val += 2
                if (bit[nib * 4 + 2]) val += 4
                if (bit[nib * 4 + 3]) val += 8
                if (val > 0 || started) {
                    out = out substr(hexchars, val + 1, 1)
                    started = 1
                }
            }
            if (out == "") out = "0"
            print "0x" out
        }
    '
}

convert2hex_lte_ext()
{
    local band_list="$1"
    printf '%s' "$band_list" | awk '
        BEGIN { hexchars = "0123456789ABCDEF" }
        { s = s " " $0 }
        END {
            n = split(s, tok, "[,/: \t\r\n]+")
            for (i = 1; i <= n; i++) {
                if (tok[i] ~ /^[0-9]+$/) {
                    v = tok[i] + 0
                    if (v >= 33 && v <= 48) bit[v - 33] = 1
                }
            }
            out = ""
            started = 0
            for (nib = 3; nib >= 0; nib--) {
                val = 0
                if (bit[nib * 4]) val += 1
                if (bit[nib * 4 + 1]) val += 2
                if (bit[nib * 4 + 2]) val += 4
                if (bit[nib * 4 + 3]) val += 8
                if (val > 0 || started) {
                    out = out substr(hexchars, val + 1, 1)
                    started = 1
                }
            }
            if (out == "") out = "0"
            print "0x" out
        }
    '
}

get_wcdma_band_name_lte()
{
    #手册是傻逼，实际计算的bitmap频段和手册上标注的频段不一样，实际频段=标注频段+1
    local band_num
    band_num=$(printf '%s' "$1" | awk '/^[0-9]+$/ { print $1 + 0 }')
    case "$band_num" in
        "8") echo "GSM_DCS_1800" ;;
        "9") echo "GSM_EGSM_900" ;;
        "10") echo "GSM_PGSM_900" ;;
        "17") echo "GSM_450" ;;
        "18") echo "GSM_480" ;;
        "19") echo "GSM_750" ;;
        "20") echo "GSM_850" ;;
        "21") echo "GSM_RGSM_900" ;;
        "22") echo "GSM_PCS_1900" ;;
        "23") echo "WCDMA_IMT_2000" ;;
        "24") echo "WCDMA_PCS_1900" ;;
        "25") echo "WCDMA_III_1700" ;;
        "26") echo "WCDMA_IV_1700" ;;
        "27") echo "WCDMA_850" ;;
        "28") echo "WCDMA_800" ;;
        "49") echo "WCDMA_VII_2600" ;;
        "50") echo "WCDMA_VIII_900" ;;
        "51") echo "WCDMA_IX_1700" ;;
        *) echo "UMTS_B${band_num:-$1}" ;;
    esac
}

get_lockband_lte(){
    local at_port="$1"
    m_debug "SimCom LTE platform get lockband info"
    
    # WCDMA available bands
    local gsm_available_band="7,8,9,16,17,18,19,20,21"
    local wcdma_available_band="23,24,25,26,27,28,49,50,51"
    local _uci_wcdma _uci_lte
    _uci_wcdma=$(uci -q get "qmodem.$config_section.wcdma_band")
    if [ -n "$(printf '%s' "$_uci_wcdma" | tr -d ' \t\r\n')" ]; then
        wcdma_available_band=$(_sc_sanitize_bands "$_uci_wcdma" 64 ",")
    fi
    
    # LTE available bands  
    local lte_available_band="1,2,3,4,5,7,8,12,13,14,17,18,19,20,25,26,28,29,30,32,34,38,39,40,41,42,43,48"
    _uci_lte=$(uci -q get "qmodem.$config_section.lte_band")
    if [ -n "$(printf '%s' "$_uci_lte" | tr -d ' \t\r\n')" ]; then
        lte_available_band=$(_sc_sanitize_bands "$_uci_lte" 48 ",")
    fi
    
    # Get current modem settings
    local response=$(cmd_cnbp_query "$at_port")
    
    # Parse response: +CNBP:<mode>[,<lte_mode>][,<lte_modeExt>][,<saveMode>]
    local cnbp_line=$(printf '%s\n' "$response" | tr -d '\r' | grep '+CNBP:' | head -n1 | sed 's/.*+CNBP:[[:space:]]*//')
    local mode=$(printf '%s' "$cnbp_line" | awk -F',' '{gsub(/[[:space:]]/,"",$1); print $1}')
    local lte_mode=$(printf '%s' "$cnbp_line" | awk -F',' '{gsub(/[[:space:]]/,"",$2); print $2}')
    local lte_modeext=$(printf '%s' "$cnbp_line" | awk -F',' '{gsub(/[[:space:]]/,"",$3); print $3}')
    
    # Parse WCDMA locked bands from mode (convert2band returns empty on 0/0x0/0x0000...)
    local wcdma_locked_bands=""
    [ -n "$mode" ] && wcdma_locked_bands=$(convert2band "$mode")
    
    # Parse LTE locked bands from lte_mode
    local lte_locked_bands=""
    [ -n "$lte_mode" ] && lte_locked_bands=$(convert2band "$lte_mode")
    
    # Parse extended LTE bands from lte_modeext (+32 offset)
    local lte_locked_bands_ext=""
    if [ -n "$lte_modeext" ]; then
        local ext_raw ext_b
        ext_raw=$(convert2band "$lte_modeext")
        for ext_b in $ext_raw; do
            case "$ext_b" in ''|*[!0-9]*) continue ;; esac
            lte_locked_bands_ext="${lte_locked_bands_ext:+$lte_locked_bands_ext }$((ext_b + 32))"
        done
    fi
    
    # Combine all LTE bands
    [ -n "$lte_locked_bands_ext" ] && lte_locked_bands="$lte_locked_bands $lte_locked_bands_ext"
    lte_locked_bands=$(echo "$lte_locked_bands" | xargs -n1 | sort -n | uniq | tr '\n' ' ' | xargs)
    
    # Output JSON
    json_add_object "UMTS"
    json_add_array "available_band"
    for i in $(echo "$wcdma_available_band" | tr ',' ' '); do
        add_avalible_band_entry "$i" "$(get_wcdma_band_name_lte "$i")"
    done
    json_close_array
    json_add_array "lock_band"
    for i in $wcdma_locked_bands; do
        json_add_string "" "$i"
    done
    json_close_array
    json_close_object
    
    json_add_object "LTE"
    json_add_array "available_band"
    for i in $(echo "$lte_available_band" | tr ',' ' '); do
        add_avalible_band_entry "$i" "LTE_B$i"
    done
    json_close_array
    json_add_array "lock_band"
    for i in $lte_locked_bands; do
        json_add_string "" "$i"
    done
    json_close_array
    json_close_object
}

get_lockband()
{
    json_add_object "lockband"
    case "$platform" in
        "qualcomm")
            get_lockband_nr $at_port
        ;;
        "lte")
            get_lockband_lte $at_port
            ;;
        *)
            get_lockband_nr $at_port
        ;;
    esac
    json_close_object
}

set_lockband_nr(){
    local raw_uci="" unlock_bands="" rat_key="" default_bands="" max_b=64
    case "$band_class" in
        "UMTS")
            rat_key="w_band"
            max_b=64
            default_bands="1,2,3,4,5,6,8,9,19"
            ;;
        "LTE")
            rat_key="lte_band"
            max_b=256
            default_bands="1,2,3,4,5,7,8,12,13,14,17,18,19,20,25,26,28,29,30,32,34,38,39,40,41,42,43,48,66,71"
            ;;
        "NR_NSA")
            rat_key="nsa_nr5g_band"
            max_b=512
            default_bands="1,2,3,5,7,8,12,20,28,38,40,41,48,66,71,77,78,79"
            ;;
        "NR")
            rat_key="nr5g_band"
            max_b=512
            default_bands="1,2,3,5,7,8,12,20,28,38,40,41,48,66,71,77,78,79"
            ;;
        *)
            res="ERROR: unsupported band class $band_class"
            return
            ;;
    esac
    if [ -z "$lock_band" ]; then
        case "$band_class" in
            "UMTS") raw_uci=$(uci -q get "qmodem.$config_section.wcdma_band") ;;
            "LTE") raw_uci=$(uci -q get "qmodem.$config_section.lte_band") ;;
            "NR_NSA") raw_uci=$(uci -q get "qmodem.$config_section.nsa_band") ;;
            "NR") raw_uci=$(uci -q get "qmodem.$config_section.sa_band") ;;
        esac
        if [ -n "$(printf '%s' "$raw_uci" | tr -d ' \t\r\n')" ]; then
            unlock_bands=$(_sc_sanitize_bands "$raw_uci" "$max_b" ":")
            if [ -z "$unlock_bands" ]; then
                res="ERROR: band class $band_class unsupported on this modem"
                return
            fi
        else
            unlock_bands=$(printf '%s' "$default_bands" | tr '/,' '::')
        fi
        res=$(cmd_csyssel_set "$at_port" "$rat_key" "$unlock_bands")
        return
    fi
    if ! lock_band=$(_sc_validate_lock_bands "$lock_band" "$max_b" ":") || [ -z "$lock_band" ]; then
        res="ERROR: invalid bands specified for $band_class (1-$max_b)"
        return
    fi
    res=$(cmd_csyssel_set "$at_port" "$rat_key" "$lock_band")
}

set_lockband_lte(){
    m_debug "SimCom LTE platform set lockband info"
    local eff_bands="$lock_band" raw_uci=""
    case "$band_class" in
        "UMTS")
            if [ -z "$eff_bands" ]; then
                raw_uci=$(uci -q get "qmodem.$config_section.wcdma_band")
                if [ -n "$(printf '%s' "$raw_uci" | tr -d ' \t\r\n')" ]; then
                    eff_bands=$(_sc_sanitize_bands "$raw_uci" 64 ",")
                    if [ -z "$eff_bands" ]; then
                        res="ERROR: band class UMTS unsupported on this modem"
                        return
                    fi
                else
                    eff_bands="23,24,25,26,27,28,49,50,51"
                fi
            fi
            if ! eff_bands=$(_sc_validate_lock_bands "$eff_bands" 64 ",") || [ -z "$eff_bands" ]; then
                res="ERROR: invalid UMTS bands (1-64) specified"
                return
            fi
            # Convert WCDMA band list to hex format using bitmap
            local wcdma_hex=$(convert2hex_lte "$eff_bands")
            wcdma_hex=$(normalize_hex_width "$wcdma_hex" 16)
            res=$(cmd_cnbp_set "$at_port" "$wcdma_hex")
            ;;
        "LTE")
            if [ -z "$eff_bands" ]; then
                raw_uci=$(uci -q get "qmodem.$config_section.lte_band")
                if [ -n "$(printf '%s' "$raw_uci" | tr -d ' \t\r\n')" ]; then
                    eff_bands=$(_sc_sanitize_bands "$raw_uci" 48 ",")
                    if [ -z "$eff_bands" ]; then
                        res="ERROR: band class LTE unsupported on this modem"
                        return
                    fi
                else
                    eff_bands="1,2,3,4,5,7,8,12,13,14,17,18,19,20,25,26,28,29,30,32,34,38,39,40,41,42,43,48"
                fi
            fi
            if ! eff_bands=$(_sc_validate_lock_bands "$eff_bands" 48 ",") || [ -z "$eff_bands" ]; then
                res="ERROR: invalid LTE bands (1-48) specified"
                return
            fi
            # Convert LTE band list to hex format using bitmap
            local lte_bands=$(printf '%s' "$eff_bands" | awk '
                { s = s " " $0 }
                END {
                    n = split(s, tok, "[,/: \t\r\n]+")
                    for (i = 1; i <= n; i++) {
                        if (tok[i] ~ /^[0-9]+$/) {
                            v = tok[i] + 0
                            if (v >= 1 && v <= 32 && !seen[v]++) out = (out == "" ? v : out "," v)
                        }
                    }
                    print out
                }
            ')
            local lte_ext_bands=$(printf '%s' "$eff_bands" | awk '
                { s = s " " $0 }
                END {
                    n = split(s, tok, "[,/: \t\r\n]+")
                    for (i = 1; i <= n; i++) {
                        if (tok[i] ~ /^[0-9]+$/) {
                            v = tok[i] + 0
                            if (v > 32 && v <= 48 && !seen[v]++) out = (out == "" ? v : out "," v)
                        }
                    }
                    print out
                }
            ')
            if [ -z "$lte_bands" ] && [ -z "$lte_ext_bands" ]; then
                res="ERROR: no supported LTE bands (1-48) specified"
                return
            fi
            
            local lte_hex=$(convert2hex_lte "$lte_bands")
            local lte_ext_hex="0x0"
            [ -n "$lte_ext_bands" ] && lte_ext_hex=$(convert2hex_lte_ext "$lte_ext_bands")
            lte_hex=$(normalize_hex_width "$lte_hex" 16)
            lte_ext_hex=$(normalize_hex_width "$lte_ext_hex" 4)
            
            # Get current WCDMA bands first; fail closed if query fails or field 1 is invalid
            local response=$(cmd_cnbp_query "$at_port")
            local cnbp_line=$(printf '%s\n' "$response" | tr -d '\r' | grep '+CNBP:' | head -n1)
            local current_mode=$(printf '%s' "$cnbp_line" | sed 's/.*+CNBP:[[:space:]]*//' | cut -d',' -f1 | tr -d ' \t')
            case "$current_mode" in
                0x[0-9A-Fa-f]*|0X[0-9A-Fa-f]*)
                    local _hex_body="${current_mode#0[xX]}"
                    case "$_hex_body" in ''|*[!0-9A-Fa-f]*) current_mode="" ;; esac
                    ;;
                ''|*[!0-9A-Fa-f]*) current_mode="" ;;
            esac
            if [ -z "$current_mode" ]; then
                res="ERROR: unable to read current SIMCom WCDMA band mask"
                return
            fi
            current_mode=$(normalize_hex_width "$current_mode" 16)
            
            res=$(cmd_cnbp_set "$at_port" "$current_mode,$lte_hex,$lte_ext_hex,0")
            ;;
        *)
            res="ERROR: unsupported band class $band_class"
            return
            ;;
    esac
}

#设置锁频
set_lockband()
{
    m_debug "simcom set lockband info"
    config=$1
    #{"band_class":"UMTS","lock_band":"1,2,3"} or {"band_class":"LTE","lock_band":"1,2,3"}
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
    json_add_string "set_lockband" "$res"
    json_add_string "config" "$config"
    json_add_string "band_class" "$band_class"
    json_add_string "lock_band" "$lock_band"
    json_close_object
}

get_neighborcell_qualcomm(){
    lte_status=$(cmd_ccellcfg_query "$at_port" | grep "+CCELLCFG:")
    if [ ! -z "$lte_status" ]; then
        lte_lock_status="locked"
    else
        lte_lock_status=""
    fi
    lte_lock_freq=$(echo $lte_status | awk -F',' '{print $2}' | sed 's/\r//g')
    lte_lock_pci=$(echo $lte_status | awk -F',' '{print $1}' | sed 's/+CCELLCFG: //g' | sed 's/\r//g')
    nr_status=$(cmd_c5gcellcfg_query "$at_port" | grep "+C5GCELLCFG:")
    nr_lock_status=$(echo "$nr_status" | awk -F': ' '{print $2}' | xargs)
    nr_lock_pci=$(echo "$nr_status" | awk -F',' '{print $2}' | xargs)
    nr_lock_freq=$(echo "$nr_status" | awk -F',' '{print $3}' | xargs)
    nr_lock_scs=$(echo "$nr_status" | awk -F',' '{print $4}' | xargs)
    nr_lock_band=$(echo "$nr_status" | awk -F',' '{print $5}' | xargs)
    if [ -n "$nr_status" ] && [ -n "$nr_lock_status" ] && [ "$nr_lock_status" != "0" ]; then
        nr_lock_status="locked"
    else
        nr_lock_status=""
    fi

    modem_status=$(cmd_cpsi_query "$at_port")
    modem_status_net=$(echo "$modem_status"|grep "+CPSI:"|awk -F',' '{print $1}'|awk -F':' '{print $2}'|xargs)
    modem_status_band=$(echo "$modem_status"|grep "+CPSI:"|awk -F',' '{print $7}'|awk -F'_' '{print $2}'|sed 's/BAND//g'|xargs)
    local nc_file="/tmp/neighborcell_${config_section:-default}"
    : > "$nc_file"
    if [ "$modem_status_net" = "NR5G_SA" ]; then
        scans=$(cmd_cnwsearch_query "$at_port" "nr5g")
        sleep 10
        cmd_cnwsearch_scan "$at_port" "nr5g" 3 > "$nc_file"
    elif [ "$modem_status_net" = "LTE" ]; then
        cmd_cnwsearch_scan "$at_port" "lte" 1 > "$nc_file"
        sleep 5
    fi
    json_add_object "Feature"
    json_add_string "Unlock" "2"
    json_add_string "Lock PCI" "1"
    json_add_string "Reboot Modem" "4"
    json_add_string "Manually Search" "3"
    json_close_object
    json_add_array "NR"
    json_close_array
    json_add_array "LTE"
    json_close_array
    json_add_object "lockcell_status"
    if [ -n "$lte_lock_status" ]; then
        json_add_string "LTE" "$lte_lock_status"
        json_add_string "LTE_Freq" "$lte_lock_freq"
        json_add_string "LTE_PCI" "$lte_lock_pci"
    else
        json_add_string "LTE" "unlock"
    fi
    if [ -n "$nr_lock_status" ]; then
        json_add_string "NR" "$nr_lock_status"
        json_add_string "NR_Freq" "$nr_lock_freq"
        json_add_string "NR_PCI" "$nr_lock_pci"
        json_add_string "NR_SCS" "$nr_lock_scs"
        json_add_string "NR_Band" "$nr_lock_band"
    else
        json_add_string "NR" "unlock"
    fi
    json_close_object
    while read line; do
        if [ -n "$(echo $line | grep "+NR_NGH_CELL:")" ] || [ -n "$(echo $line | grep "+LTE_CELL:")" ]; then
            # CPSI: NR5G_SA,Online,460-01,0x6F4700,29869309958,95,NR5G_BAND78,627264,-800,-110,14
        
            case $line in
                *WCDMA*)
                    type="WCDMA"
                    
                    arfcn=$(echo $line | awk -F',' '{print $4}')
                    pci=$(echo $line | awk -F',' '{print $7}')
                    rscp=$(echo $line | awk -F',' '{print $11}')
                    ecno=$(echo $line | awk -F',' '{print $10}')
                    ;;
                *LTE_CELL*)
                    type="LTE"
                    arfcn=$(echo $line | awk -F',' '{print $6}')
                    pci=$(echo $line | awk -F',' '{print $7}')
                    rsrp=$(echo $line | awk -F',' '{print $8}')
                    rsrq=$(echo $line | awk -F',' '{print $9}')
            band=$(echo $line | awk -F',' '{print $5}')
            mnc=$(echo $line | awk -F',' '{print $2}')
                    ;;
                *NR_NGH_CELL*)
                    type="NR"
                    arfcn=$(echo $line | awk -F',' '{print $1}'| awk -F':' '{print $2}'| xargs)
                    pci=$(echo $line | awk -F',' '{print $2}')
                    rsrp=$(echo $line | awk -F',' '{print $3}')
                    rsrq=$(echo $line | awk -F',' '{print $4}')
            band=$modem_status_band
                    ;;
            esac
            json_select $type
            json_add_object ""
        json_add_string "mnc" "$mnc"
            json_add_string "arfcn" "$arfcn"
            json_add_string "pci" "$pci"
            json_add_string "rscp" "$rscp"
            json_add_string "ecno" "$ecno"
            json_add_string "rsrp" "$rsrp"
            json_add_string "rsrq" "$rsrq"
            json_add_string "band" "$band"
            json_close_object
            json_select ".."
        fi
    done < "$nc_file"
}

get_neighborcell(){
    m_debug  "quectel set lockband info"
    json_add_object "neighborcell"
    case "$platform" in
        "qualcomm")
            get_neighborcell_qualcomm
        ;;
    esac
    qmodem_lockcell_boot_hook_add_json "$config_section"
    json_close_object
}

set_neighborcell(){
    #at_port,func,celltype,arfcn,pci,scs,nrband
    #  "lockpci" "1"
    #  "unlockcell" "2"
    #  "manually search" "3"
    #  "reboot modem" "4"
    json_param=$1
# {\"rat\":1,\"pci\":\"113\",\"arfcn\":\"627264\",\"band\":\"\",\"scs\":0}"
    rat=$(echo $json_param | jq -r '.rat')
    pci=$(echo $json_param | jq -r '.pci')
    arfcn=$(echo $json_param | jq -r '.arfcn')
    band=$(echo $json_param | jq -r '.band')
    scs=$(echo $json_param | jq -r '.scs')
    en_boot_hook=$(echo $json_param | jq -r '.en_boot_hook // empty')
    case $platform in
        "qualcomm")
            lockcell_qualcomm
            ;;
    esac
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

lockcell_qualcomm(){
    if [ -z "$pci" ] && [ -z "$arfcn" ]; then
        res1=$(cmd_c5gcellcfg_unlock "$at_port")
        res2=$(cmd_ccellcfg_unlock "$at_port")
        res=$res1,$res2
        qmodem_lockcell_boot_hook_clear "$config_section"
    else
        lock4g="AT+CCELLCFG=1,$pci,$arfcn;+CNMP=38"
        locknr="AT+C5GCELLCFG=\"pci\",$pci,$arfcn,$scs,$band;+CNMP=71"
        if [ $rat = "1" ]; then
            lockcell_boot_cmd="$locknr"
            res=$(cmd_c5gcellcfg_lock "$at_port" "$pci" "$arfcn" "$scs" "$band")
        else
            lockcell_boot_cmd="$lock4g"
            res=$(cmd_ccellcfg_lock "$at_port" "$pci" "$arfcn")
        fi
        qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lockcell_boot_cmd"
    fi
   
}

unlockcell(){
    res2=$(cmd_c5gcellcfg_unlock "$1")
    res3=$(cmd_ccellcfg_unlock "$1")
}
#UL_bandwidth
# $1:上行带宽数字
get_bandwidth()
{
    local network_type="$1"
    local bandwidth_num="$2"

    local bandwidth
    case $network_type in
        "LTE")
            case $bandwidth_num in
                "0") bandwidth="1.4" ;;
                "1") bandwidth="3" ;;
                "2"|"3"|"4"|"5") bandwidth=$((($bandwidth_num - 1) * 5)) ;;
            esac
        ;;
        "NR")
            case $bandwidth_num in
                "0"|"1"|"2"|"3"|"4"|"5") bandwidth=$((($bandwidth_num + 1) * 5)) ;;
                "6"|"7"|"8"|"9"|"10"|"11"|"12") bandwidth=$((($bandwidth_num - 2) * 10)) ;;
                "13") bandwidth="200" ;;
                "14") bandwidth="400" ;;
            esac
        ;;
    esac
    echo "$bandwidth"
}

#获取NR子载波间隔
# $1:NR子载波间隔数字
get_scs()
{
    local scs
    case $1 in
        "0") scs="15" ;;
        "1") scs="30" ;;
        "2") scs="60" ;;
        "3") scs="120" ;;
        "4") scs="240" ;;
        ''|*[!0-9]*) scs="" ;;
        *) scs=$(awk -v n="$1" 'BEGIN{ print (2^n) * 15 }') ;;
    esac
    echo "$scs"
}

#获取物理信道
# $1:物理信道数字
get_phych()
{
    local phych
    case $1 in
        "0") phych="DPCH" ;;
        "1") phych="FDPCH" ;;
    esac
    echo "$phych"
}

#获取扩频因子
# $1:扩频因子数字
get_sf()
{
    local sf
    case $1 in
        "0"|"1"|"2"|"3"|"4"|"5"|"6"|"7") sf=$(awk "BEGIN{ print 2^$(($1+2)) }") ;;
        "8") sf="UNKNOWN" ;;
    esac
    echo "$sf"
}

#获取插槽格式
# $1:插槽格式数字
get_slot()
{
    local slot=$1
    # case $1 in
        # "0"|"1"|"2"|"3"|"4"|"5"|"6"|"7"|"8"|"9"|"10"|"11"|"12"|"13"|"14"|"15"|"16") slot=$1 ;;
        # "0"|"1"|"2"|"3"|"4"|"5"|"6"|"7"|"8"|"9") slot=$1 ;;
    # esac
    echo "$slot"
}

process_signal_value() {
    local value="$1"
    echo "scale=1; $value / 10" | bc | awk '{printf("%g", $0)}'
}
#小区信息
cell_info()
{
    m_debug  "Quectel cell info"

    response1=$(cmd_cpsi_query "$at_port")
    response2=$(cmd_cnwinfo_query "$at_port")

    local lte=$(echo "$response1" | grep "LTE")
    local nr5g_nsa=$(echo "$response1" | grep "NR5G_NSA")
    local CNWINFO=$(echo "$response2" | grep "+CNWINFO:")
    if [ -n "$lte" ] && [ -n "$nr5g_nsa" ] ; then
        #EN-DC模式
        network_mode="EN-DC Mode"
        #LTE
        # +CPSI: LTE,Online,460-01,0x7496,251941991,203,EUTRAN-BAND8,3740,3,3,-92,-672,-418,14
        # +CPSI: LTE,<OperationMode>[,<MCC>-<MNC>,<TAC>,<SCellID>,<PCellID>,<FrequencyBand>,<earfcn>,<dlbw>,<ulbw>,<RSRQ>,<RSRP>,<RSSI>,<RSSNR>]
        endc_lte_duplex_mode=""
        endc_lte_mcc=$(echo "$lte" | awk -F',' '{print $3}' | awk -F'-' '{print $1}')
        endc_lte_mnc=$(echo "$lte" | awk -F',' '{print $3}' | awk -F'-' '{print $2}')
        endc_lte_cell_id=$(echo "$lte" | awk -F',' '{print $5}')
        endc_lte_physical_cell_id=$(echo "$lte" | awk -F',' '{print $6}')
        endc_lte_earfcn=$(echo "$lte" | awk -F',' '{print $8}')
        endc_lte_freq_band_ind_num=$(echo "$lte" | awk -F',' '{print $7}')
        endc_lte_freq_band_ind=$(get_band $endc_lte_freq_band_ind_num)
        ul_bandwidth_num=$(echo "$lte" | awk -F',' '{print $10}')
        endc_lte_ul_bandwidth=$(get_bandwidth "LTE" $ul_bandwidth_num)
        dl_bandwidth_num=$(echo "$lte" | awk -F',' '{print $9}')
        endc_lte_dl_bandwidth=$(get_bandwidth "LTE" $dl_bandwidth_num)
        endc_lte_tac=$(echo "$lte" | awk -F',' '{print $4}')
        endc_lte_rsrp=$(echo "$lte" | awk -F',' '{print $12}')
        endc_lte_rsrp=$(process_signal_value $endc_lte_rsrp)
        endc_lte_rsrq=$(echo "$lte" | awk -F',' '{print $11}')
        endc_lte_rsrq=$(process_signal_value $endc_lte_rsrq)
        endc_lte_rssi=$(echo "$lte" | awk -F',' '{print $13}')
        endc_lte_rssi=$(process_signal_value $endc_lte_rssi)
        endc_lte_sinr=$(echo "$lte" | awk -F',' '{print $14}')
        endc_lte_cql=$(echo "$CNWINFO" | awk -F',' '{print $8}')
        endc_lte_tx_power=""
        endc_lte_srxlev=""
        #NR5G-NSA
        # +CPSI: NR5G_NSA,[<PCellID>,<FrequencyBand>,<earfcn/ssb>,<RSRP>,<RSRQ>,<SNR>,<scs>,<NR_dl_bw>]
        endc_nr_mcc=""
        endc_nr_mnc=""
        endc_nr_physical_cell_id=$(echo "$nr5g_nsa" | awk -F',' '{print $2}')
        endc_nr_rsrp=$(echo "$nr5g_nsa" | awk -F',' '{print $5}')
        endc_nr_rsrp=$(process_signal_value $endc_nr_rsrp)
        endc_nr_sinr=$(echo "$nr5g_nsa" | awk -F',' '{print $7}')
        endc_nr_sinr=$(process_signal_value $endc_nr_sinr)
        endc_nr_rsrq=$(echo "$nr5g_nsa" | awk -F',' '{print $6}')
        endc_nr_rsrq=$(process_signal_value $endc_nr_rsrq)
        endc_nr_arfcn=$(echo "$nr5g_nsa" | awk -F',' '{print $4}')
        endc_nr_band_num=$(echo "$nr5g_nsa" | awk -F',' '{print $3}')
        endc_nr_band=$(get_band $endc_nr_band_num)
        nr_dl_bandwidth_num=$(echo "$nr5g_nsa" | awk -F',' '{print $9}')
        endc_nr_dl_bandwidth=$(get_bandwidth "NR" $nr_dl_bandwidth_num)
        scs_num=$(echo "$nr5g_nsa" | awk -F',' '{print $8}' | sed 's/\r//g')
        endc_nr_scs=$(get_scs $scs_num)
    else
        #SA，LTE，WCDMA模式
        #+CPSI: NR5G_SA,<OperationMode>[,<MCC>-<MNC>,<TAC>,<SCellID>,<PCellID>,<FrequencyBand>,<earfcn>,<RSRP>,<RSRQ>,<SNR>]
        response=$(echo "$response1" | grep "+CPSI:")
        local rat=$(echo "$response" | awk -F',' '{print $1}' | sed 's/+CPSI: //g')
        case $rat in
            "NR5G_SA")
                network_mode="NR5G-SA Mode"
                nr_duplex_mode=""
                nr_mcc=$(echo "$response" | awk -F',' '{print $3}' | awk -F'-' '{print $1}')
                nr_mnc=$(echo "$response" | awk -F',' '{print $3}' | awk -F'-' '{print $2}')
                nr_cell_id=$(echo "$response" | awk -F',' '{print $5}')
                nr_physical_cell_id=$(echo "$response" | awk -F',' '{print $6}')
                nr_tac=$(echo "$response" | awk -F',' '{print $4}')
                nr_arfcn=$(echo "$response" | awk -F',' '{print $8}')
                nr_band_num=$(echo "$response" | awk -F',' '{print $7}')
                nr_band=$(get_band $nr_band_num)
                nr_dl_bandwidth=$(echo $CNWINFO | awk -F',' '{print $11}')
                nr_rsrp=$(echo "$response" | awk -F',' '{print $9}')
                nr_rsrp=$(process_signal_value $nr_rsrp)
                nr_rsrq=$(echo "$response" | awk -F',' '{print $10}')
                nr_rsrq=$(process_signal_value $nr_rsrq)
                nr_sinr=$(echo "$response" | awk -F',' '{print $11}')
                nr_scs_num=""
                nr_scs=$(get_scs $nr_scs_num)
                nr_rxlev=$(echo "$CNWINFO" | awk -F',' '{print $5}')
                nr_cql=$(echo "$CNWINFO" | awk -F',' '{print $14}')
                nr_dlmod=$(echo "$CNWINFO" | awk -F',' '{print $8}')
                nr_ulmod=$(echo "$CNWINFO" | awk -F',' '{print $9}')
                nr_tx_power=$(echo "$CNWINFO" | awk -F',' '{print $12}')
                nr_rssi=$(echo "$CNWINFO" | awk -F',' '{print $13}')
                nr_rssi=$(process_signal_value $nr_rssi)
            ;;
            "LTE")
                # +CPSI: LTE,Online,460-01,0x7496,251941991,203,EUTRAN-BAND8,3740,3,3,-92,-672,-418,14
                # +CPSI: LTE,<OperationMode>[,<MCC>-<MNC>,<TAC>,<SCellID>,<PCellID>,<FrequencyBand>,<earfcn>,<dlbw>,<ulbw>,<RSRQ>,<RSRP>,<RSSI>,<RSSNR>]
                network_mode="LTE Mode"
                lte_mcc=$(echo "$response" | awk -F',' '{print $3}' | awk -F'-' '{print $1}')
                lte_mnc=$(echo "$response" | awk -F',' '{print $3}' | awk -F'-' '{print $2}')
                lte_cell_id=$(echo "$response" | awk -F',' '{print $5}')
                lte_physical_cell_id=$(echo "$response" | awk -F',' '{print $6}')
                lte_earfcn=$(echo "$response" | awk -F',' '{print $8}')
                lte_freq_band_ind_num=$(echo "$response" | awk -F',' '{print $7}')
                lte_freq_band_ind=$(get_band $lte_freq_band_ind_num)
                ul_bandwidth_num=$(echo "$response" | awk -F',' '{print $10}')
                lte_ul_bandwidth=$(get_bandwidth "LTE" $ul_bandwidth_num)
                dl_bandwidth_num=$(echo "$response" | awk -F',' '{print $9}')
                lte_dl_bandwidth=$(get_bandwidth "LTE" $dl_bandwidth_num)
                lte_tac=$(echo "$response" | awk -F',' '{print $4}')
                lte_rsrp=$(echo "$response" | awk -F',' '{print $12}')
                lte_rsrp=$(process_signal_value $lte_rsrp)
                lte_rsrq=$(echo "$response" | awk -F',' '{print $11}')
                lte_rsrq=$(process_signal_value $lte_rsrq)
                lte_rssi=$(echo "$response" | awk -F',' '{print $13}')
                lte_rssi=$(process_signal_value $lte_rssi)
                lte_sinr=$(echo "$response" | awk -F',' '{print $14}')
                lte_cql=$(echo "$CNWINFO" | awk -F',' '{print $8}')
                lte_tx_power=$(echo "$CNWINFO" | awk -F',' '{print $9}')
                lte_srxlev=$(echo "$CNWINFO" | awk -F',' '{print $4}')
            ;;
            "WCDMA")
                # +CPSI: <SystemMode>,<OperationMode>,<MCC>-<MNC>,<LAC>,<Cell ID>,<FrequencyBand>,<PSC>,<Freq>,<SSC>,<EC/IO>,<RSCP>,<Qual>,<RxLev>,<TXPWR>
                # +CPSI: WCDMA,Online,460-01,0xA809,11122855,WCDMAIMT2000,279,10663,0,1.5,62,33,52,500
                network_mode="WCDMA Mode"
                wcdma_mcc=$(echo "$response" | awk -F',' '{print $3}' | awk -F'-' '{print $1}')
                wcdma_mnc=$(echo "$response" | awk -F',' '{print $3}' | awk -F'-' '{print $2}')
                wcdma_lac=$(echo "$response" | awk -F',' '{print $4}')
                wcdma_cell_id=$(echo "$response" | awk -F',' '{print $5}')
                wcdma_uarfcn=$(echo "$response" | awk -F',' '{print $8}')
                wcdma_psc=$(echo "$response" | awk -F',' '{print $7}')
                wcdma_rscp=$(echo "$response" | awk -F',' '{print $11}')
                wcdma_rscp=$(process_signal_value $wcdma_rscp)
                wcdma_ecio=$(echo "$response" | awk -F',' '{print $10}')
                wcdma_tx_power=$(echo "$response" | awk -F',' '{print $14}')
                wcdma_rxlev=$(echo "$CNWINFO" | awk -F',' '{print $13}')
            ;;
        esac
    fi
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
        add_plain_info_entry "DL Bandwidth" "$nr_dl_bandwidth" "DL Bandwidth"
        add_plain_info_entry "CQI" "$nr_cql" "Channel Quality Indicator"
        add_plain_info_entry "TX Power" "$nr_tx_power" "TX Power"
        add_plain_info_entry "DL/UL MOD" "$nr_dlmod / $nr_ulmod" "DL/UL MOD"
        add_bar_info_entry "RSRP" "$nr_rsrp" "Reference Signal Received Power" -140 -44 dBm
        add_bar_info_entry "RSRQ" "$nr_rsrq" "Reference Signal Received Quality" -19.5 -3 dB
        add_bar_info_entry "RSSI" "$nr_rssi" "Received Signal Strength Indicator" -120 -20 dBm
        add_bar_info_entry "SINR" "$nr_sinr" "Signal to Interference plus Noise Ratio" 0 30 dB
        add_plain_info_entry "RxLev" "$nr_rxlev" "Received Signal Level"
        add_plain_info_entry "SCS" "$nr_scs" "SCS"
        add_plain_info_entry "Srxlev" "$nr_srxlev" "Serving Cell Receive Level"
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
        add_plain_info_entry "TAC" "$endc_lte_tac" "Tracking Area Code"
        add_bar_info_entry "RSRP" "$endc_lte_rsrp" "Reference Signal Received Power" -140 -44 dBm
        add_bar_info_entry "RSRQ" "$endc_lte_rsrq" "Reference Signal Received Quality" -19.5 -3 dB
        add_bar_info_entry "RSSI" "$endc_lte_rssi" "Received Signal Strength Indicator" -120 -20 dBm
        add_bar_info_entry "SINR" "$endc_lte_sinr" "Signal to Interference plus Noise Ratio" 0 30 dB
        add_plain_info_entry "RxLev" "$endc_lte_rxlev" "Received Signal Level"
        add_plain_info_entry "RSSNR" "$endc_lte_rssnr" "Radio Signal Strength Noise Ratio"
        add_plain_info_entry "CQI" "$endc_lte_cql" "Channel Quality Indicator"
        add_plain_info_entry "TX Power" "$endc_lte_tx_power" "TX Power"
        add_plain_info_entry "Srxlev" "$endc_lte_srxlev" "Serving Cell Receive Level"
        add_plain_info_entry NR5G-NSA "NR5G-NSA" ""
        add_plain_info_entry "MCC" "$endc_nr_mcc" "Mobile Country Code"
        add_plain_info_entry "MNC" "$endc_nr_mnc" "Mobile Network Code"
        add_plain_info_entry "Physical Cell ID" "$endc_nr_physical_cell_id" "Physical Cell ID"
        add_plain_info_entry "ARFCN" "$endc_nr_arfcn" "Absolute Radio-Frequency Channel Number"
        add_plain_info_entry "Band" "$endc_nr_band" "Band"
        add_plain_info_entry "DL Bandwidth" "$endc_nr_dl_bandwidth" "DL Bandwidth"
        add_bar_info_entry "RSRP" "$endc_nr_rsrp" "Reference Signal Received Power" -140 -44 dBm
        add_bar_info_entry "RSRQ" "$endc_nr_rsrq" "Reference Signal Received Quality" -19.5 -3 dB
        add_bar_info_entry "SINR" "$endc_nr_sinr" "Signal to Interference plus Noise Ratio" 0 30 dB
        add_plain_info_entry "SCS" "$endc_nr_scs" "SCS"
        ;;
    "LTE Mode")
        add_plain_info_entry "MCC" "$lte_mcc" "Mobile Country Code"
        add_plain_info_entry "MNC" "$lte_mnc" "Mobile Network Code"
        add_plain_info_entry "Duplex Mode" "$lte_duplex_mode" "Duplex Mode"
        add_plain_info_entry "Cell ID" "$lte_cell_id" "Cell ID"
        add_plain_info_entry "Physical Cell ID" "$lte_physical_cell_id" "Physical Cell ID"
        add_plain_info_entry "EARFCN" "$lte_earfcn" "E-UTRA Absolute Radio Frequency Channel Number"
        add_plain_info_entry "Freq band indicator" "$lte_freq_band_ind" "Freq band indicator"
        add_plain_info_entry "UL Bandwidth" "$lte_ul_bandwidth" "UL Bandwidth"
        add_plain_info_entry "DL Bandwidth" "$lte_dl_bandwidth" "DL Bandwidth"
        add_plain_info_entry "TAC" "$lte_tac" "Tracking Area Code"
        add_bar_info_entry "RSRP" "$lte_rsrp" "Reference Signal Received Power" -140 -44 dBm
        add_bar_info_entry "RSRQ" "$lte_rsrq" "Reference Signal Received Quality" -19.5 -3 dB
        add_bar_info_entry "RSSI" "$lte_rssi" "Received Signal Strength Indicator" -120 -22 dBm
        add_bar_info_entry "SINR" "$lte_sinr" "Signal to Interference plus Noise Ratio" 0 30 dB
        add_plain_info_entry "CQI" "$lte_cql" "Channel Quality Indicator"
        add_plain_info_entry "TX Power" "$lte_tx_power" "TX Power"
        add_plain_info_entry "Srxlev" "$lte_srxlev" "Serving Cell Receive Level"
        ;;
    "WCDMA Mode")
        add_plain_info_entry "MCC" "$wcdma_mcc" "Mobile Country Code"
        add_plain_info_entry "MNC" "$wcdma_mnc" "Mobile Network Code"
        add_plain_info_entry "LAC" "$wcdma_lac" "Location Area Code"
        add_plain_info_entry "Cell ID" "$wcdma_cell_id" "Cell ID"
        add_plain_info_entry "UARFCN" "$wcdma_uarfcn" "Uplink Absolute Radio Frequency Channel Number"
        add_plain_info_entry "PSC" "$wcdma_psc" "Primary Scrambling Code"
        add_bar_info_entry "RSCP" "$wcdma_rscp" "Received Signal Code Power" -120 -24 dBm
        add_bar_info_entry "EC/IO" "$wcdma_ecio" "Ec/Io" -30 -5 dB
        add_plain_info_entry "Tx Power" "$wcdma_tx_power" "Tx Power"
        add_plain_info_entry "RxLev" "$wcdma_rxlev" "Received Signal Level"
        ;;
    esac
}

vendor_get_disabled_features(){
    case $platform in
        "lte")
            json_add_string "" "NeighborCell"
            ;;
    esac
}
