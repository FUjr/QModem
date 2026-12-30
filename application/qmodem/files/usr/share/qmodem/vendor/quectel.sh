#!/bin/sh
# Copyright (C) 2023 Siriling <siriling@qq.com>
# Copyright (C) 2025 Fujr <fjrcn@outlook.com>
_Vendor="quectel"
_Author="Siriling,Fujr"
_Maintainer="Fujr <fjrcn@outlook.com>"
source "${QMODEM_HOME:-/usr/share/qmodem}/generic.sh"
source "${QMODEM_HOME:-/usr/share/qmodem}/cmds/quectel.sh"
debug_subject="quectel_ctrl"

get_5g_lan()
{
    local response enabled
    response=$(cmd_qcfg_5glan_query "$at_port")
    enabled=$(printf '%s\n' "$response" | tr -d '\r' | sed -n 's/.*+QCFG: *"5glan",1,\([01]\).*/\1/p' | head -n 1)

    if [ -n "$enabled" ]; then
        json_add_boolean supported 1
        json_add_boolean enabled "$enabled"
    elif ! qmodem_at_ok "$response" || printf '%s\n' "$response" | grep -qiE '(^|[[:space:]])(ERROR|\+CM[ES] ERROR)'; then
        json_add_boolean supported 0
        json_add_string error "5G LAN is not supported by this modem"
    else
        json_add_boolean supported 1
        json_add_string error "Unable to read 5G LAN state"
    fi
}

set_5g_lan()
{
    local enabled="$1" response ret

    case "$enabled" in
        0|1) ;;
        *)
            json_add_boolean supported 1
            json_add_string error "Invalid 5G LAN state"
            return 1
            ;;
    esac

    response=$(cmd_qcfg_5glan_set "$at_port" "$enabled")
    ret=$?
    if [ "$ret" -ne 0 ] || ! qmodem_at_ok "$response"; then
        if printf '%s\n' "$response" | grep -qiE 'not supported|operation not supported'; then
            json_add_boolean supported 0
        else
            json_add_boolean supported 1
        fi
        json_add_string response "$response"
        json_add_string error "The modem rejected the 5G LAN setting"
        return 1
    fi

    json_add_boolean supported 1
    json_add_string response "$response"
    json_add_boolean enabled "$enabled"
}
#return raw data
get_imei(){
    imei=$(cmd_cgsn "$at_port" | grep -o "[0-9]\{15\}")
    json_add_string "imei" "$imei"
}

#return raw data
set_imei(){
    local imei="$1"
    res=$(cmd_egmr_set_imei "$at_port" "$imei")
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
    local mode_num=$(cmd_qcfg_usbnet_query "$at_port" | grep "+QCFG:" | sed 's/+QCFG: "usbnet",//g' | sed 's/\r//g')
    local mode
    case "$platform" in
        "qualcomm")
            case "$mode_num" in
                "0") mode="qmi" ;;
                # "0") mode="gobinet" ;;
                "1") mode="ecm" ;;
                "2") mode="mbim" ;;
                "3") mode="rndis" ;;
                "5") mode="ncm" ;;
                *) mode="${mode_num}" ;;
            esac
        ;;
        "unisoc")
            case "$mode_num" in
                "1") mode="ecm" ;;
                "2") mode="mbim" ;;
                "3") mode="rndis" ;;
                "5") mode="ncm" ;;
                *) mode="${mode_num}" ;;
            esac
        ;;
        "hisilicon")
            case "$mode_num" in
                "1") mode="ecm" ;;
                "3") mode="rndis" ;;
                "4") mode="ncm" ;;
                "5") mode="ncm" ;;
                *) mode="ncm" ;;
            esac
        ;;
        "lte12"|\
        "lte")
            case "$mode_num" in
                "0") mode="qmi" ;;
                # "0") mode="gobinet" ;;
                "1") mode="ecm" ;;
                "2") mode="mbim" ;;
                "3") mode="rndis" ;;
                "5") mode="ncm" ;;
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

#设置拨号模式
set_mode()
{
    #获取拨号模式配置
    local mode=$1
    case "$platform" in
        "qualcomm")
            case "$mode" in
                "qmi") mode_num="0" ;;
                # "gobinet")  mode_num="0" ;;
                "ecm") mode_num="1" ;;
                "mbim") mode_num="2" ;;
                "rndis") mode_num="3" ;;
                "ncm") mode_num="5" ;;
                *) mode_num="0" ;;
            esac
        ;;
        "unisoc")
            case "$mode" in
                "ecm") mode_num="1" ;;
                "mbim") mode_num="2" ;;
                "rndis") mode_num="3" ;;
                "ncm") mode_num="5" ;;
                *) mode_num="0" ;;
            esac
        ;;
        "hisilicon")
            case "$mode" in
                "ecm") mode_num="1" ;;
                "rndis") mode_num="3" ;;
                "ncm") mode_num="5" ;;
                *) mode_num="5" ;;
            esac
        ;;
        "lte12"|\
        "lte")
            case "$mode" in
                "qmi") mode_num="0" ;;
                # "gobinet")  mode_num="0" ;;
                "ecm") mode_num="1" ;;
                "mbim") mode_num="2" ;;
                "rndis") mode_num="3" ;;
                "ncm") mode_num="5" ;;
                *) mode_num="0" ;;
            esac
        ;;
        *)
            mode_num="0"
        ;;

    esac

    #设置模组
    res=$(cmd_qcfg_usbnet_set "$at_port" "$mode_num")
    qmodem_select_result
    json_add_string "set_mode" "$res"
    json_close_object
}

#获取网络偏好
# $1:AT串口
get_network_prefer()
{
    case "$platform" in
        "lte12"|\
        "qualcomm")
            get_network_prefer_nr
        ;;
        "unisoc")
            get_network_prefer_nr
        ;;
        "hisilicon")
            get_network_prefer_nr
        ;;
        "lte")
            get_network_prefer_lte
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
        "unisoc")
            json_add_string 5G $network_prefer_5g
        ;;
        "hisilicon")
            json_add_string 5G $network_prefer_5g
        ;;
    esac
    json_close_object
    
}

get_network_prefer_lte()
{
    response=$(cmd_qcfg_nwscanmode_query "$at_port" | grep "+QCFG:" | awk -F'",' '{print $2}' | sed 's/\r//g' |grep -o "[0-9]")
    network_prefer_3g="0";
    network_prefer_4g="0";
    case "$response" in
        "0") network_prefer_3g="1"; network_prefer_4g="1" ;;
        "2") network_prefer_3g="1" ;;
        "3") network_prefer_4g="1" ;;
    esac
}

get_network_prefer_nr()
{
    local response=$(cmd_qnwprefcfg_mode_pref_query "$at_port" | grep "+QNWPREFCFG:" | awk -F',' '{print $2}' | sed 's/\r//g')
    
    network_prefer_3g="0";
    network_prefer_4g="0";
    network_prefer_5g="0";

    #匹配不同的网络类型
    local auto=$(echo "${response}" | grep "AUTO")
    if [ -n "$auto" ]; then
        network_prefer_3g="1"
        network_prefer_4g="1"
        network_prefer_5g="1"
    else
        local wcdma=$(echo "${response}" | grep "WCDMA")
        local lte=$(echo "${response}" | grep "LTE")
        local nr=$(echo "${response}" | grep "NR5G")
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

    local res=""
    case "$platform" in
        "lte12"|\
        "qualcomm")
            set_network_prefer_nr "$at_port" "$network_prefer"
        ;;
        "unisoc")
            set_network_prefer_nr "$at_port" "$network_prefer"
        ;;
        "lte")
            set_network_prefer_lte "$at_port" "$network_prefer"
        ;;
        *)
            set_network_prefer_nr "$at_port" "$network_prefer"
        ;;
    esac
    qmodem_select_result
    if qmodem_at_ok "$res"; then
        json_add_boolean "success" 1
        json_add_string "status" "OK"
    else
        json_add_boolean "success" 0
        json_add_string "status" "error"
    fi
    json_add_string "set_network_prefer" "$res"
    json_close_object
}

set_network_prefer_lte()
{
    case "$length" in
        "1")
            if [ "$network_prefer_3g" = "true" ]; then
                network_prefer_config="2"
            elif [ "$network_prefer_4g" = "true" ]; then
                network_prefer_config="3"
            fi
        ;;
        "2")
            network_prefer_config="0"
    esac

    #设置模组
    res=$(cmd_qcfg_nwscanmode_set "$at_port" "$network_prefer_config" 2>&1)

}


set_network_prefer_nr()
{
    case "$length" in
        "1")
            if [ "$network_prefer_3g" = "true" ]; then
                network_prefer_config="WCDMA"
            elif [ "$network_prefer_4g" = "true" ]; then
                network_prefer_config="LTE"
            elif [ "$network_prefer_5g" = "true" ]; then
                network_prefer_config="NR5G"
            fi
        ;;
        "2")
            if [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_4g" = "true" ]; then
                network_prefer_config="WCDMA:LTE"
            elif [ "$network_prefer_3g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                network_prefer_config="WCDMA:NR5G"
            elif [ "$network_prefer_4g" = "true" ] && [ "$network_prefer_5g" = "true" ]; then
                network_prefer_config="LTE:NR5G"
            fi
        ;;
        "3") network_prefer_config="AUTO" ;;
        *) network_prefer_config="AUTO" ;;
    esac

    #设置模组
    res=$(cmd_qnwprefcfg_mode_pref_set "$at_port" "$network_prefer_config" 2>&1)
}

#获取电压
# $1:AT串口
get_voltage()
{
	local voltage=$(cmd_cbc "$at_port" | grep "+CBC:" | awk -F',' '{print $3}' | sed 's/\r//g')
    [ -n "$voltage" ] && {
        add_plain_info_entry "voltage" "$voltage mV" "Voltage" 
    }
}

#获取温度
#return raw data
get_temperature()
{
    # Temperature: structured +QTEMP:"<sensor>","<val>" and single-line +QTEMP: v1,v2,v3 parsing
    local qtemp parsed peak_val sensors_summary deg
    deg=$(printf '\302\260')
    qtemp=$(cmd_qtemp "$at_port" 2>/dev/null | tr -d '\r' | grep '+QTEMP:')
    parsed=$(printf '%s\n' "$qtemp" | awk -v deg="$deg" '
        function record_val(name, raw, v, lname) {
            gsub(/^[ \t"]+|[ \t"]+$/, "", name)
            gsub(/^[ \t"]+|[ \t"]+$/, "", raw)
            if (raw !~ /^-?[0-9]+(\.[0-9]+)?$/) return
            v = raw + 0
            if (v <= -50 || v == 0 || v >= 130) return
            if (!has_any || v > all_max) { all_max = v; has_any = 1 }
            lname = tolower(name)
            if (lname ~ /ambient/) {
                # exclude ambient from core peak
            } else if (lname ~ /pa|qfe|sdr/) {
                if (!has_pa || v > pa_max) { pa_max = v; has_pa = 1 }
                if (!has_core || v > core_max) { core_max = v; has_core = 1 }
            } else if (lname ~ /cpuss|cpu|aoss|soc/) {
                if (!has_cpu || v > cpu_max) { cpu_max = v; has_cpu = 1 }
                if (!has_core || v > core_max) { core_max = v; has_core = 1 }
            } else if (lname ~ /mdmss|modem/) {
                if (!has_modem || v > modem_max) { modem_max = v; has_modem = 1 }
                if (!has_core || v > core_max) { core_max = v; has_core = 1 }
            }
        }
        /\+QTEMP:/ {
            line = $0
            sub(/^[^:]*:[ \t]*/, "", line)
            n = split(line, parts, ",")
            if (line ~ /"/ && n >= 2) {
                record_val(parts[1], parts[2])
            } else {
                for (i = 1; i <= n; i++) record_val("s" i, parts[i])
            }
        }
        END {
            peak = has_core ? core_max : (has_any ? all_max : "")
            summary = ""
            if (has_modem) summary = summary (summary ? " / " : "") "Modem " modem_max
            if (has_cpu)   summary = summary (summary ? " / " : "") "CPU " cpu_max
            if (has_pa)    summary = summary (summary ? " / " : "") "PA " pa_max
            if (summary != "") summary = summary " " deg "C"
            print peak "|" summary
        }
    ')
    peak_val=${parsed%%|*}
    sensors_summary=${parsed#*|}
    local temp=""
    if [ -n "$peak_val" ]; then
        temp="${peak_val}${deg}C"
    fi
    add_plain_info_entry "temperature" "$temp" "Temperature"
    if [ -n "$sensors_summary" ]; then
        add_plain_info_entry "Thermal Sensors" "$sensors_summary" "Thermal Sensors"
    fi
}



# Static telemetry cache (300s TTL, invalidated when sim_slot or at_port changes)
_quectel_static_cache_file()
{
    printf '%s/%s_dir/quectel_static.cache' "${QMODEM_RUN:-/var/run/qmodem}" "${config_section:-default}"
}

_quectel_static_cache_get()
{
    local key="$1" slot="${2:-}" cf now mtime ckey
    cf=$(_quectel_static_cache_file)
    [ -r "$cf" ] || return 1
    now=$(date +%s)
    mtime=$(stat -c %Y "$cf" 2>/dev/null || echo 0)
    case "$mtime" in ''|*[!0-9]*) return 1 ;; esac
    [ $((now - mtime)) -lt 300 ] || return 1
    ckey="2|${slot}|${at_port}"
    [ "$(sed -n 's/^__KEY=//p' "$cf" | head -n 1)" = "$ckey" ] || return 1
    awk -v k="${key}=" 'index($0, k) == 1 { print substr($0, length(k) + 1); found=1; exit } END { exit !found }' "$cf"
}

_quectel_static_cache_set()
{
    local key="$1" val="$2" slot="${3:-}" cf dir ckey tmp
    cf=$(_quectel_static_cache_file)
    dir=$(dirname "$cf")
    mkdir -p "$dir" 2>/dev/null || return 1
    ckey="2|${slot}|${at_port}"
    tmp="${cf}.tmp.$$"
    {
        printf '__KEY=%s\n' "$ckey"
        if [ -r "$cf" ] && [ "$(sed -n 's/^__KEY=//p' "$cf" | head -n 1)" = "$ckey" ]; then
            awk -v k="${key}=" '$0 !~ "^__KEY=" && index($0, k) != 1 { print }' "$cf"
        fi
        printf '%s=%s\n' "$key" "$val"
    } > "$tmp" && mv -f "$tmp" "$cf" || { rm -f "$tmp"; return 1; }
}

_quectel_parse_usbspeed()
{
    local raw="$1" code
    code=$(printf '%s\n' "$raw" | tr -d '\r' | sed -n 's/.*+QCFG: *"usbspeed","\?\([^", ]*\)"\?.*/\1/p' | head -n 1)
    case "$code" in
        312) echo "USB 3.1 Gen2 (10 Gbps)" ;;
        311|310|30) echo "USB 3.x SuperSpeed (5 Gbps)" ;;
        20|2) echo "USB 2.0 High-Speed (480 Mbps)" ;;
        11|10|1) echo "USB 1.1 Full-Speed (12 Mbps)" ;;
        "") return 1 ;;
        *) echo "Code $code" ;;
    esac
}

_quectel_format_uptime()
{
    local raw="$1" line parsed secs d h m s
    line=$(printf '%s\n' "$raw" | tr -d '\r' | awk '/\+QUPTIME:/ { print; exit }')
    [ -n "$line" ] || return 1
    if printf '%s\n' "$line" | grep -qiE '[[:space:]]up[[:space:]]+'; then
        parsed=$(printf '%s\n' "$line" | awk '
            {
                s = $0
                sub(/^[^:]*:[ \t]*/, "", s)
                low = tolower(s)
                pos = index(low, " up ")
                if (pos == 0) exit 1
                seg = substr(s, pos + 4)
                lpos = index(tolower(seg), ", load")
                if (lpos > 0) seg = substr(seg, 1, lpos - 1)
                gsub(/^[ \t]+|[ \t,]+$/, "", seg)
                d = 0; h = 0; m = 0; matched = 0
                if (match(tolower(seg), /[0-9]+[ \t]*day/)) {
                    tmp = substr(seg, RSTART, RLENGTH)
                    sub(/[^0-9].*$/, "", tmp)
                    d = tmp + 0
                    matched = 1
                }
                if (match(seg, /[0-9]+:[0-9]+/)) {
                    hm = substr(seg, RSTART, RLENGTH)
                    split(hm, a, ":")
                    h = a[1] + 0
                    m = a[2] + 0
                    matched = 1
                } else if (match(tolower(seg), /[0-9]+[ \t]*min/)) {
                    tmp = substr(seg, RSTART, RLENGTH)
                    sub(/[^0-9].*$/, "", tmp)
                    m = tmp + 0
                    matched = 1
                }
                if (!matched) exit 1
                if (d > 0) printf "%dd %dh %dm", d, h, m
                else if (h > 0) printf "%dh %dm", h, m
                else printf "%dm", m
            }')
        if [ -n "$parsed" ]; then
            printf '%s' "$parsed"
            return 0
        fi
    fi
    secs=$(printf '%s\n' "$line" | awk -F'[:, ]+' '/\+QUPTIME:/ {for(i=2;i<=NF;i++) if($i~/^[0-9]+$/){print $i; exit}}')
    case "$secs" in ''|*[!0-9]*) return 1 ;; esac
    d=$((secs / 86400))
    h=$(((secs % 86400) / 3600))
    m=$(((secs % 3600) / 60))
    s=$((secs % 60))
    if [ "$d" -gt 0 ]; then
        printf '%dd %dh %dm' "$d" "$h" "$m"
    elif [ "$h" -gt 0 ]; then
        printf '%dh %dm %ds' "$h" "$m" "$s"
    else
        printf '%dm %ds' "$m" "$s"
    fi
}

_quectel_parse_active_mbn()
{
    printf '%s\n' "$1" | tr -d '\r' | awk -F',' '
        /\+QMBNCFG:/ {
            if (NF >= 5 && $5 ~ /"/) {
                if ($3 ~ /^[ \t]*1[ \t]*$/ && $4 ~ /^[ \t]*1[ \t]*$/) {
                    name = $5
                    gsub(/^[ \t"]+|[ \t"]+$/, "", name)
                    if (name != "") { print name; exit }
                }
            } else if (NF >= 4 && $4 ~ /"/ && $2 ~ /^[ \t]*1[ \t]*$/ && $3 ~ /^[ \t]*1[ \t]*$/) {
                name = $4
                gsub(/^[ \t"]+|[ \t"]+$/, "", name)
                if (name != "") { print name; exit }
            }
        }'
}

_quectel_parse_rrc_state()
{
    # Handles both 3-col (+QNWCFG: "rrc_state",<state>) and 4-col (+QNWCFG: "rrc_state",<mode>,"<rat>",<state> or <rat>,<state>)
    printf '%s\n' "$1" | tr -d '\r' | awk -F',' '
        /\+QNWCFG:.*"rrc_state"/ {
            rat = ""
            st = ""
            if (NF >= 4) {
                if ($3 ~ /"/) {
                    rat = $3; gsub(/^[ \t"]+|[ \t"]+$/, "", rat)
                    st = $4
                } else {
                    rat = $2; gsub(/^[ \t"]+|[ \t"]+$/, "", rat)
                    st = $3
                }
            } else if (NF == 3) {
                if ($2 ~ /"/) {
                    rat = $2; gsub(/^[ \t"]+|[ \t"]+$/, "", rat)
                    st = $3
                } else {
                    st = $2
                }
            } else if (NF == 2) {
                st = $2
            }
            gsub(/^[ \t"]+|[ \t"]+$/, "", st)
            if (st == "0") label = "Idle"
            else if (st == "1") label = "Connected"
            else if (st == "2") label = "Inactive"
            else if (st != "") label = "State " st
            else next
            print (rat != "" && rat != "rrc_state") ? rat " " label : label
            exit
        }'
}

_quectel_parse_ims()
{
    printf '%s\n' "$1" | tr -d '\r' | awk -F',' '
        /\+QCFG:.*"ims"/ {
            m = $2; cap = (NF >= 3 ? $3 : "")
            gsub(/^[ \t"]+|[ \t"]+$/, "", m)
            gsub(/^[ \t"]+|[ \t"]+$/, "", cap)
            if (m == "0") print "Disabled"
            else if (m == "1" && cap == "1") print "Enabled (VoLTE Ready)"
            else if (m == "1") print "Enabled"
            else if (m == "2") print "Auto"
            else if (m != "") print "Mode " m
            exit
        }'
}

_quectel_parse_ue_usage()
{
    printf '%s\n' "$1" | tr -d '\r' | awk -F',' '
        /\+QNWPREFCFG:.*"ue_usage_setting"/ {
            v = $2; gsub(/^[ \t"]+|[ \t"]+$/, "", v)
            if (v == "0") print "Voice Centric"
            else if (v == "1") print "Data Centric"
            else if (v != "") print "Mode " v
            exit
        }'
}

_quectel_rf_band_cached()
{
    local slot="$1" raw=""
    raw=$(_quectel_static_cache_get "rf_band" "$slot" 2>/dev/null) || {
        raw=$(cmd_qnwprefcfg_rf_band_query "$at_port" 2>/dev/null | tr -d '\r' | grep '+QNWPREFCFG:' | tr '\n' ';')
        [ -n "$raw" ] && _quectel_static_cache_set "rf_band" "$raw" "$slot" >/dev/null 2>&1 || true
    }
    printf '%s\n' "$raw" | tr ';' '\n'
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
    revision=$(cmd_ati "$at_port" | grep "Revision:" | sed 's/Revision: //g' | sed 's/\r//g')
    # at_command="AT+CGMR"
    # revision=$(at $at_port $at_command | sed -n '2p' | sed 's/\r//g')
    class="Base Information"
    add_plain_info_entry "name" "$name" "Name"
    add_plain_info_entry "manufacturer" "$manufacturer" "Manufacturer"
    add_plain_info_entry "revision" "$revision" "Revision"
    add_plain_info_entry "at_port" "$at_port" "AT Port"
    if [ "$platform" = "qualcomm" ]; then
        local _q_slot _usb_spd _mbn _uptime _sysfs_link=""
        _q_slot=$(quectel_get_sim_slot_value 2>/dev/null || true)
        if ! qmodem_is_pcie_path; then
            _sysfs_link=$(qmodem_detect_link_speed 2>/dev/null || true)
            if [ -z "$_sysfs_link" ]; then
                _usb_spd=$(_quectel_static_cache_get "usbspeed" "$_q_slot" 2>/dev/null) || {
                    _usb_spd=$(_quectel_parse_usbspeed "$(cmd_qcfg_usbspeed_query "$at_port" 2>/dev/null)") || _usb_spd=""
                    [ -n "$_usb_spd" ] && _quectel_static_cache_set "usbspeed" "$_usb_spd" "$_q_slot" >/dev/null 2>&1 || true
                }
            fi
        fi
        _mbn=$(_quectel_static_cache_get "active_mbn" "$_q_slot" 2>/dev/null) || {
            _mbn=$(_quectel_parse_active_mbn "$(cmd_qmbncfg_list "$at_port" 2>/dev/null)")
            [ -n "$_mbn" ] && _quectel_static_cache_set "active_mbn" "$_mbn" "$_q_slot" >/dev/null 2>&1 || true
        }
        _uptime=$(_quectel_format_uptime "$(cmd_quptime "$at_port" 2>/dev/null)") || _uptime=""
        [ -n "$_usb_spd" ] && add_plain_info_entry "USB Speed" "$_usb_spd" "USB Link Speed"
        [ -n "$_mbn" ] && add_plain_info_entry "Active MBN" "$_mbn" "Active MBN Profile"
        [ -n "$_uptime" ] && add_plain_info_entry "Modem Uptime" "$_uptime" "Modem Uptime"
    fi
    get_temperature
    get_voltage
    get_connect_status
}


# Accept the documented response and the +QUSIMSLOT spelling shown in the
# RM500U command manual example.
quectel_parse_sim_slot()
{
    awk -F':' '/\+(QUIMSLOT|QUSIMSLOT):/ {
        value=$2
        gsub(/[^0-9]/, "", value)
        if (value == "1" || value == "2") {
            print value
            exit
        }
    }'
}

quectel_get_sim_slot_value()
{
    cmd_quimslot_query "$at_port" | quectel_parse_sim_slot
}

#SIM卡信息
sim_info()
{
    m_debug  "Quectel sim info"
    
    #SIM Slot（SIM卡卡槽）
    sim_slot=$(quectel_get_sim_slot_value)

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
    cmd_cops_numeric "$at_port" > /dev/null 2>&1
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
	iccid=$(cmd_iccid "$at_port" | grep -o "+ICCID:[ ]*[-0-9A-F]\+" | cut -d " " -f 2 )
    [ -n "$iccid" ] || iccid=$(cmd_ccid "$at_port" | grep -o "+CCID:[ ]*[-0-9A-F]\+" | cut -d " " -f 2)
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
    m_debug  "Quectel network info"

    #Connect Status（连接状态）

    #Network Type（网络类型）
    network_type=$(cmd_qnwinfo "$at_port" | grep "+QNWINFO:" | awk -F'"' '{print $2}')

    [ -z "$network_type" ] && {
        local rat_num=$(cmd_cops_query "$at_port" | grep "+COPS:" | awk -F',' '{print $4}' | sed 's/\r//g')
        network_type=$(get_rat ${rat_num})
    }

    #RSSI（信号强度指示）
    # rssi_num=$(echo $response | awk -F',' '{print $1}')
    # rssi=$(get_rssi $rssi_num)
    #Ber（信道误码率）
    # ber=$(echo $response | awk -F',' '{print $2}')

    #PER（信号强度）
    # if [ -n "$csq" ]; then
    #     per=$((csq * 100/31))"%"
    # fi

    # 3GPP TS 24.501 §9.11.4.14 Session-AMBR decoding (unit codes are NOT CQI)
    local ambr_ul="" ambr_dl=""
    _quectel_parse_ambr_resp() {
        local raw_resp="$1" old_ifs="${IFS-}" had_ifs="${IFS+1}"
        IFS='
'
        for context in $raw_resp; do
            local apn nf dl_u dl_v ul_u ul_v
            apn=$(printf '%s' "$context" | awk -F'"' '{print $4}' | tr 'a-z' 'A-Z')
            if [ -n "$apn" ] && [ "$apn" != "IMS" ]; then
                nf=$(printf '%s' "$context" | awk -F',' '{print NF}')
                if [ "${nf:-0}" -ge 6 ]; then
                    dl_u=$(printf '%s' "$context" | awk -F',' '{gsub(/[ \t]/,"",$3); print $3}')
                    dl_v=$(printf '%s' "$context" | awk -F',' '{gsub(/[ \t]/,"",$4); print $4}')
                    ul_u=$(printf '%s' "$context" | awk -F',' '{gsub(/[ \t]/,"",$5); print $5}')
                    ul_v=$(printf '%s' "$context" | awk -F',' '{gsub(/[ \t]/,"",$6); print $6}')
                    ambr_dl=$(_quectel_format_ambr "$dl_u" "$dl_v")
                    ambr_ul=$(_quectel_format_ambr "$ul_u" "$ul_v")
                elif [ "${nf:-0}" -eq 4 ]; then
                    dl_v=$(printf '%s' "$context" | awk -F',' '{gsub(/[ \t]/,"",$3); print $3}')
                    ul_v=$(printf '%s' "$context" | awk -F',' '{gsub(/[ \t]/,"",$4); print $4}')
                    ambr_dl=$(_quectel_format_ambr "1" "$dl_v")
                    ambr_ul=$(_quectel_format_ambr "1" "$ul_v")
                fi
                break
            fi
        done
        if [ -n "$had_ifs" ]; then IFS="$old_ifs"; else unset IFS; fi
    }
    response=$(cmd_qnwcfg_nr5g_ambr_query "$at_port" | tr -d '\r' | grep "+QNWCFG:")
    [ -n "$response" ] && _quectel_parse_ambr_resp "$response"
    if [ -z "$ambr_dl" ] && [ -z "$ambr_ul" ]; then
        response=$(cmd_qnwcfg_lte_ambr_query "$at_port" 2>/dev/null | tr -d '\r' | grep "+QNWCFG:")
        [ -n "$response" ] && _quectel_parse_ambr_resp "$response"
    fi

    #速率统计
    response=$(cmd_qnwcfg_updown_query "$at_port" | grep "+QNWCFG:" | sed 's/+QNWCFG: "up\/down",//g' | sed 's/\r//g')

    #当前上传速率（单位，Byte/s）
    tx_rate=$(echo $response | awk -F',' '{print $1}')

    #当前下载速率（单位，Byte/s）
    rx_rate=$(echo $response | awk -F',' '{print $2}')
    class="Network Information"
    add_plain_info_entry "Network Type" "$network_type" "Network Type"
    [ -n "$ambr_ul" ] && add_plain_info_entry "AMBR UL" "$ambr_ul" "Access Maximum Bit Rate for Uplink"
    [ -n "$ambr_dl" ] && add_plain_info_entry "AMBR DL" "$ambr_dl" "Access Maximum Bit Rate for Downlink"
    if [ "$platform" = "qualcomm" ]; then
        local _rrc_state _ims_reg _voice_mode
        _rrc_state=$(_quectel_parse_rrc_state "$(cmd_qnwcfg_rrc_state "$at_port" 2>/dev/null)")
        _ims_reg=$(_quectel_parse_ims "$(cmd_qcfg_ims_query "$at_port" 2>/dev/null)")
        _voice_mode=$(_quectel_parse_ue_usage "$(cmd_qnwprefcfg_ue_usage_query "$at_port" 2>/dev/null)")
        [ -n "$_rrc_state" ] && add_plain_info_entry "RRC State" "$_rrc_state" "RRC State"
        [ -n "$_ims_reg" ] && add_plain_info_entry "IMS Registration" "$_ims_reg" "IMS Registration"
        [ -n "$_voice_mode" ] && add_plain_info_entry "Voice Mode" "$_voice_mode" "UE Usage Setting"
    fi
    add_speed_entry rx $rx_rate
    add_speed_entry tx $tx_rate
    qmodem_append_pdp_apn_info
}

# Decode 3GPP TS 24.501 §9.11.4.14 Session-AMBR (unit code, value) to human string
_quectel_format_ambr()
{
    local unit="$1" val="$2"
    case "$val" in ''|*[!0-9]*) return 0 ;; esac
    awk -v u="$unit" -v v="$val" 'BEGIN {
        v = v + 0
        if (u == 1)      kbps = v * 1
        else if (u == 2) kbps = v * 4
        else if (u == 3) kbps = v * 16
        else if (u == 4) kbps = v * 64
        else if (u == 5) kbps = v * 256
        else if (u == 6) { printf "%d Mbps", v; exit }
        else if (u == 7) { printf "%d Mbps", v * 4; exit }
        else if (u == 8) { printf "%d Mbps", v * 16; exit }
        else if (u == 9) { printf "%d Mbps", v * 64; exit }
        else if (u == 10) { printf "%d Mbps", v * 256; exit }
        else if (u == 11) { printf "%d Gbps", v; exit }
        else exit
        if (kbps >= 1000) {
            if (kbps % 1000 == 0) printf "%d Mbps", kbps / 1000
            else printf "%.1f Mbps", kbps / 1000
        } else {
            printf "%d Kbps", kbps
        }
    }'
}

#获取频段
# $1:网络类型
# $2:频段数字
get_band()
{
    local band
    case $1 in
        "WCDMA") band="$2" ;;
        "LTE") band="$2" ;;
        "NR") band="$2" ;;
	esac
    echo "$band"
}

get_lockband_nr()
{
    local at_port="$1"
    local wcdma_avalible_band lte_avalible_band nsa_nr_avalible_band sa_nr_avalible_band
    m_debug  "Quectel sdx55 get lockband info"
    wcdma_avalible_band="1,2,3,4,5,6,7,8,9,19"
    lte_avalible_band="1,2,3,4,5,7,8,12,13,14,17,18,19,20,25,26,28,29,30,32,34,38,39,40,41,42,66,71"
    nsa_nr_avalible_band="1,2,3,5,7,8,12,20,25,28,38,40,41,48,66,71,77,78,79,257,258,260,261"
    sa_nr_avalible_band="1,2,3,5,7,8,12,20,25,28,38,40,41,48,66,71,77,78,79"
    local _uci_sa _uci_nsa _uci_lte _uci_wcdma
    if [ "$platform" = "qualcomm" ]; then
        local _rf_slot _rf_lines _rf_gw _rf_lte _rf_nsa _rf_sa
        _rf_slot=$(quectel_get_sim_slot_value 2>/dev/null || true)
        _rf_lines=$(_quectel_rf_band_cached "$_rf_slot")
        if [ -n "$_rf_lines" ]; then
            _rf_gw=$(printf '%s\n' "$_rf_lines" | grep '"gw_band"' | head -n 1 | cut -d, -f2)
            _rf_lte=$(printf '%s\n' "$_rf_lines" | grep '"lte_band"' | head -n 1 | cut -d, -f2)
            _rf_nsa=$(printf '%s\n' "$_rf_lines" | grep '"nsa_nr5g_band"' | head -n 1 | cut -d, -f2)
            _rf_sa=$(printf '%s\n' "$_rf_lines" | grep '"nr5g_band"' | head -n 1 | cut -d, -f2)
            [ -n "$_rf_gw" ] && wcdma_avalible_band=$(_q_sanitize_bands "$_rf_gw" 64 ",")
            [ -n "$_rf_lte" ] && lte_avalible_band=$(_q_sanitize_bands "$_rf_lte" 256 ",")
            [ -n "$_rf_nsa" ] && nsa_nr_avalible_band=$(_q_sanitize_bands "$_rf_nsa" 512 ",")
            [ -n "$_rf_sa" ] && sa_nr_avalible_band=$(_q_sanitize_bands "$_rf_sa" 512 ",")
        fi
    fi
    _uci_sa=$(uci -q get "qmodem.$config_section.sa_band")
    if [ -n "$(printf '%s' "$_uci_sa" | tr -d ' \t\r\n')" ]; then
        sa_nr_avalible_band=$(_q_sanitize_bands "$_uci_sa" 512 ",")
    fi
    _uci_nsa=$(uci -q get "qmodem.$config_section.nsa_band")
    if [ -n "$(printf '%s' "$_uci_nsa" | tr -d ' \t\r\n')" ]; then
        nsa_nr_avalible_band=$(_q_sanitize_bands "$_uci_nsa" 512 ",")
    fi
    _uci_lte=$(uci -q get "qmodem.$config_section.lte_band")
    if [ -n "$(printf '%s' "$_uci_lte" | tr -d ' \t\r\n')" ]; then
        lte_avalible_band=$(_q_sanitize_bands "$_uci_lte" 256 ",")
    fi
    _uci_wcdma=$(uci -q get "qmodem.$config_section.wcdma_band")
    if [ -n "$(printf '%s' "$_uci_wcdma" | tr -d ' \t\r\n')" ]; then
        wcdma_avalible_band=$(_q_sanitize_bands "$_uci_wcdma" 64 ",")
    fi
    gw_band=$(cmd_qnwprefcfg_band_query "$at_port" "gw_band" |grep -e "+QNWPREFCFG: " )
    lte_band=$(cmd_qnwprefcfg_band_query "$at_port" "lte_band"|grep -e "+QNWPREFCFG: ")
    nsa_nr_band=$(cmd_qnwprefcfg_band_query "$at_port" "nsa_nr5g_band"|grep -e "+QNWPREFCFG: ")
    sa_nr_band=$(cmd_qnwprefcfg_band_query "$at_port" "nr5g_band"|grep -e "+QNWPREFCFG: ")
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

get_lockband_lte12()
{
    local wcdma_avalible_band lte_avalible_band nsa_nr_avalible_band sa_nr_avalible_band
    m_debug  "Quectel sdx55 get lockband info"
    wcdma_avalible_band="1,2,3,4,5,6,7,8,9,19"
    lte_avalible_band="1,2,3,4,5,7,8,12,13,14,17,18,19,20,25,26,28,29,30,32,34,38,39,40,41,42,66,71"
    nsa_nr_avalible_band="1,2,3,5,7,8,12,20,25,28,38,40,41,48,66,71,77,78,79,257,258,260,261"
    sa_nr_avalible_band="1,2,3,5,7,8,12,20,25,28,38,40,41,48,66,71,77,78,79"
    local _uci_sa _uci_nsa _uci_lte _uci_wcdma
    if [ "$platform" = "qualcomm" ]; then
        local _rf_slot _rf_lines _rf_gw _rf_lte _rf_nsa _rf_sa
        _rf_slot=$(quectel_get_sim_slot_value 2>/dev/null || true)
        _rf_lines=$(_quectel_rf_band_cached "$_rf_slot")
        if [ -n "$_rf_lines" ]; then
            _rf_gw=$(printf '%s\n' "$_rf_lines" | grep '"gw_band"' | head -n 1 | cut -d, -f2)
            _rf_lte=$(printf '%s\n' "$_rf_lines" | grep '"lte_band"' | head -n 1 | cut -d, -f2)
            _rf_nsa=$(printf '%s\n' "$_rf_lines" | grep '"nsa_nr5g_band"' | head -n 1 | cut -d, -f2)
            _rf_sa=$(printf '%s\n' "$_rf_lines" | grep '"nr5g_band"' | head -n 1 | cut -d, -f2)
            [ -n "$_rf_gw" ] && wcdma_avalible_band=$(_q_sanitize_bands "$_rf_gw" 64 ",")
            [ -n "$_rf_lte" ] && lte_avalible_band=$(_q_sanitize_bands "$_rf_lte" 256 ",")
            [ -n "$_rf_nsa" ] && nsa_nr_avalible_band=$(_q_sanitize_bands "$_rf_nsa" 512 ",")
            [ -n "$_rf_sa" ] && sa_nr_avalible_band=$(_q_sanitize_bands "$_rf_sa" 512 ",")
        fi
    fi
    _uci_sa=$(uci -q get "qmodem.$config_section.sa_band")
    if [ -n "$(printf '%s' "$_uci_sa" | tr -d ' \t\r\n')" ]; then
        sa_nr_avalible_band=$(_q_sanitize_bands "$_uci_sa" 512 ",")
    fi
    _uci_nsa=$(uci -q get "qmodem.$config_section.nsa_band")
    if [ -n "$(printf '%s' "$_uci_nsa" | tr -d ' \t\r\n')" ]; then
        nsa_nr_avalible_band=$(_q_sanitize_bands "$_uci_nsa" 512 ",")
    fi
    _uci_lte=$(uci -q get "qmodem.$config_section.lte_band")
    if [ -n "$(printf '%s' "$_uci_lte" | tr -d ' \t\r\n')" ]; then
        lte_avalible_band=$(_q_sanitize_bands "$_uci_lte" 256 ",")
    fi
    _uci_wcdma=$(uci -q get "qmodem.$config_section.wcdma_band")
    if [ -n "$(printf '%s' "$_uci_wcdma" | tr -d ' \t\r\n')" ]; then
        wcdma_avalible_band=$(_q_sanitize_bands "$_uci_wcdma" 64 ",")
    fi
    gw_band=$(cmd_qnwprefcfg_band_query "$at_port" "gw_band" |grep -e "+QNWPREFCFG: " )
    lte_band=$(cmd_qnwprefcfg_band_query "$at_port" "lte_band"|grep -e "+QNWPREFCFG: ")
    nsa_nr_band=$(cmd_qnwprefcfg_band_query "$at_port" "nsa_nr5g_band"|grep -e "+QNWPREFCFG: ")
    sa_nr_band=$(cmd_qnwprefcfg_band_query "$at_port" "nr5g_band"|grep -e "+QNWPREFCFG: ")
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
}

get_lockband_unisoc()
{
    local at_port="$1"
    local wcdma_avalible_band lte_avalible_band nsa_nr_avalible_band sa_nr_avalible_band
    m_debug  "Quectel sdx55 get lockband info"
    wcdma_avalible_band="1,2,3,4,5,6,7,8,9,19"
    lte_avalible_band="1,2,3,4,5,7,8,12,13,14,17,18,19,20,25,26,28,29,30,32,34,38,39,40,41,42,66,71"
    nsa_nr_avalible_band="1,2,3,5,7,8,12,20,25,28,38,40,41,48,66,71,77,78,79,257,258,260,261"
    sa_nr_avalible_band="1,2,3,5,7,8,12,20,25,28,38,40,41,48,66,71,77,78,79"
    local _uci_sa _uci_nsa _uci_lte _uci_wcdma
    if [ "$platform" = "qualcomm" ]; then
        local _rf_slot _rf_lines _rf_gw _rf_lte _rf_nsa _rf_sa
        _rf_slot=$(quectel_get_sim_slot_value 2>/dev/null || true)
        _rf_lines=$(_quectel_rf_band_cached "$_rf_slot")
        if [ -n "$_rf_lines" ]; then
            _rf_gw=$(printf '%s\n' "$_rf_lines" | grep '"gw_band"' | head -n 1 | cut -d, -f2)
            _rf_lte=$(printf '%s\n' "$_rf_lines" | grep '"lte_band"' | head -n 1 | cut -d, -f2)
            _rf_nsa=$(printf '%s\n' "$_rf_lines" | grep '"nsa_nr5g_band"' | head -n 1 | cut -d, -f2)
            _rf_sa=$(printf '%s\n' "$_rf_lines" | grep '"nr5g_band"' | head -n 1 | cut -d, -f2)
            [ -n "$_rf_gw" ] && wcdma_avalible_band=$(_q_sanitize_bands "$_rf_gw" 64 ",")
            [ -n "$_rf_lte" ] && lte_avalible_band=$(_q_sanitize_bands "$_rf_lte" 256 ",")
            [ -n "$_rf_nsa" ] && nsa_nr_avalible_band=$(_q_sanitize_bands "$_rf_nsa" 512 ",")
            [ -n "$_rf_sa" ] && sa_nr_avalible_band=$(_q_sanitize_bands "$_rf_sa" 512 ",")
        fi
    fi
    _uci_sa=$(uci -q get "qmodem.$config_section.sa_band")
    if [ -n "$(printf '%s' "$_uci_sa" | tr -d ' \t\r\n')" ]; then
        sa_nr_avalible_band=$(_q_sanitize_bands "$_uci_sa" 512 ",")
    fi
    _uci_nsa=$(uci -q get "qmodem.$config_section.nsa_band")
    if [ -n "$(printf '%s' "$_uci_nsa" | tr -d ' \t\r\n')" ]; then
        nsa_nr_avalible_band=$(_q_sanitize_bands "$_uci_nsa" 512 ",")
    fi
    _uci_lte=$(uci -q get "qmodem.$config_section.lte_band")
    if [ -n "$(printf '%s' "$_uci_lte" | tr -d ' \t\r\n')" ]; then
        lte_avalible_band=$(_q_sanitize_bands "$_uci_lte" 256 ",")
    fi
    _uci_wcdma=$(uci -q get "qmodem.$config_section.wcdma_band")
    if [ -n "$(printf '%s' "$_uci_wcdma" | tr -d ' \t\r\n')" ]; then
        wcdma_avalible_band=$(_q_sanitize_bands "$_uci_wcdma" 64 ",")
    fi
    gw_band=$(cmd_qnwprefcfg_band_query "$at_port" "gw_band" |grep -e "+QNWPREFCFG: " )
    lte_band=$(cmd_qnwprefcfg_band_query "$at_port" "lte_band"|grep -e "+QNWPREFCFG: ")
    nsa_nr_band=$(cmd_qnwprefcfg_band_query "$at_port" "nsa_nr5g_band"|grep -e "+QNWPREFCFG: ")
    sa_nr_band=$(cmd_qnwprefcfg_band_query "$at_port" "nr5g_band"|grep -e "+QNWPREFCFG: ")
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
    for i in $(echo "$sa_nr_avalible_band" | awk -F"," '{for(j=1; j<=NF; j++) print $j}'); do
        json_select "NR"
        json_select "available_band"
        add_avalible_band_entry  "$i" "NR_N$i"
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

_q_sanitize_bands()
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

_q_validate_lock_bands()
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

convert2hex()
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
            print out
        }
    '
}

get_lockband_lte()
{
    local at_port="$1"
    local lte_avalible_band="1,3,5,7,8,20,34,38,39,40,41"
    local _uci_lte band
    _uci_lte=$(uci -q get "qmodem.$config_section.lte_band")
    if [ -n "$(printf '%s' "$_uci_lte" | tr -d ' \t\r\n')" ]; then
        lte_avalible_band=$(_q_sanitize_bands "$_uci_lte" 64 ",")
    fi
    LTE_LOCK=$(cmd_qcfg_band_query "$at_port" | tr -d '\r' | grep -E '\+QCFG:[[:space:]]*"band"' | head -n1 | awk -F, '{print $3}' | sed 's/"//g' | tr -d ' \t' | tr 'a-fx' 'A-FX')
    LOCK_BAND=$(convert2band "$LTE_LOCK")
    json_add_object "LTE"
    json_add_array available_band
    for band in $(printf '%s' "$lte_avalible_band" | tr ',' ' '); do
        [ -n "$band" ] && add_avalible_band_entry "$band" "$(printf 'B%02d' "$band")"
    done
    json_close_array
    json_add_array "lock_band"
    for band in $(printf '%s' "$LOCK_BAND" | tr ', ' '\n\n' | awk '/^[0-9]+$/ { v=$1+0; if (!seen[v]++) print v }'); do
        json_add_string "" "$band"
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
        "unisoc")
            get_lockband_unisoc $at_port
        ;;
        'lte')
            get_lockband_lte $at_port
        ;;
        "lte12")
            get_lockband_lte12
            ;;
        *)
            get_lockband_lte $at_port
        ;;
    esac
    json_close_object
}


set_lockband_lte()
{
    local eff_bands="" raw_uci=""
    if [ "$band_class" != "LTE" ]; then
        res="ERROR: unsupported band class $band_class"
        return
    fi
    if [ -z "$lock_band" ]; then
        raw_uci=$(uci -q get "qmodem.$config_section.lte_band")
        if [ -n "$(printf '%s' "$raw_uci" | tr -d ' \t\r\n')" ]; then
            eff_bands=$(_q_sanitize_bands "$raw_uci" 64 ",")
        fi
        [ -n "$eff_bands" ] || eff_bands="1,3,5,7,8,20,34,38,39,40,41"
        hex=$(convert2hex "$eff_bands")
        res=$(cmd_qcfg_band_reset "$at_port" "$hex" 2>&1)
        return
    fi
    if ! eff_bands=$(_q_validate_lock_bands "$lock_band" 64 ",") || [ -z "$eff_bands" ]; then
        res="ERROR: invalid LTE bands (1-64) specified"
        return
    fi
    hex=$(convert2hex "$eff_bands")
    res=$(cmd_qcfg_band_reset "$at_port" "$hex" 2>&1)
}

restore_default_bands(){
    if [ "$platform" = "qualcomm" ]; then
        cmd_qnwprefcfg_restore_band "$at_port" 2>&1
        return $?
    fi
    return 1
}

set_lockband_nr(){
    local raw_uci="" unlock_bands="" sub6_bands="" rat_key="" default_bands="" max_b=64
    case "$band_class" in
        "UMTS")
            rat_key="gw_band"
            max_b=64
            default_bands="1,2,3,4,5,6,7,8,9,19"
            ;;
        "LTE")
            rat_key="lte_band"
            max_b=256
            default_bands="1,2,3,4,5,7,8,12,13,14,17,18,19,20,25,26,28,29,30,32,34,38,39,40,41,42,66,71"
            ;;
        "NR_NSA")
            rat_key="nsa_nr5g_band"
            max_b=512
            default_bands="1,2,3,5,7,8,12,20,25,28,38,40,41,48,66,71,77,78,79,257,258,260,261"
            ;;
        "NR")
            rat_key="nr5g_band"
            max_b=512
            default_bands="1,2,3,5,7,8,12,20,25,28,38,40,41,48,66,71,77,78,79"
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
            unlock_bands=$(_q_sanitize_bands "$raw_uci" "$max_b" ":")
            if [ -z "$unlock_bands" ]; then
                res="ERROR: band class $band_class unsupported on this modem"
                return
            fi
        fi
        if [ -n "$unlock_bands" ]; then
            res=$(cmd_qnwprefcfg_band_set "$at_port" "$rat_key" "$unlock_bands")
            if qmodem_at_ok "$res"; then
                return
            fi
            if [ "$band_class" = "NR" ] || [ "$band_class" = "NR_NSA" ]; then
                sub6_bands=$(printf '%s' "$unlock_bands" | tr ':' '\n' | awk '/^[0-9]+$/ { v=$1+0; if (v>=1 && v<=256 && !seen[v]++) out = out ? out ":" v : v } END { print out }')
                if [ -n "$sub6_bands" ] && [ "$sub6_bands" != "$unlock_bands" ]; then
                    res=$(cmd_qnwprefcfg_band_set "$at_port" "$rat_key" "$sub6_bands")
                    if qmodem_at_ok "$res"; then
                        return
                    fi
                fi
            fi
            return
        fi
        if [ -n "$default_bands" ]; then
            default_bands=$(printf '%s' "$default_bands" | tr '/,' '::')
            res=$(cmd_qnwprefcfg_band_set "$at_port" "$rat_key" "$default_bands")
            if qmodem_at_ok "$res"; then
                return
            fi
            if [ "$band_class" = "NR" ] || [ "$band_class" = "NR_NSA" ]; then
                sub6_bands=$(printf '%s' "$default_bands" | tr ':' '\n' | awk '/^[0-9]+$/ { v=$1+0; if (v>=1 && v<=256 && !seen[v]++) out = out ? out ":" v : v } END { print out }')
                if [ -n "$sub6_bands" ] && [ "$sub6_bands" != "$default_bands" ]; then
                    res=$(cmd_qnwprefcfg_band_set "$at_port" "$rat_key" "$sub6_bands")
                    if qmodem_at_ok "$res"; then
                        return
                    fi
                fi
            fi
        fi
        return
    fi
    if ! lock_band=$(_q_validate_lock_bands "$lock_band" "$max_b" ":") || [ -z "$lock_band" ]; then
        res="ERROR: invalid bands specified for $band_class (1-$max_b)"
        return
    fi
    res=$(cmd_qnwprefcfg_band_set "$at_port" "$rat_key" "$lock_band")
}

#设置锁频
set_lockband()
{
    m_debug  "quectel set lockband info"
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
    if _quectel_qscan_is_running; then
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
        json_add_string "LTE" "unlock"
        json_add_string "NR" "unlock"
        json_close_object
        json_add_boolean "scan_in_progress" 1
        return 0
    fi
    lte_status=$(cmd_qnwlock_query "$at_port" "common/4g" | grep "+QNWLOCK:")
    lte_lock_status=$(echo $lte_status | awk -F',' '{print $2}' | sed 's/\r//g')
    lte_lock_freq=$(echo $lte_status | awk -F',' '{print $3}' | sed 's/\r//g')
    lte_lock_pci=$(echo $lte_status | awk -F',' '{print $4}' | sed 's/\r//g')
    nr_status=$(cmd_qnwlock_query "$at_port" "common/5g" | grep "+QNWLOCK:")
    nr_lock_status=$(echo $nr_status | awk -F',' '{print $2}' | sed 's/\r//g')
    nr_lock_pci=$(echo $nr_status | awk -F',' '{print $2}' | sed 's/\r//g')
    nr_lock_freq=$(echo $nr_status | awk -F',' '{print $3}' | sed 's/\r//g')
    nr_lock_scs=$(echo $nr_status | awk -F',' '{print $4}' | sed 's/\r//g')
    nr_lock_band=$(echo $nr_status | awk -F',' '{print $5}' | sed 's/\r//g')
    if [ -n "$lte_status" ] && [ -n "$lte_lock_status" ] && [ "$lte_lock_status" != "0" ]; then
        lte_lock_status="locked"
    else
        lte_lock_status=""
    fi
    if [ -n "$nr_status" ] && [ -n "$nr_lock_freq" ] && [ "$nr_lock_freq" != "0" ]; then
        nr_lock_status="locked"
    else
        nr_lock_status=""
    fi


    local nc_tmp has_wcdma=0
    nc_tmp=$(mktemp /tmp/qmodem_nc.XXXXXX)
    cmd_qeng_neighbourcell "$at_port" > "$nc_tmp"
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
    while read -r line; do
        line=$(printf '%s' "$line" | tr -d '\r')
        case "$line" in
            *+QENG:*)
                local type="" neighbourcell="" arfcn="" pci="" rscp="" ecno="" rsrp="" rsrq="" sinr="" nf=0
                line=$(printf '%s' "$line" | sed 's/.*+QENG:[[:space:]]*//')
                case "$line" in
                    *WCDMA*)
                        type="WCDMA"
                        neighbourcell=$(printf '%s' "$line" | awk -F',' '{gsub(/"/,"",$1); print $1}')
                        nf=$(printf '%s' "$line" | awk -F',' '{print NF}')
                        arfcn=$(printf '%s' "$line" | awk -F',' '{print $3}')
                        if [ "${nf:-0}" -ge 9 ]; then
                            pci=$(printf '%s' "$line" | awk -F',' '{print $7}')
                            rscp=$(printf '%s' "$line" | awk -F',' '{print $8}')
                            ecno=$(printf '%s' "$line" | awk -F',' '{print $9}')
                        else
                            pci=$(printf '%s' "$line" | awk -F',' '{print $5}')
                            rscp=$(printf '%s' "$line" | awk -F',' '{print $6}')
                            ecno=$(printf '%s' "$line" | awk -F',' '{print $7}')
                        fi
                        ;;
                    *LTE*)
                        type="LTE"
                        neighbourcell=$(printf '%s' "$line" | awk -F',' '{gsub(/"/,"",$1); print $1}')
                        arfcn=$(printf '%s' "$line" | awk -F',' '{print $3}')
                        pci=$(printf '%s' "$line" | awk -F',' '{print $4}')
                        rsrq=$(printf '%s' "$line" | awk -F',' '{print $5}')
                        rsrp=$(printf '%s' "$line" | awk -F',' '{print $6}')
                        ;;
                    *NR*)
                        type="NR"
                        neighbourcell=$(printf '%s' "$line" | awk -F',' '{gsub(/"/,"",$1); print $1}')
                        arfcn=$(printf '%s' "$line" | awk -F',' '{print $3}')
                        pci=$(printf '%s' "$line" | awk -F',' '{print $4}')
                        rsrp=$(printf '%s' "$line" | awk -F',' '{print $5}')
                        rsrq=$(printf '%s' "$line" | awk -F',' '{print $6}')
                        sinr=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t\r]/,"",$7); if ($7 ~ /^-?[0-9]+(\.[0-9]+)?$/) print $7}')
                        ;;
                esac
                [ -n "$type" ] || continue
                if [ "$type" = "WCDMA" ] && [ "$has_wcdma" = "0" ]; then
                    json_add_array "WCDMA"
                    json_close_array
                    has_wcdma=1
                fi
                json_select "$type"
                json_add_object ""
                json_add_string "neighbourcell" "$neighbourcell"
                json_add_string "arfcn" "$arfcn"
                json_add_string "pci" "$pci"
                json_add_string "rscp" "$rscp"
                json_add_string "ecno" "$ecno"
                json_add_string "rsrp" "$rsrp"
                json_add_string "rsrq" "$rsrq"
                [ -n "$sinr" ] && json_add_string "sinr" "$sinr"
                json_close_object
                json_select ".."
                ;;
        esac
    done < "$nc_tmp"
    rm -f "$nc_tmp"
}

get_neighborcell_lte(){
    lte_status=$(cmd_qnwlock_query "$at_port" "common/lte" | grep "+QNWLOCK:")
    lte_lock_status=$(echo $lte_status | awk -F',' '{print $2}')
    lte_lock_freq=$(echo $lte_status | awk -F',' '{print $3}')
    lte_lock_pci=$(echo $lte_status | awk -F',' '{print $4}')
    lte_lock_finish=$(echo $lte_status | awk -F',' '{print $5}' | sed 's/\r//g')
    if [ "$lte_lock_finish" = "0" ]; then
        lte_lock_finish="finish"
    else
        lte_lock_finish="not finish"
    fi
    if [ "$lte_lock_status" = "1" ]; then
        lte_lock_status="locked arfcn,$lte_lock_finish"
    elif [ "$lte_lock_status" = "2" ]; then
        lte_lock_status="lock pci,$lte_lock_finish"
    else
        lte_lock_status=""
    fi
    local nc_tmp
    nc_tmp=$(mktemp /tmp/qmodem_nc.XXXXXX)
    cmd_qeng_neighbourcell "$at_port" > "$nc_tmp"
    json_add_array "NR"
    json_close_array
    json_add_array "LTE"
    json_close_array
    json_add_object "lockcell_status"
    if [ -n "$lte_lock_status" ]; then
        json_add_string "lockcell_status" "$lte_lock_status"
        json_add_string "arfcn" "$lte_lock_freq"
        json_add_string "pci" "$lte_lock_pci"
    else
        json_add_string "lockcell_status" "unlock"
    fi
    json_close_object
    while read -r line; do
        line=$(printf '%s' "$line" | tr -d '\r')
        case "$line" in
            *+QENG:*)
                local type="" neighbourcell="" arfcn="" pci="" rsrp="" rsrq=""
                line=$(printf '%s' "$line" | sed 's/.*+QENG:[[:space:]]*//')
                case "$line" in
                    *LTE*)
                        type="LTE"
                        neighbourcell=$(printf '%s' "$line" | awk -F',' '{gsub(/"/,"",$1); print $1}')
                        arfcn=$(printf '%s' "$line" | awk -F',' '{print $3}')
                        pci=$(printf '%s' "$line" | awk -F',' '{print $4}')
                        rsrq=$(printf '%s' "$line" | awk -F',' '{print $5}')
                        rsrp=$(printf '%s' "$line" | awk -F',' '{print $6}')
                        ;;
                esac
                [ -n "$type" ] || continue
                json_select "$type"
                json_add_object ""
                json_add_string "neighbourcell" "$neighbourcell"
                json_add_string "arfcn" "$arfcn"
                json_add_string "pci" "$pci"
                json_add_string "rsrp" "$rsrp"
                json_add_string "rsrq" "$rsrq"
                json_close_object
                json_select ".."
                ;;
        esac
    done < "$nc_tmp"
    rm -f "$nc_tmp"
}

get_neighborcell_unisoc(){
    lte_lock_status=""
    nr_lock_status=""
    lte_status=$(cmd_qnwlock_query "$at_port" "common/lte" | grep "+QNWLOCK:")
    lte_lock_freq=$(echo $lte_status | awk -F',' '{print $2}')
    lte_lock_pci=$(echo $lte_status | awk -F',' '{print $3}')
    nr_status=$(cmd_qnwlock_query "$at_port" "common/5g" | grep "+QNWLOCK:")
    nr_lock_pci=$(echo $nr_status | awk -F',' '{print $2}')
    nr_lock_freq=$(echo $nr_status | awk -F',' '{print $3}')
    [ -n "$lte_status" ] && [ -n "$lte_lock_freq" ] && [ "$lte_lock_freq" != "0" ] && lte_lock_status="locked"
    [ -n "$nr_status" ] && [ -n "$nr_lock_freq" ] && [ "$nr_lock_freq" != "0" ] && nr_lock_status="locked"


    local nc_tmp has_wcdma=0
    nc_tmp=$(mktemp /tmp/qmodem_nc.XXXXXX)
    cmd_qeng_neighbourcell "$at_port" > "$nc_tmp"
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
    else
        json_add_string "NR" "unlock"
    fi
    json_close_object
    while read -r line; do
        line=$(printf '%s' "$line" | tr -d '\r')
        case "$line" in
            *+QENG:*)
                local type="" neighbourcell="" arfcn="" pci="" rscp="" ecno="" rsrp="" rsrq="" sinr="" nf=0
                line=$(printf '%s' "$line" | sed 's/.*+QENG:[[:space:]]*//')
                case "$line" in
                    *WCDMA*)
                        type="WCDMA"
                        neighbourcell=$(printf '%s' "$line" | awk -F',' '{gsub(/"/,"",$1); print $1}')
                        nf=$(printf '%s' "$line" | awk -F',' '{print NF}')
                        arfcn=$(printf '%s' "$line" | awk -F',' '{print $3}')
                        if [ "${nf:-0}" -ge 9 ]; then
                            pci=$(printf '%s' "$line" | awk -F',' '{print $7}')
                            rscp=$(printf '%s' "$line" | awk -F',' '{print $8}')
                            ecno=$(printf '%s' "$line" | awk -F',' '{print $9}')
                        else
                            pci=$(printf '%s' "$line" | awk -F',' '{print $5}')
                            rscp=$(printf '%s' "$line" | awk -F',' '{print $6}')
                            ecno=$(printf '%s' "$line" | awk -F',' '{print $7}')
                        fi
                        ;;
                    *LTE*)
                        type="LTE"
                        neighbourcell=$(printf '%s' "$line" | awk -F',' '{gsub(/"/,"",$1); print $1}')
                        arfcn=$(printf '%s' "$line" | awk -F',' '{print $3}')
                        pci=$(printf '%s' "$line" | awk -F',' '{print $4}')
                        rsrq=$(printf '%s' "$line" | awk -F',' '{print $5}')
                        rsrp=$(printf '%s' "$line" | awk -F',' '{print $6}')
                        ;;
                    *NR*)
                        type="NR"
                        neighbourcell=$(printf '%s' "$line" | awk -F',' '{gsub(/"/,"",$1); print $1}')
                        arfcn=$(printf '%s' "$line" | awk -F',' '{print $3}')
                        pci=$(printf '%s' "$line" | awk -F',' '{print $4}')
                        rsrp=$(printf '%s' "$line" | awk -F',' '{print $5}')
                        rsrq=$(printf '%s' "$line" | awk -F',' '{print $6}')
                        sinr=$(printf '%s' "$line" | awk -F',' '{gsub(/[ \t\r]/,"",$7); if ($7 ~ /^-?[0-9]+(\.[0-9]+)?$/) print $7}')
                        ;;
                esac
                [ -n "$type" ] || continue
                if [ "$type" = "WCDMA" ] && [ "$has_wcdma" = "0" ]; then
                    json_add_array "WCDMA"
                    json_close_array
                    has_wcdma=1
                fi
                json_select "$type"
                json_add_object ""
                json_add_string "neighbourcell" "$neighbourcell"
                json_add_string "arfcn" "$arfcn"
                json_add_string "pci" "$pci"
                json_add_string "rscp" "$rscp"
                json_add_string "ecno" "$ecno"
                json_add_string "rsrp" "$rsrp"
                json_add_string "rsrq" "$rsrq"
                [ -n "$sinr" ] && json_add_string "sinr" "$sinr"
                json_close_object
                json_select ".."
                ;;
        esac
    done < "$nc_tmp"
    rm -f "$nc_tmp"
}

get_neighborcell(){
    m_debug  "quectel set lockband info"
    json_add_object "neighborcell"
    case "$platform" in
        "lte12"|\
        "qualcomm")
            get_neighborcell_qualcomm
        ;;
        "unisoc")
            get_neighborcell_unisoc
        ;;
        "lte")
            get_neighborcell_lte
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
    local json_param="$1"
    local rat pci arfcn band scs en_boot_hook res="" lock_ok=0
    rat=$(printf '%s' "$json_param" | jq -r '.rat // empty')
    pci=$(printf '%s' "$json_param" | jq -r '.pci // empty')
    arfcn=$(printf '%s' "$json_param" | jq -r '.arfcn // empty')
    band=$(printf '%s' "$json_param" | jq -r '.band // empty')
    scs=$(printf '%s' "$json_param" | jq -r '.scs // empty')
    en_boot_hook=$(printf '%s' "$json_param" | jq -r '.en_boot_hook // empty')

    if [ -n "$pci" ] || [ -n "$arfcn" ]; then
        case "$rat" in
            0|1) ;;
            *)
                res="ERROR: invalid rat"
                qmodem_select_result
                json_add_boolean "success" 0
                json_add_string "setlockcell" "$res"
                json_close_object
                return 1
                ;;
        esac
        case "$pci" in
            ''|*[!0-9]*)
                if [ "$platform" != "lte" ] || [ -n "$pci" ]; then
                    res="ERROR: invalid pci"
                    qmodem_select_result
                    json_add_boolean "success" 0
                    json_add_string "setlockcell" "$res"
                    json_close_object
                    return 1
                fi
                ;;
        esac
        case "$arfcn" in
            ''|*[!0-9]*)
                res="ERROR: invalid arfcn"
                qmodem_select_result
                json_add_boolean "success" 0
                json_add_string "setlockcell" "$res"
                json_close_object
                return 1
                ;;
        esac
        if [ "$rat" = "1" ] && { [ "$platform" = "qualcomm" ] || [ "$platform" = "lte12" ]; }; then
            case "$band" in
                ''|*[!0-9]*)
                    res="ERROR: numeric NR band is required"
                    qmodem_select_result
                    json_add_boolean "success" 0
                    json_add_string "setlockcell" "$res"
                    json_close_object
                    return 1
                    ;;
            esac
            if [ -z "$(get_scs "$scs")" ]; then
                res="ERROR: invalid NR SCS"
                qmodem_select_result
                json_add_boolean "success" 0
                json_add_string "setlockcell" "$res"
                json_close_object
                return 1
            fi
        fi
    fi

    case "$platform" in
        "lte12"|\
        "qualcomm")
            lockcell_qualcomm
            ;;
        "unisoc")
            lockcell_unisoc
            ;;
        "lte")
            lockcell_lte
            ;;
    esac
    if [ -z "$pci" ] && [ -z "$arfcn" ]; then
        if printf '%s\n' "$res" | tr -d '\r' | grep -qE '(^|[[:space:],])OK([[:space:],]|$)'; then
            lock_ok=1
        fi
    elif qmodem_at_ok "$res"; then
        lock_ok=1
    fi
    qmodem_select_result
    json_add_boolean "success" "$lock_ok"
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
        res1=$(cmd_qnwlock_unlock "$at_port" "common/5g")
        res2=$(cmd_qnwlock_unlock "$at_port" "common/4g")
        res=$res1,$res2
        qmodem_lockcell_boot_hook_clear "$config_section"
    else
        lock4g="AT+QNWLOCK=\"common/4g\",1,$arfcn,$pci"
        locknr="AT+QNWLOCK=\"common/5g\",$pci,$arfcn,$(get_scs $scs),$band"
        if [ "$rat" = "1" ]; then
            lockcell_boot_cmd="$locknr"
            res=$(cmd_qnwlock_set "$at_port" "common/5g" "$pci,$arfcn,$(get_scs "$scs"),$band")
        else
            lockcell_boot_cmd="$lock4g"
            res=$(cmd_qnwlock_set "$at_port" "common/4g" "1,$arfcn,$pci")
        fi
        qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lockcell_boot_cmd"
    fi
   
}

lockcell_unisoc(){
    if [ -z "$pci" ] && [ -z "$arfcn" ]; then
        res1=$(cmd_qnwlock_unlock "$at_port" "common/5g")
        res2=$(cmd_qnwlock_unlock "$at_port" "common/lte")
        res=$res1,$res2
        qmodem_lockcell_boot_hook_clear "$config_section"
    else
        lock4g="AT+QNWLOCK=\"common/lte\",1,$arfcn,$pci"
        locknr="AT+QNWLOCK=\"common/5g\",1,$arfcn,$pci"
        if [ "$rat" = "1" ]; then
            lockcell_boot_cmd="$locknr"
            res=$(cmd_qnwlock_set "$at_port" "common/5g" "1,$arfcn,$pci")
        else
            lockcell_boot_cmd="$lock4g"
            res=$(cmd_qnwlock_set "$at_port" "common/lte" "1,$arfcn,$pci")
        fi
        qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$lockcell_boot_cmd"
    fi
}

lockcell_lte(){
    if [ -z "$pci" ] && [ -z "$arfcn" ]; then
        res1=$(cmd_qnwlock_unlock "$at_port" "common/lte")
        res=$res1
        qmodem_lockcell_boot_hook_clear "$config_section"
    else
        if [ -z "$pci" ] && [ -n "$arfcn" ]; then
            locklte="AT+QNWLOCK=\"common/lte\",1,$arfcn,0"
            res=$(cmd_qnwlock_set "$at_port" "common/lte" "1,$arfcn,0")
        elif [ -n "$pci" ] && [ -n "$arfcn" ]; then
            locklte="AT+QNWLOCK=\"common/lte\",2,$arfcn,$pci"
            res=$(cmd_qnwlock_set "$at_port" "common/lte" "2,$arfcn,$pci")
        fi
        qmodem_lockcell_boot_hook_sync "$config_section" "$en_boot_hook" "$locklte"
    fi
}

unlockcell(){
    res2=$(cmd_qnwlock_unlock "$1" "common/5g")
    res3=$(cmd_qnwlock_unlock "$1" "common/4g")
}

unlockcell_unisoc(){
    res2=$(cmd_qnwlock_unlock "$1" "common/5g")
    res3=$(cmd_qnwlock_unlock "$1" "common/lte")
}

unlockcell_lte(){
    res1=$(cmd_qnwlock_unlock "$1" "common/lte")
}

lockpci_unisoc(){
    local at_port="$1"
    local cell_type="$2"
    local arfcn="$3"
    local pci="$4"
    echo 1:$cell_type 2:$arfcn 3:$pci
    case $cell_type in
    0)
        lock4g="AT+QNWLOCK=\"common/lte\",1,$arfcn,$pci"
        res=$(cmd_qnwlock_set "$at_port" "common/lte" "1,$arfcn,$pci")
        echo $lock4g res:$res
        ;;
    1)
        locknr="AT+QNWLOCK=\"common/5g\",1,$arfcn,$pci"
        res=$(cmd_qnwlock_set "$at_port" "common/5g" "1,$arfcn,$pci")
        echo $locknr res:$res
        ;;
    esac
}

lockpci_nr(){
    local at_port="$1"
    local cell_type="$2"
    local arfcn="$3"
    local pci="$4"
    local scs="$5"
    local nrband="$6"
    scs=$(get_scs "$scs")

    if [ "$cell_type" = "0" ]; then
        lock4g="AT+QNWLOCK=\"common/4g\",1,$arfcn,$pci"
        res=$(cmd_qnwlock_set "$at_port" "common/4g" "1,$arfcn,$pci")
    elif [ "$cell_type" = "1" ]; then
        [ -n "$scs" ] && [ -n "$nrband" ] || { res="ERROR: invalid NR cell lock params"; return 1; }
        locknr="AT+QNWLOCK=\"common/5g\",$pci,$arfcn,$scs,$nrband"
        echo "$locknr"
        res=$(cmd_qnwlock_set "$at_port" "common/5g" "$pci,$arfcn,$scs,$nrband")
    fi
}

lockpci_lte(){
    local at_port="$1"
    local cell_type="$2"
    local arfcn="$3"
    local pci="$4"
    local scs="$5"
    local nrband="$6"
    locklte="AT+QNWLOCK=\"common/lte\",2,$arfcn,$pci"
    res=$(cmd_qnwlock_set "$at_port" "common/lte" "2,$arfcn,$pci")
}

lockarfn_lte(){
    local at_port="$1"
    local cell_type="$2"
    local arfcn="$3"
    local pci="$4"
    local scs="$5"
    local nrband="$6"
    locklte="AT+QNWLOCK=\"common/lte\",1,$arfcn,0"
    res=$(cmd_qnwlock_set "$at_port" "common/lte" "1,$arfcn,0")
}


#UL_bandwidth
# $1:上行带宽数字
get_bandwidth()
{
    local network_type="$1"
    local bandwidth_num="$2"

    local bandwidth=""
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
    local scs=""
    case "$1" in
        "0"|"15") scs="15" ;;
        "1"|"30") scs="30" ;;
        "2"|"60") scs="60" ;;
        "3"|"120") scs="120" ;;
        "4"|"240") scs="240" ;;
        *) scs="" ;;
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

#小区信息
cell_info()
{
    m_debug  "Quectel cell info"

    response=$(cmd_qeng_servingcell "$at_port")
    
    local lte=$(echo "$response" | grep "+QENG: \"LTE\"")
    local nr5g_nsa=$(echo "$response" | grep "+QENG: \"NR5G-NSA\"")
    if [ -n "$lte" ] && [ -n "$nr5g_nsa" ] ; then
        #EN-DC模式
        network_mode="EN-DC Mode"
        #LTE
        endc_lte_duplex_mode=$(echo "$lte" | awk -F',' '{print $2}' | sed 's/"//g')
        endc_lte_mcc=$(echo "$lte" | awk -F',' '{print $3}')
        endc_lte_mnc=$(echo "$lte" | awk -F',' '{print $4}')
        endc_lte_cell_id=$(echo "$lte" | awk -F',' '{print $5}')
        endc_lte_physical_cell_id=$(echo "$lte" | awk -F',' '{print $6}')
        endc_lte_earfcn=$(echo "$lte" | awk -F',' '{print $7}')
        endc_lte_freq_band_ind_num=$(echo "$lte" | awk -F',' '{print $8}')
        endc_lte_band=$(get_band "LTE" $endc_lte_freq_band_ind_num)
        ul_bandwidth_num=$(echo "$lte" | awk -F',' '{print $9}')
        endc_lte_ul_bandwidth=$(get_bandwidth "LTE" $ul_bandwidth_num)
        dl_bandwidth_num=$(echo "$lte" | awk -F',' '{print $10}')
        endc_lte_dl_bandwidth=$(get_bandwidth "LTE" $dl_bandwidth_num)
        endc_lte_tac=$(echo "$lte" | awk -F',' '{print $11}')
        endc_lte_rsrp=$(echo "$lte" | awk -F',' '{print $12}')
        endc_lte_rsrq=$(echo "$lte" | awk -F',' '{print $13}')
        endc_lte_rssi=$(echo "$lte" | awk -F',' '{print $14}')
        endc_lte_sinr=$(echo "$lte" | awk -F',' '{print $15}')
        endc_lte_cql=$(echo "$lte" | awk -F',' '{print $16}')
        endc_lte_tx_power=$(echo "$lte" | awk -F',' '{print $17}')
        endc_lte_srxlev=$(echo "$lte" | awk -F',' '{print $18}' | sed 's/\r//g')
        #NR5G-NSA
        endc_nr_mcc=$(echo "$nr5g_nsa" | awk -F',' '{print $2}')
        endc_nr_mnc=$(echo "$nr5g_nsa" | awk -F',' '{print $3}')
        endc_nr_physical_cell_id=$(echo "$nr5g_nsa" | awk -F',' '{print $4}')
        endc_nr_rsrp=$(echo "$nr5g_nsa" | awk -F',' '{print $5}')
        endc_nr_sinr=$(echo "$nr5g_nsa" | awk -F',' '{print $6}')
        endc_nr_rsrq=$(echo "$nr5g_nsa" | awk -F',' '{print $7}')
        endc_nr_arfcn=$(echo "$nr5g_nsa" | awk -F',' '{print $8}')
        endc_nr_band_num=$(echo "$nr5g_nsa" | awk -F',' '{print $9}')
        endc_nr_band=$(get_band "NR" $endc_nr_band_num)
        nr_dl_bandwidth_num=$(echo "$nr5g_nsa" | awk -F',' '{print $10}')
        endc_nr_dl_bandwidth=$(get_bandwidth "NR" $nr_dl_bandwidth_num)
        scs_num=$(echo "$nr5g_nsa" | awk -F',' '{print $11}' | tr -d ' \r\t')
        endc_nr_scs=$(get_scs "$scs_num")
    else
        #SA，LTE，WCDMA模式
        response=$(echo "$response" | grep "+QENG:")
        local rat=$(echo "$response" | awk -F',' '{print $3}' | sed 's/"//g')
        case $rat in
            "NR5G-SA")
                network_mode="NR5G-SA Mode"
                ca_response=$(cmd_qcainfo "$at_port")
                ca_scc_info=$(echo "$ca_response" | grep "+QCAINFO:" | grep "SCC")
                ca_scc_arfcn=""
                scc_nr_dl_bandwidth=""
                ca_scc_band_num=""
                ca_scc_pci=""

                if [ -n "$ca_scc_info" ]; then
                    scc_count=1

                    while IFS= read -r scc_line; do
                        [ -z "$scc_line" ] && continue
                        scc_count=$((scc_count + 1))
                        # +QCAINFO: "SCC",627264,12,"NR5G BAND 78",1,293,0,-,-
                        arfcn=$(echo "$scc_line" | awk -F',' '{print $2}')
                        bandwidth=$(get_bandwidth "NR" $(echo "$scc_line" | awk -F',' '{print $3}'))
                        band_info=$(echo "$scc_line" | awk -F',' '{print $4}' | sed 's/"//g')
                        band=$(echo "$band_info" | awk -F'BAND ' '{print $2}')
                        pci=$(echo "$scc_line" | awk -F',' '{print $6}')
                        if [ -n "$arfcn" ] && [ "$arfcn" != "-" ]; then
                            [ -n "$ca_scc_arfcn" ] && ca_scc_arfcn="$ca_scc_arfcn / "
                            ca_scc_arfcn="$ca_scc_arfcn$arfcn"
                        fi
                        if [ -n "$bandwidth" ] && [ "$bandwidth" != "-" ]; then
                            [ -n "$scc_nr_dl_bandwidth" ] && scc_nr_dl_bandwidth="$scc_nr_dl_bandwidth / "
                            scc_nr_dl_bandwidth="$scc_nr_dl_bandwidth$bandwidth"
                        fi
                        if [ -n "$band" ] && [ "$band" != "-" ]; then
                            [ -n "$ca_scc_band_num" ] && ca_scc_band_num="$ca_scc_band_num / "
                            ca_scc_band_num="$ca_scc_band_num$band"
                        fi
                        if [ -n "$pci" ] && [ "$pci" != "-" ]; then
                            [ -n "$ca_scc_pci" ] && ca_scc_pci="$ca_scc_pci / "
                            ca_scc_pci="$ca_scc_pci$pci"
                        fi
                    done <<EOF
$(echo "$ca_scc_info")
EOF
                    [ $scc_count -gt 1 ] && network_mode="$network_mode with $scc_count CA"
                fi
                nr_duplex_mode=$(echo "$response" | awk -F',' '{print $4}' | sed 's/"//g')
                nr_mcc=$(echo "$response" | awk -F',' '{print $5}')
                nr_mnc=$(echo "$response" | awk -F',' '{print $6}')
                nr_cell_id=$(echo "$response" | awk -F',' '{print $7}')
                nr_physical_cell_id=$(echo "$response" | awk -F',' '{print $8}')
                [ -n "$ca_scc_pci" ] && nr_physical_cell_id="$nr_physical_cell_id / $ca_scc_pci"
                nr_tac=$(echo "$response" | awk -F',' '{print $9}')
                nr_arfcn=$(echo "$response" | awk -F',' '{print $10}')
                [ -n "$ca_scc_arfcn" ] && nr_arfcn="$nr_arfcn / $ca_scc_arfcn"
                nr_band_num=$(echo "$response" | awk -F',' '{print $11}')
                nr_band=$(get_band "NR" $nr_band_num)
                [ -n "$ca_scc_band_num" ] && nr_band="$nr_band / $ca_scc_band_num"
                nr_dl_bandwidth_num=$(echo "$ca_response" | grep "+QCAINFO:" | grep "PCC" | awk -F',' '{print $3}' | head -n 1 | tr -d ' \r\t')
                [ -z "$nr_dl_bandwidth_num" ] && nr_dl_bandwidth_num=$(echo "$response" | awk -F',' '{print $12}' | tr -d ' \r\t')
                nr_dl_bandwidth=$(get_bandwidth "NR" "$nr_dl_bandwidth_num")
                nr_ul_bandwidth=""
                [ -n "$scc_nr_dl_bandwidth" ] && nr_dl_bandwidth="$nr_dl_bandwidth / $scc_nr_dl_bandwidth"
                nr_rsrp=$(echo "$response" | awk -F',' '{print $13}')
                nr_rsrq=$(echo "$response" | awk -F',' '{print $14}')
                nr_sinr=$(echo "$response" | awk -F',' '{print $15}')
                if [ "$platform" = "unisoc" ]; then
                    nr_scs_num=$(echo "$response" | awk -F',' '{print $18}' | tr -d ' \r\t')
                    nr_srxlev=$(echo "$response" | awk -F',' '{print $17}' | tr -d ' \r\t')
                else
                    nr_scs_num=$(echo "$response" | awk -F',' '{print $16}' | tr -d ' \r\t')
                    nr_srxlev=$(echo "$response" | awk -F',' '{print $17}' | tr -d ' \r\t')
                fi
                nr_scs=$(get_scs "$nr_scs_num")
            ;;
            "LTE"|"CAT-M"|"CAT-NB")
                network_mode="LTE Mode"
                lte_duplex_mode=$(echo "$response" | awk -F',' '{print $4}' | sed 's/"//g')
                lte_mcc=$(echo "$response" | awk -F',' '{print $5}')
                lte_mnc=$(echo "$response" | awk -F',' '{print $6}')
                lte_cell_id=$(echo "$response" | awk -F',' '{print $7}')
                lte_physical_cell_id=$(echo "$response" | awk -F',' '{print $8}')
                lte_earfcn=$(echo "$response" | awk -F',' '{print $9}')
                lte_freq_band_ind_num=$(echo "$response" | awk -F',' '{print $10}')
                lte_freq_band_ind=$(get_band "LTE" $lte_freq_band_ind_num)
                lte_band="$lte_freq_band_ind"
                ul_bandwidth_num=$(echo "$response" | awk -F',' '{print $11}')
                lte_ul_bandwidth=$(get_bandwidth "LTE" $ul_bandwidth_num)
                dl_bandwidth_num=$(echo "$response" | awk -F',' '{print $12}')
                lte_dl_bandwidth=$(get_bandwidth "LTE" $dl_bandwidth_num)
                lte_tac=$(echo "$response" | awk -F',' '{print $13}')
                lte_rsrp=$(echo "$response" | awk -F',' '{print $14}')
                lte_rsrq=$(echo "$response" | awk -F',' '{print $15}')
                lte_rssi=$(echo "$response" | awk -F',' '{print $16}')
                lte_sinr=$(echo "$response" | awk -F',' '{print $17}')
                lte_cql=$(echo "$response" | awk -F',' '{print $18}')
                lte_tx_power=$(echo "$response" | awk -F',' '{print $19}')
                lte_srxlev=$(echo "$response" | awk -F',' '{print $20}' | sed 's/\r//g')
            ;;
            "WCDMA")
                network_mode="WCDMA Mode"
                wcdma_mcc=$(echo "$response" | awk -F',' '{print $4}')
                wcdma_mnc=$(echo "$response" | awk -F',' '{print $5}')
                wcdma_lac=$(echo "$response" | awk -F',' '{print $6}')
                wcdma_cell_id=$(echo "$response" | awk -F',' '{print $7}')
                wcdma_uarfcn=$(echo "$response" | awk -F',' '{print $8}')
                wcdma_psc=$(echo "$response" | awk -F',' '{print $9}')
                wcdma_rac=$(echo "$response" | awk -F',' '{print $10}')
                wcdma_rscp=$(echo "$response" | awk -F',' '{print $11}')
                wcdma_ecio=$(echo "$response" | awk -F',' '{print $12}')
                wcdma_phych_num=$(echo "$response" | awk -F',' '{print $13}')
                wcdma_phych=$(get_phych $wcdma_phych_num)
                wcdma_sf_num=$(echo "$response" | awk -F',' '{print $14}')
                wcdma_sf=$(get_sf $wcdma_sf_num)
                wcdma_slot_num=$(echo "$response" | awk -F',' '{print $15}')
                wcdma_slot=$(get_slot $wcdma_slot_num)
                wcdma_speech_code=$(echo "$response" | awk -F',' '{print $16}')
                wcdma_com_mod=$(echo "$response" | awk -F',' '{print $17}' | sed 's/\r//g')
            ;;
        esac
    fi
    class="Cell Information"
    add_plain_info_entry "network_mode" "$network_mode" "Network Mode"
    case $network_mode in
    "NR5G-SA Mode"*)
        add_plain_info_entry "Duplex Mode" "$nr_duplex_mode" "Duplex Mode"
        set_5g_cell_info "$nr_mcc" "$nr_mnc" "$nr_tac" "$nr_cell_id" "$nr_arfcn" \
            "$nr_physical_cell_id" "$nr_band" "$nr_ul_bandwidth" "$nr_dl_bandwidth" \
            "$nr_rsrp" "$nr_rsrq" "$nr_sinr" "" ""
        add_plain_info_entry "SCS" "$nr_scs" "SCS"
        add_plain_info_entry "Srxlev" "$nr_srxlev" "Serving Cell Receive Level"
        # Add CA info if present
        if [ -n "$ca_scc_arfcn" ] || [ -n "$ca_scc_pci" ] || [ -n "$ca_scc_band_num" ]; then
            add_ca_info "5G" "$ca_scc_arfcn" "$ca_scc_pci" "$ca_scc_band_num" "" "$scc_nr_dl_bandwidth"
        fi
        ;;
    "EN-DC Mode")
        # LTE part
        add_plain_info_entry "LTE" "LTE" ""
        add_plain_info_entry "Duplex Mode" "$endc_lte_duplex_mode" "Duplex Mode"
        extra_info="LTE"
        set_4g_cell_info "$endc_lte_mcc" "$endc_lte_mnc" "$endc_lte_tac" "$endc_lte_cell_id" \
            "$endc_lte_earfcn" "$endc_lte_physical_cell_id" "$endc_lte_band" \
            "$endc_lte_ul_bandwidth" "$endc_lte_dl_bandwidth" "$endc_lte_rsrp" "$endc_lte_rsrq" \
            "$endc_lte_sinr" "$endc_lte_rssnr" "$endc_lte_rxlev"
        add_bar_info_entry "RSSI" "$endc_lte_rssi" "Received Signal Strength Indicator" -120 -20 dBm
        add_plain_info_entry "CQI" "$endc_lte_cql" "Channel Quality Indicator"
        add_plain_info_entry "TX Power" "$endc_lte_tx_power" "TX Power"
        add_plain_info_entry "Srxlev" "$endc_lte_srxlev" "Serving Cell Receive Level"
        # NR5G-NSA part
        add_plain_info_entry "NR5G-NSA" "NR5G-NSA" ""
        extra_info="NR"
        set_5g_cell_info "$endc_nr_mcc" "$endc_nr_mnc" "" "" "$endc_nr_arfcn" \
            "$endc_nr_physical_cell_id" "$endc_nr_band" "" "$endc_nr_dl_bandwidth" \
            "$endc_nr_rsrp" "$endc_nr_rsrq" "$endc_nr_sinr" "" ""
        add_plain_info_entry "SCS" "$endc_nr_scs" "SCS"
        ;;
    "LTE Mode")
        add_plain_info_entry "Duplex Mode" "$lte_duplex_mode" "Duplex Mode"
        extra_info="LTE"
        set_4g_cell_info "$lte_mcc" "$lte_mnc" "$lte_tac" "$lte_cell_id" "$lte_earfcn" \
            "$lte_physical_cell_id" "$lte_band" "$lte_ul_bandwidth" "$lte_dl_bandwidth" \
            "$lte_rsrp" "$lte_rsrq" "$lte_sinr" "$lte_rssnr" "$lte_rxlev"
        add_bar_info_entry "RSSI" "$lte_rssi" "Received Signal Strength Indicator" -120 -20 dBm
        add_plain_info_entry "CQI" "$lte_cql" "Channel Quality Indicator"
        add_plain_info_entry "TX Power" "$lte_tx_power" "TX Power"
        add_plain_info_entry "Srxlev" "$lte_srxlev" "Serving Cell Receive Level"
        ;;
    "WCDMA Mode")
        set_3g_cell_info "$wcdma_mcc" "$wcdma_mnc" "$wcdma_lac" "$wcdma_cell_id" \
            "$wcdma_uarfcn" "$wcdma_psc" "" "" "" "$wcdma_rscp" "" "$wcdma_ecio" "" "$wcdma_rac"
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
    local response lte nr5g_nsa rat ca_response ca_scc_info
    local network_mode status

    response=$(cmd_qeng_servingcell "$at_port")
    lte=$(echo "$response" | grep '+QENG: "LTE"')
    nr5g_nsa=$(echo "$response" | grep '+QENG: "NR5G-NSA"')
    status="ok"

    json_add_object "current_band"
    json_add_string "vendor" "$_Vendor"

    if [ -n "$lte" ] && [ -n "$nr5g_nsa" ]; then
        network_mode="EN-DC"
        json_add_string "status" "$status"
        json_add_string "network_mode" "$network_mode"
        json_add_array "cells"

        qmodem_add_current_band_cell "pcc" "LTE" \
            "$(get_band "LTE" "$(echo "$lte" | awk -F',' '{print $8}')")" \
            "$(echo "$lte" | awk -F',' '{print $7}')" \
            "EARFCN" \
            "$(echo "$lte" | awk -F',' '{print $6}')" \
            "$(get_bandwidth "LTE" "$(echo "$lte" | awk -F',' '{print $9}')")" \
            "$(get_bandwidth "LTE" "$(echo "$lte" | awk -F',' '{print $10}')")" \
            ""

        qmodem_add_current_band_cell "nsa" "NR" \
            "$(get_band "NR" "$(echo "$nr5g_nsa" | awk -F',' '{print $9}')")" \
            "$(echo "$nr5g_nsa" | awk -F',' '{print $8}')" \
            "NR-ARFCN" \
            "$(echo "$nr5g_nsa" | awk -F',' '{print $4}')" \
            "" \
            "$(get_bandwidth "NR" "$(echo "$nr5g_nsa" | awk -F',' '{print $10}')")" \
            "$(get_scs "$(echo "$nr5g_nsa" | awk -F',' '{print $11}' | tr -d ' \r\t')")"

        json_close_array
    else
        response=$(echo "$response" | grep "+QENG:" | head -n 1)
        rat=$(echo "$response" | awk -F',' '{print $3}' | sed 's/"//g')

        case "$rat" in
            "NR5G-SA")
                network_mode="NR5G-SA"
                ;;
            "LTE"|"CAT-M"|"CAT-NB")
                network_mode="LTE"
                ;;
            "WCDMA")
                network_mode="WCDMA"
                ;;
            *)
                status="not_registered"
                network_mode="$rat"
                ;;
        esac

        json_add_string "status" "$status"
        json_add_string "network_mode" "$network_mode"
        json_add_array "cells"

        case "$rat" in
            "NR5G-SA")
                ca_response=$(cmd_qcainfo "$at_port")
                local gcb_dl_num gcb_ul_num gcb_scs_num
                gcb_dl_num=$(echo "$ca_response" | grep "+QCAINFO:" | grep "PCC" | awk -F',' '{print $3}' | head -n 1 | tr -d ' \r\t')
                [ -z "$gcb_dl_num" ] && gcb_dl_num=$(echo "$response" | awk -F',' '{print $12}' | tr -d ' \r\t')
                gcb_ul_num=""
                if [ "$platform" = "unisoc" ]; then
                    gcb_scs_num=$(echo "$response" | awk -F',' '{print $18}' | tr -d ' \r\t')
                else
                    gcb_scs_num=$(echo "$response" | awk -F',' '{print $16}' | tr -d ' \r\t')
                fi
                qmodem_add_current_band_cell "pcc" "NR" \
                    "$(get_band "NR" "$(echo "$response" | awk -F',' '{print $11}')")" \
                    "$(echo "$response" | awk -F',' '{print $10}')" \
                    "NR-ARFCN" \
                    "$(echo "$response" | awk -F',' '{print $8}')" \
                    "$(get_bandwidth "NR" "$gcb_ul_num")" \
                    "$(get_bandwidth "NR" "$gcb_dl_num")" \
                    "$(get_scs "$gcb_scs_num")"

                ca_scc_info=$(echo "$ca_response" | grep "+QCAINFO:" | grep "SCC")
                while IFS= read -r scc_line; do
                    [ -z "$scc_line" ] && continue
                    qmodem_add_current_band_cell "scc" "NR" \
                        "$(echo "$scc_line" | awk -F',' '{print $4}' | sed 's/"//g' | awk -F'BAND ' '{print $2}')" \
                        "$(echo "$scc_line" | awk -F',' '{print $2}')" \
                        "NR-ARFCN" \
                        "$(echo "$scc_line" | awk -F',' '{print $6}')" \
                        "" \
                        "$(get_bandwidth "NR" "$(echo "$scc_line" | awk -F',' '{print $3}')")" \
                        ""
                done <<EOF
$ca_scc_info
EOF
                ;;
            "LTE"|"CAT-M"|"CAT-NB")
                qmodem_add_current_band_cell "pcc" "LTE" \
                    "$(get_band "LTE" "$(echo "$response" | awk -F',' '{print $10}')")" \
                    "$(echo "$response" | awk -F',' '{print $9}')" \
                    "EARFCN" \
                    "$(echo "$response" | awk -F',' '{print $8}')" \
                    "$(get_bandwidth "LTE" "$(echo "$response" | awk -F',' '{print $11}')")" \
                    "$(get_bandwidth "LTE" "$(echo "$response" | awk -F',' '{print $12}')")" \
                    ""
                ;;
            "WCDMA")
                qmodem_add_current_band_cell "pcc" "WCDMA" \
                    "" \
                    "$(echo "$response" | awk -F',' '{print $8}')" \
                    "UARFCN" \
                    "$(echo "$response" | awk -F',' '{print $9}')" \
                    "" \
                    "" \
                    ""
                ;;
        esac

        json_close_array
    fi

    json_close_object
}

get_current_band_capabilities()
{
    json_add_object "current_band_capabilities"
    json_add_boolean "supported" 1
    json_add_string "vendor" "$_Vendor"
    json_add_string "method" "AT+QENG=\"servingcell\""
    json_add_string "schema" "current_band"
    json_close_object
}

# get sim switch capabilities
sim_switch_capabilities(){
    local response slots slot

    response=$(cmd_quimslot_list_query "$at_port")
    slots=$(printf '%s\n' "$response" | awk -F':' '/\+(QUIMSLOT|QUSIMSLOT):/ {
        value=$2
        gsub(/[(),]/, " ", value)
        print value
        exit
    }')

    json_add_string "supportSwitch" "$([ -n "$slots" ] && echo 1 || echo 0)"
    json_add_array "simSlots"
    for slot in $slots; do
        case "$slot" in
            1|2) json_add_string "" "$slot" ;;
        esac
    done
    json_close_array
}

get_sim_slot(){
    sim_slot=$(quectel_get_sim_slot_value)
    json_add_string "sim_slot" "$sim_slot"
}

set_sim_slot(){
    local sim_slot_param="$1"
    local response current_slot attempt

    case "$sim_slot_param" in
        1|2) ;;
        *)
            json_add_string "result" "Invalid SIM slot: $sim_slot_param"
            return 1
            ;;
    esac

    response=$(cmd_quimslot_set "$at_port" "$sim_slot_param")
    json_add_string "result" "$response"
    qmodem_at_ok "$response" || return 1

    attempt=0
    while [ "$attempt" -lt 5 ]; do
        current_slot=$(quectel_get_sim_slot_value)
        [ "$current_slot" = "$sim_slot_param" ] && {
            json_add_string "sim_slot" "$current_slot"
            return 0
        }
        attempt=$((attempt + 1))
        sleep 1
    done

    json_add_string "sim_slot" "$current_slot"
    return 1
}

get_usage_stats()
{
    local response marker tx_bytes rx_bytes updated_at

    if [ "$platform" = "unisoc" ]; then
        marker="+QGDCNT:"
        response=$(cmd_qgdcnt_query "$at_port")
        tx_bytes=$(echo "$response" | awk -F'[:, ]+' '/\+QGDCNT:/ {gsub(/\r/, "", $2); print $2; exit}')
        rx_bytes=$(echo "$response" | awk -F'[:, ]+' '/\+QGDCNT:/ {gsub(/\r/, "", $3); print $3; exit}')
    else
        marker="+QGDNRCNT:"
        response=$(cmd_qgdnrcnt_query "$at_port")
        tx_bytes=$(echo "$response" | awk -F'[:, ]+' '/\+QGDNRCNT:/ {gsub(/\r/, "", $2); print $2; exit}')
        rx_bytes=$(echo "$response" | awk -F'[:, ]+' '/\+QGDNRCNT:/ {gsub(/\r/, "", $3); print $3; exit}')
    fi

    case "$tx_bytes" in
        ''|*[!0-9]*)
            tx_bytes=0
            ;;
    esac
    case "$rx_bytes" in
        ''|*[!0-9]*)
            rx_bytes=0
            ;;
    esac

    if echo "$response" | grep -q "$marker"; then
        updated_at=$(date +%s)
        json_add_boolean "available" 1
        json_add_int "updated_at" "$updated_at"
        json_add_int "total_rx_bytes" "$rx_bytes"
        json_add_int "total_tx_bytes" "$tx_bytes"
    else
        json_add_boolean "available" 0
        json_add_int "updated_at" 0
        json_add_int "total_rx_bytes" 0
        json_add_int "total_tx_bytes" 0
    fi
}

write_usage_stats()
{
    local response

    if [ "$platform" = "unisoc" ]; then
        response=$(cmd_qaugdcnt_set "$at_port" "30")
    else
        response=$(cmd_qgdnrcnt_set "$at_port" "1")
    fi
    qmodem_at_ok "$response"
}

clear_usage_stats()
{
    local response

    if [ "$platform" = "unisoc" ]; then
        response=$(cmd_qgdcnt_set "$at_port" "0")
    else
        response=$(cmd_qgdnrcnt_set "$at_port" "0")
    fi
    if qmodem_at_ok "$response"; then
        json_add_boolean "result" 1
    else
        json_add_boolean "result" 0
    fi
}

# Async multi-RAT cell scan (AT+QSCAN=1/2/3, detached with flock-based liveness)
_quectel_qscan_file()
{
    printf '/tmp/qmodem_qscan_%s.json' "$config_section"
}

_quectel_qscan_lock_file()
{
    printf '/tmp/qmodem_qscan_%s.lock' "$config_section"
}

_quectel_qscan_new_id()
{
    local now="$1" rand=""
    if [ -r /proc/sys/kernel/random/uuid ]; then
        rand=$(cut -d- -f1 /proc/sys/kernel/random/uuid 2>/dev/null || true)
    fi
    [ -n "$rand" ] || rand="$$"
    printf '%s-%s-%s' "$now" "$$" "$rand"
}

_quectel_qscan_mono_now()
{
    local up=""
    if [ -r /proc/uptime ]; then
        read -r up _ < /proc/uptime 2>/dev/null || true
        up="${up%%.*}"
    fi
    case "$up" in
        ''|*[!0-9]*) date +%s ;;
        *) printf '%s' "$up" ;;
    esac
}

_quectel_qscan_is_running()
{
    local lock_file
    lock_file=$(_quectel_qscan_lock_file)
    [ -e "$lock_file" ] || return 1
    if ( exec 8>>"$lock_file" && flock -n 8 ) 2>/dev/null; then
        return 1
    fi
    return 0
}

_quectel_qscan_normalize_mode()
{
    case "${1:-}" in
        1|lte|LTE)
            QSCAN_MODE_NUM=1
            QSCAN_MODE_NAME="lte"
            QSCAN_TIMEOUT_S=240
            ;;
        2|nr|NR|nr5g|NR5G)
            QSCAN_MODE_NUM=2
            QSCAN_MODE_NAME="nr"
            QSCAN_TIMEOUT_S=240
            ;;
        3|all|ALL|'')
            QSCAN_MODE_NUM=3
            QSCAN_MODE_NAME="all"
            QSCAN_TIMEOUT_S=420
            ;;
        *)
            QSCAN_MODE_NUM=3
            QSCAN_MODE_NAME="all"
            QSCAN_TIMEOUT_S=420
            ;;
    esac
}

_quectel_qscan_extract_field()
{
    local file="$1" key="$2"
    [ -r "$file" ] || return 1
    sed -n "s/.*\"${key}\":\"\([^\"]*\)\".*/\1/p" "$file" | head -n 1
}

_quectel_qscan_extract_num()
{
    local file="$1" key="$2"
    [ -r "$file" ] || return 1
    sed -n "s/.*\"${key}\":\([0-9][0-9]*\).*/\1/p" "$file" | head -n 1
}

_quectel_qscan_write()
{
    local out_file="$1" json_payload="$2" tmp
    tmp="${out_file}.tmp.$$"
    printf '%s\n' "$json_payload" > "$tmp" && mv -f "$tmp" "$out_file" || { rm -f "$tmp"; return 1; }
}

_quectel_parse_qscan_json()
{
    # Output JSON array of scanned cells from +QSCAN: "<RAT>",<mcc>,<mnc>,<freq>,<pci>,<rsrp>,<rsrq>,<srxlev>[,<scs>][,<cellid>,<tac>,<bandwidth>,<band>]
    awk '
        function esc(s) { gsub(/\\/,"\\\\",s); gsub(/"/,"\\\"",s); return s }
        function clean(s) { gsub(/^[ \t"]+|[ \t"]+$/, "", s); return s }
        function valid(s) { return (s != "" && s != "-") }
        /\+QSCAN:/ {
            line = $0
            sub(/^[^:]*:[ \t]*/, "", line)
            gsub(/\r/, "", line)
            n = split(line, f, ",")
            if (n < 5) next
            rat = clean(f[1])
            mcc = clean(f[2])
            mnc = clean(f[3])
            freq = clean(f[4])
            pci = clean(f[5])
            rsrp = (n >= 6 ? clean(f[6]) : "")
            rsrq = (n >= 7 ? clean(f[7]) : "")
            srxlev = (n >= 8 ? clean(f[8]) : "")
            scs = ""; cellid = ""; tac = ""; bandwidth = ""; band = ""
            if (rat ~ /NR/) {
                scs_raw = (n >= 9 ? clean(f[9]) : "")
                if (scs_raw ~ /^[0-9]+$/) scs = scs_raw
                if (n >= 10) cellid = clean(f[10])
                if (n >= 11) tac = clean(f[11])
                if (n >= 12) bandwidth = clean(f[12])
                if (n >= 13) band = clean(f[13])
            } else if (rat ~ /LTE/) {
                if (n >= 13) {
                    cellid = clean(f[10])
                    tac = clean(f[11])
                    bandwidth = clean(f[12])
                    band = clean(f[13])
                } else if (n == 12) {
                    cellid = clean(f[9])
                    tac = clean(f[10])
                    bandwidth = clean(f[11])
                    band = clean(f[12])
                }
            }
            if (count > 0) printf ","
            printf "{\"rat\":\"%s\",\"mcc\":\"%s\",\"mnc\":\"%s\",\"arfcn\":\"%s\",\"pci\":\"%s\",\"rsrp\":\"%s\",\"rsrq\":\"%s\"", \
                esc(rat), esc(mcc), esc(mnc), esc(freq), esc(pci), esc(rsrp), esc(rsrq)
            if (valid(srxlev)) printf ",\"srxlev\":\"%s\"", esc(srxlev)
            if (valid(scs)) printf ",\"scs\":\"%s\"", esc(scs)
            if (valid(cellid)) printf ",\"cellid\":\"%s\"", esc(cellid)
            if (valid(tac)) printf ",\"tac\":\"%s\"", esc(tac)
            if (valid(bandwidth)) printf ",\"bandwidth\":\"%s\"", esc(bandwidth)
            if (valid(band)) printf ",\"band\":\"%s\"", esc(band)
            printf "}"
            count++
        }'
}

_quectel_qscan_classify_status()
{
    local raw="$1" rc="$2" has_ok=0 has_err=0
    printf '%s\n' "$raw" | tr -d '\r' | grep -qE '^[[:space:]]*OK[[:space:]]*$' && has_ok=1
    printf '%s\n' "$raw" | tr -d '\r' | grep -qiE '^[[:space:]]*(ERROR|\+CM[ES] ERROR|COMMAND NOT SUPPORT|NO CARRIER|NO DIALTONE|NO ANSWER|BUSY|FAIL|NOK)([[:space:]:].*)?$' && has_err=1
    if [ "$has_err" -eq 1 ]; then
        QSCAN_STATUS="error"
    elif [ "$has_ok" -eq 1 ] && [ "$rc" -eq 0 ]; then
        QSCAN_STATUS="done"
    elif [ "$rc" -eq 124 ] || [ "$rc" -eq 137 ] || [ "$rc" -eq 255 ] || [ "$rc" -eq 0 ]; then
        QSCAN_STATUS="timeout"
    else
        QSCAN_STATUS="error"
    fi
}

start_cell_scan()
{
    local req_mode="${1:-${scan_mode:-}}" out_file lock_file now mono_now mode_num mode_name timeout_s scan_id
    local cur_status cur_scan_id cur_mode cur_started cur_updated cur_started_mono cur_timeout cur_elapsed attempt
    if [ "$platform" != "qualcomm" ]; then
        qmodem_select_result
        json_add_string "status" "unsupported"
        json_add_string "error" "QSCAN is only supported on Qualcomm Quectel modems"
        json_close_object
        return 0
    fi
    if command -v ubus >/dev/null 2>&1; then
        local voip_state
        voip_state=$(ubus -t 2 call qmodem_voip status "{\"modem_id\":\"${config_section}\"}" 2>/dev/null | jsonfilter -e '@.state' 2>/dev/null || true)
        case "$voip_state" in
            outgoing_setup|incoming_ringing|early_media|active|terminating)
                qmodem_select_result
                json_add_string "status" "busy"
                json_add_string "error" "Cannot run cell scan while a voice call is active"
                json_add_boolean "retryable" 1
                json_close_object
                return 0
                ;;
        esac
    fi
    _quectel_qscan_normalize_mode "$req_mode"
    mode_num="$QSCAN_MODE_NUM"
    mode_name="$QSCAN_MODE_NAME"
    timeout_s="$QSCAN_TIMEOUT_S"
    out_file=$(_quectel_qscan_file)
    lock_file=$(_quectel_qscan_lock_file)
    now=$(date +%s)
    mono_now=$(_quectel_qscan_mono_now)

    if ! ( : >>"$lock_file" ) 2>/dev/null; then
        qmodem_select_result
        json_add_string "status" "error"
        json_add_string "error" "Failed to open QSCAN lock file"
        json_close_object
        return 0
    fi

    exec 8>>"$lock_file"
    if ! flock -n 8; then
        exec 8>&-
        cur_status=""
        cur_scan_id=""
        attempt=0
        while [ "$attempt" -lt 3 ]; do
            cur_status=$(_quectel_qscan_extract_field "$out_file" "status" || true)
            if [ "$cur_status" = "running" ]; then
                cur_scan_id=$(_quectel_qscan_extract_field "$out_file" "scan_id" || true)
                [ -n "$cur_scan_id" ] && break
            fi
            usleep 50000 2>/dev/null || sleep 1
            attempt=$((attempt + 1))
        done
        if [ "$cur_status" != "running" ] || [ -z "$cur_scan_id" ]; then
            qmodem_select_result
            json_add_string "status" "busy"
            json_add_string "error" "Previous cell scan is finishing or lock is busy; please retry"
            json_add_boolean "retryable" 1
            json_close_object
            return 0
        fi
        cur_mode=$(_quectel_qscan_extract_field "$out_file" "mode" || true)
        cur_started=$(_quectel_qscan_extract_num "$out_file" "started_at" || true)
        cur_updated=$(_quectel_qscan_extract_num "$out_file" "updated_at" || true)
        cur_started_mono=$(_quectel_qscan_extract_num "$out_file" "started_mono" || true)
        cur_timeout=$(_quectel_qscan_extract_num "$out_file" "timeout_s" || true)
        [ -n "$cur_mode" ] || cur_mode="$mode_name"
        case "$cur_started" in ''|*[!0-9]*) cur_started="$now" ;; esac
        case "$cur_updated" in ''|*[!0-9]*) cur_updated="$now" ;; esac
        case "$cur_started_mono" in ''|*[!0-9]*) cur_started_mono=0 ;; esac
        case "$cur_timeout" in ''|*[!0-9]*) cur_timeout="$timeout_s" ;; esac
        cur_elapsed=0
        if [ "$cur_started_mono" -gt 0 ] && [ "$mono_now" -ge "$cur_started_mono" ]; then
            cur_elapsed=$((mono_now - cur_started_mono))
        elif [ "$cur_started" -gt 0 ] && [ "$now" -ge "$cur_started" ]; then
            cur_elapsed=$((now - cur_started))
        fi
        qmodem_select_result
        json_add_string "status" "running"
        json_add_string "mode" "$cur_mode"
        json_add_string "scan_id" "$cur_scan_id"
        json_add_boolean "already_running" 1
        json_add_int "started_at" "$cur_started"
        json_add_int "updated_at" "$cur_updated"
        json_add_int "server_time" "$now"
        json_add_int "elapsed_s" "$cur_elapsed"
        json_add_int "timeout_s" "$cur_timeout"
        json_close_object
        return 0
    fi

    scan_id=$(_quectel_qscan_new_id "$now")
    if ! _quectel_qscan_write "$out_file" "{\"scan_id\":\"${scan_id}\",\"status\":\"running\",\"mode\":\"${mode_name}\",\"started_at\":${now},\"updated_at\":${now},\"started_mono\":${mono_now},\"updated_mono\":${mono_now},\"timeout_s\":${timeout_s},\"cells\":[]}"; then
        exec 8>&-
        qmodem_select_result
        json_add_string "status" "error"
        json_add_string "error" "Failed to write QSCAN state file"
        json_close_object
        return 0
    fi

    (
        local raw rc ts mono_ts cells cur_id
        rc=0
        raw=$(cmd_qscan_full "$at_port" "$mode_num" 8>&- 2>/dev/null) || rc=$?
        ts=$(date +%s)
        mono_ts=$(_quectel_qscan_mono_now)
        cells=$(printf '%s\n' "$raw" | _quectel_parse_qscan_json)
        _quectel_qscan_classify_status "$raw" "$rc"
        cur_id=$(_quectel_qscan_extract_field "$out_file" "scan_id" || true)
        if [ -z "$cur_id" ] || [ "$cur_id" = "$scan_id" ]; then
            if [ "$QSCAN_STATUS" = "done" ]; then
                _quectel_qscan_write "$out_file" "{\"scan_id\":\"${scan_id}\",\"status\":\"done\",\"mode\":\"${mode_name}\",\"started_at\":${now},\"updated_at\":${ts},\"started_mono\":${mono_now},\"updated_mono\":${mono_ts},\"timeout_s\":${timeout_s},\"cells\":[${cells}]}"
            else
                _quectel_qscan_write "$out_file" "{\"scan_id\":\"${scan_id}\",\"status\":\"${QSCAN_STATUS}\",\"mode\":\"${mode_name}\",\"started_at\":${now},\"updated_at\":${ts},\"started_mono\":${mono_now},\"updated_mono\":${mono_ts},\"timeout_s\":${timeout_s},\"cells\":[]}"
            fi
        fi
    ) </dev/null >/dev/null 2>&1 &
    exec 8>&-

    qmodem_select_result
    json_add_string "status" "running"
    json_add_string "mode" "$mode_name"
    json_add_string "scan_id" "$scan_id"
    json_add_int "started_at" "$now"
    json_add_int "updated_at" "$now"
    json_add_int "server_time" "$now"
    json_add_int "elapsed_s" 0
    json_add_int "timeout_s" "$timeout_s"
    json_close_object
}

get_cell_scan()
{
    local out_file lock_file status now mono_now cur_scan_id cur_updated cur_updated_mono cur_started cur_started_mono cur_mode cur_timeout age elapsed_s
    out_file=$(_quectel_qscan_file)
    lock_file=$(_quectel_qscan_lock_file)
    now=$(date +%s)
    mono_now=$(_quectel_qscan_mono_now)
    if [ -r "$out_file" ]; then
        status=$(_quectel_qscan_extract_field "$out_file" "status" || true)
        if [ "$status" = "running" ] && ! _quectel_qscan_is_running; then
            (
                exec 8>>"$lock_file" || exit 0
                flock -n 8 || exit 0
                status=$(_quectel_qscan_extract_field "$out_file" "status" || true)
                [ "$status" = "running" ] || exit 0
                cur_scan_id=$(_quectel_qscan_extract_field "$out_file" "scan_id" || true)
                cur_updated_mono=$(_quectel_qscan_extract_num "$out_file" "updated_mono" || true)
                cur_updated=$(_quectel_qscan_extract_num "$out_file" "updated_at" || true)
                case "$cur_updated_mono" in ''|*[!0-9]*) cur_updated_mono=0 ;; esac
                case "$cur_updated" in ''|*[!0-9]*) cur_updated=0 ;; esac
                if [ "$cur_updated_mono" -gt 0 ]; then
                    if [ "$mono_now" -ge "$cur_updated_mono" ]; then
                        age=$((mono_now - cur_updated_mono))
                    else
                        age=0
                    fi
                else
                    age=$((now - cur_updated))
                fi
                if [ "$age" -ge 5 ]; then
                    cur_mode=$(_quectel_qscan_extract_field "$out_file" "mode" || true)
                    cur_started=$(_quectel_qscan_extract_num "$out_file" "started_at" || true)
                    cur_started_mono=$(_quectel_qscan_extract_num "$out_file" "started_mono" || true)
                    cur_timeout=$(_quectel_qscan_extract_num "$out_file" "timeout_s" || true)
                    [ -n "$cur_mode" ] || cur_mode="all"
                    case "$cur_started" in ''|*[!0-9]*) cur_started="$cur_updated" ;; esac
                    case "$cur_started_mono" in ''|*[!0-9]*) cur_started_mono=0 ;; esac
                    case "$cur_timeout" in ''|*[!0-9]*) cur_timeout=420 ;; esac
                    _quectel_qscan_write "$out_file" "{\"scan_id\":\"${cur_scan_id}\",\"status\":\"timeout\",\"mode\":\"${cur_mode}\",\"started_at\":${cur_started},\"updated_at\":${now},\"started_mono\":${cur_started_mono},\"updated_mono\":${mono_now},\"timeout_s\":${cur_timeout},\"cells\":[]}"
                fi
            ) 2>/dev/null || true
        fi
        cur_started_mono=$(_quectel_qscan_extract_num "$out_file" "started_mono" || true)
        cur_started=$(_quectel_qscan_extract_num "$out_file" "started_at" || true)
        case "$cur_started_mono" in ''|*[!0-9]*) cur_started_mono=0 ;; esac
        case "$cur_started" in ''|*[!0-9]*) cur_started=0 ;; esac
        elapsed_s=0
        if [ "$cur_started_mono" -gt 0 ] && [ "$mono_now" -ge "$cur_started_mono" ]; then
            elapsed_s=$((mono_now - cur_started_mono))
        elif [ "$cur_started" -gt 0 ] && [ "$now" -ge "$cur_started" ]; then
            elapsed_s=$((now - cur_started))
        fi
        sed "1s/^{/{\"server_time\":${now},\"elapsed_s\":${elapsed_s},/" "$out_file"
    else
        printf '{"server_time":%s,"elapsed_s":0,"scan_id":"","status":"idle","updated_at":0,"cells":[]}\n' "$now"
    fi
}
