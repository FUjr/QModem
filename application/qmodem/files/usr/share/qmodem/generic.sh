#!/bin/sh
SCRIPT_DIR="${QMODEM_HOME:-/usr/share/qmodem}"
source "${QMODEM_JSHN:-/usr/share/libubox/jshn.sh}"
source "${SCRIPT_DIR}/modem_util.sh"
add_plain_info_entry()
{
    key=$1
    value=$2
    key_full_name=$3
    class_overwrite=${4:-}
    if [ -n "$class_overwrite" ]; then
        class="$class_overwrite"
    fi
    if [ -z "$value" ]; then
        return
    fi
    json_add_object ""
    json_add_string  key "$key"
    json_add_string  value "$value"
    json_add_string "full_name" "$key_full_name"
    json_add_string "type" "plain_text"
    if [ -n "${class:-}" ]; then
        json_add_string "class" "$class"
        json_add_string "class_origin" "$class"
    fi
    if [ -n "${extra_info:-}" ]; then
        json_add_string "extra_info" "$extra_info"
    fi
    json_close_object
}

# Parse 3GPP TS 27.007 §7.1 +CNUM: <alpha1>,<number1>,<type1>[,...]
# Skips quoted/unquoted <alpha1> (including commas inside quotes), strips outer
# quotes from <number1>, and requires at least one digit.
qmodem_parse_cnum()
{
    tr -d '\r' | awk '
    /^[[:space:]]*\+CNUM:[[:space:]]*/ {
        line = $0
        sub(/^[[:space:]]*\+CNUM:[[:space:]]*/, "", line)

        # Field 1: <alpha1> (may be quoted with embedded commas, unquoted, or empty)
        if (substr(line, 1, 1) == "\"") {
            rest = substr(line, 2)
            pos = 1
            len = length(rest)
            found = 0
            while (pos <= len) {
                ch = substr(rest, pos, 1)
                if (ch == "\"") {
                    line = substr(rest, pos + 1)
                    found = 1
                    break
                }
                pos++
            }
            if (!found) next
            if (line !~ /^[[:space:]]*,/) next
            sub(/^[[:space:]]*,[[:space:]]*/, "", line)
        } else {
            comma = index(line, ",")
            if (comma == 0) next
            line = substr(line, comma + 1)
            sub(/^[[:space:]]*/, "", line)
        }

        # Field 2: <number1>
        if (substr(line, 1, 1) == "\"") {
            rest = substr(line, 2)
            q = index(rest, "\"")
            if (q == 0) next
            num = substr(rest, 1, q - 1)
        } else {
            comma = index(line, ",")
            if (comma > 0)
                num = substr(line, 1, comma - 1)
            else
                num = line
        }

        sub(/^[[:space:]]+/, "", num)
        sub(/[[:space:]]+$/, "", num)
        if (num ~ /[0-9]/) {
            print num
            exit
        }
    }'
}

# Resolve optional UCI fallback SIM phone number bound by normalized ICCID.
# Runs in a subshell so config_load never clobbers caller UCI state.
qmodem_lookup_sim_number_by_iccid()
(
    target=$(printf '%s' "${1:-}" | tr -d ' \t\r\n-' | tr 'a-f' 'A-F')
    [ "${#target}" -ge 10 ] || exit 0
    lib_fn="${QMODEM_LIB_FUNCTIONS:-/lib/functions.sh}"
    [ -r "$lib_fn" ] || exit 0
    . "$lib_fn"
    _qmodem_sim_match=""
    _qmodem_match_sim_card()
    {
        [ -z "$_qmodem_sim_match" ] || return 0
        local cfg="$1" cfg_iccid cfg_num norm_iccid
        config_get cfg_iccid "$cfg" iccid ""
        config_get cfg_num "$cfg" sim_number ""
        norm_iccid=$(printf '%s' "$cfg_iccid" | tr -d ' \t\r\n-' | tr 'a-f' 'A-F')
        cfg_num=$(printf '%s' "$cfg_num" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        if [ -n "$norm_iccid" ] && [ "$norm_iccid" = "$target" ] && [ -n "$cfg_num" ]; then
            _qmodem_sim_match="$cfg_num"
        fi
    }
    config_load qmodem 2>/dev/null || exit 0
    config_foreach _qmodem_match_sim_card sim-card
    if [ -n "$_qmodem_sim_match" ]; then
        printf '%s\n' "$_qmodem_sim_match"
    fi
    exit 0
)

# Emit "SIM Number": hardware AT+CNUM always takes priority; fallback to UCI sim-card by ICCID.
qmodem_add_sim_number_entry()
{
    local num="${1:-}" iccid="${2:-}"
    if [ -z "$num" ] && [ -n "$iccid" ]; then
        num=$(qmodem_lookup_sim_number_by_iccid "$iccid")
    fi
    add_plain_info_entry "SIM Number" "$num" "SIM Number"
}

add_warning_message_entry()
{
    key=$1
    value=$2
    key_full_name=$3
    class_overwrite=${4:-}
    if [ -n "$class_overwrite" ]; then
        class="$class_overwrite"
    fi
    if [ -z "$value" ]; then
        return
    fi
    json_add_object ""
    json_add_string  key "$key"
    json_add_string  value "$value"
    json_add_string "full_name" "$key_full_name"
    json_add_string "type" "warning_message"
    json_add_string "class" "warning"
    json_add_string "class_origin" "warning"
    if [ -n "${extra_info:-}" ]; then
        json_add_string "extra_info" "$extra_info"
    fi
    json_close_object
}

add_bar_info_entry()
{
    key=$1
    value=$2
    key_full_name=$3
    min_value=$4
    max_value=$5
    unit=$6
    class_overwrite=${7:-}
    if [ -n "$class_overwrite" ]; then
        class="$class_overwrite"
    fi
    if [ -z "$value" ]; then
        return
    fi
    json_add_object ""
    json_add_string  key "$key"
    json_add_string  value "$value"
    json_add_string  min_value "$min_value"
    json_add_string  max_value "$max_value"
    json_add_string "full_name" "$key_full_name"
    json_add_string "unit" "$unit"
    json_add_string "type" "progress_bar"
    if [ -n "${class:-}" ]; then
        json_add_string "class" "$class"
        json_add_string "class_origin" "$class"
    fi
    if [ -n "${extra_info:-}" ]; then
        json_add_string "extra_info" "$extra_info"
    fi
    json_close_object
}

add_speed_entry()
{
    type=$1
    rate=$2
    if [ -z "$rate" ]; then
        return
    fi
    rate=`rate_convert $rate`
    case $type in
        "rx")
            add_plain_info_entry "Rx Rate" "$rate" "Receive Rate"
            ;;
        "tx")
            add_plain_info_entry "Tx Rate" "$rate" "Transmit Rate"
            ;;
        *)
            return
            ;;
    esac

}

add_avalible_band_entry()
{
    band_id=$1
    band_name=$2
    if [ -z "$band_id" ] || [ -z "$band_name" ]; then
        return
    fi
    json_add_object ""
    json_add_string  band_id "$band_id"
    json_add_string  band_name "$band_name"
    json_add_string "type" "avalible_band"
    json_close_object
}

qmodem_band_clean_value()
{
    echo "$1" | tr -d '\r" ' | sed 's/^-$//'
}

qmodem_current_band_name()
{
    local rat="$1"
    local band="$2"

    [ -z "$band" ] && return

    case "$rat" in
        "NR"|"NR5G-SA"|"NR5G-NSA")
            echo "NR n$band"
            ;;
        "LTE"|"CAT-M"|"CAT-NB"|"eMTC"|"NB-IoT")
            echo "LTE B$band"
            ;;
        "WCDMA"|"UMTS")
            echo "WCDMA Band $band"
            ;;
        *)
            echo "$band"
            ;;
    esac
}

qmodem_add_current_band_cell()
{
    local role="$1"
    local rat="$2"
    local band="$(qmodem_band_clean_value "$3")"
    local channel="$(qmodem_band_clean_value "$4")"
    local channel_type="$5"
    local pci="$(qmodem_band_clean_value "$6")"
    local ul_bandwidth="$(qmodem_band_clean_value "$7")"
    local dl_bandwidth="$(qmodem_band_clean_value "$8")"
    local scs="$(qmodem_band_clean_value "$9")"
    local band_name="$(qmodem_current_band_name "$rat" "$band")"

    [ -z "$band" ] && [ -z "$channel" ] && [ -z "$pci" ] && return

    json_add_object ""
    json_add_string "role" "$role"
    json_add_string "rat" "$rat"
    json_add_string "band" "$band"
    json_add_string "band_name" "$band_name"
    json_add_string "channel" "$channel"
    json_add_string "channel_type" "$channel_type"
    json_add_string "pci" "$pci"
    json_add_string "ul_bandwidth" "$ul_bandwidth"
    json_add_string "dl_bandwidth" "$dl_bandwidth"
    json_add_string "scs" "$scs"
    json_close_object
}

get_current_band()
{
    json_add_object "current_band"
    json_add_string "status" "unsupported"
    json_add_string "vendor" "$_Vendor"
    json_add_string "network_mode" ""
    json_add_array "cells"
    json_close_array
    json_close_object
}

get_current_band_capabilities()
{
    json_add_object "current_band_capabilities"
    json_add_boolean "supported" 0
    json_add_string "vendor" "$_Vendor"
    json_add_string "method" ""
    json_add_string "schema" "current_band"
    json_close_object
}

# Helper function for 3G cell info
# Usage: set_3g_cell_info mcc mnc lac cell_id uarfcn psc band ul_bw dl_bw rscp rsrq ecio rxlev rac
set_3g_cell_info() {
    local mcc="$1"
    local mnc="$2"
    local lac="$3"
    local cell_id="$4"
    local uarfcn="$5"
    local psc="$6"
    local band="$7"
    local ul_bw="$8"
    local dl_bw="$9"
    local rscp="${10}"
    local rsrq="${11}"
    local ecio="${12}"
    local rxlev="${13}"
    local rac="${14}"
    
    add_plain_info_entry "MCC" "$mcc" "Mobile Country Code"
    add_plain_info_entry "MNC" "$mnc" "Mobile Network Code"
    add_plain_info_entry "LAC" "$lac" "Location Area Code"
    add_plain_info_entry "Cell ID" "$cell_id" "Cell ID"
    add_plain_info_entry "UARFCN" "$uarfcn" "UTRA Absolute Radio Frequency Channel Number"
    add_plain_info_entry "PSC" "$psc" "Primary Scrambling Code"
    add_plain_info_entry "Band" "$band" "Band"
    add_plain_info_entry "UL Bandwidth" "$ul_bw" "UL Bandwidth"
    add_plain_info_entry "DL Bandwidth" "$dl_bw" "DL Bandwidth"
    add_bar_info_entry "RSCP" "$rscp" "Received Signal Code Power" -120 -25 dBm
    add_bar_info_entry "RSRQ" "$rsrq" "Reference Signal Received Quality" -19.5 -3 dB
    add_plain_info_entry "Ec/Io" "$ecio" "Ec/Io"
    add_bar_info_entry "RxLev" "$rxlev" "Received Signal Level" -120 -25 dBm
    add_plain_info_entry "RAC" "$rac" "Routing Area Code"
    
    unset extra_info
}

# Helper function for 4G cell info
# Usage: set_4g_cell_info mcc mnc tac cell_id earfcn pci band ul_bw dl_bw rsrp rsrq sinr rssnr rxlev
set_4g_cell_info() {
    local mcc="$1"
    local mnc="$2"
    local tac="$3"
    local cell_id="$4"
    local earfcn="$5"
    local pci="$6"
    local band="$7"
    local ul_bw="$8"
    local dl_bw="$9"
    local rsrp="${10}"
    local rsrq="${11}"
    local sinr="${12}"
    local rssnr="${13}"
    local rxlev="${14}"
    
    add_plain_info_entry "MCC" "$mcc" "Mobile Country Code"
    add_plain_info_entry "MNC" "$mnc" "Mobile Network Code"
    add_plain_info_entry "TAC" "$tac" "Tracking Area Code"
    add_plain_info_entry "Cell ID" "$cell_id" "Cell ID"
    add_plain_info_entry "Physical Cell ID" "$pci" "Physical Cell ID"
    add_plain_info_entry "EARFCN" "$earfcn" "E-UTRA Absolute Radio Frequency Channel Number"
    add_plain_info_entry "Band" "$band" "Band"
    add_plain_info_entry "UL Bandwidth" "$ul_bw" "UL Bandwidth"
    add_plain_info_entry "DL Bandwidth" "$dl_bw" "DL Bandwidth"
    add_bar_info_entry "RSRP" "$rsrp" "Reference Signal Received Power" -140 -44 dBm
    add_bar_info_entry "RSRQ" "$rsrq" "Reference Signal Received Quality" -19.5 -3 dB
    add_bar_info_entry "SINR" "$sinr" "Signal to Interference plus Noise Ratio" 0 30 dB
    add_plain_info_entry "RSSNR" "$rssnr" "Radio Signal Strength Noise Ratio"
    add_bar_info_entry "RxLev" "$rxlev" "Received Signal Level" -120 -25 dBm
    
    unset extra_info
}

# Helper function for 5G cell info
# Usage: set_5g_cell_info mcc mnc tac cell_id arfcn pci band ul_bw dl_bw rsrp rsrq sinr rssnr rxlev
set_5g_cell_info() {
    local mcc="$1"
    local mnc="$2"
    local tac="$3"
    local cell_id="$4"
    local arfcn="$5"
    local pci="$6"
    local band="$7"
    local ul_bw="$8"
    local dl_bw="$9"
    local rsrp="${10}"
    local rsrq="${11}"
    local sinr="${12}"
    local rssnr="${13}"
    local rxlev="${14}"
    
    add_plain_info_entry "MCC" "$mcc" "Mobile Country Code"
    add_plain_info_entry "MNC" "$mnc" "Mobile Network Code"
    add_plain_info_entry "TAC" "$tac" "Tracking Area Code"
    add_plain_info_entry "Cell ID" "$cell_id" "Cell ID"
    add_plain_info_entry "Physical Cell ID" "$pci" "Physical Cell ID"
    add_plain_info_entry "ARFCN" "$arfcn" "Absolute Radio-Frequency Channel Number"
    add_plain_info_entry "Band" "$band" "Band"
    add_plain_info_entry "UL Bandwidth" "$ul_bw" "UL Bandwidth"
    add_plain_info_entry "DL Bandwidth" "$dl_bw" "DL Bandwidth"
    add_bar_info_entry "RSRP" "$rsrp" "Reference Signal Received Power" -140 -44 dBm
    add_bar_info_entry "RSRQ" "$rsrq" "Reference Signal Received Quality" -19.5 -3 dB
    add_bar_info_entry "SINR" "$sinr" "Signal to Interference plus Noise Ratio" 0 30 dB
    add_plain_info_entry "RSSNR" "$rssnr" "Radio Signal Strength Noise Ratio"
    add_bar_info_entry "RxLev" "$rxlev" "Received Signal Level" -120 -25 dBm
    
    unset extra_info
}

# Helper function to add CA (Carrier Aggregation) info
# Usage: add_ca_info rat ca_arfcn ca_pci ca_band ca_ul_bw ca_dl_bw
# rat should be "4G" or "5G"
add_ca_info() {
    local rat="$1"
    local ca_arfcn="$2"
    local ca_pci="$3"
    local ca_band="$4"
    local ca_ul_bw="$5"
    local ca_dl_bw="$6"
    
    [ -z "$ca_arfcn" ] && [ -z "$ca_pci" ] && [ -z "$ca_band" ] && return
    
    case "$rat" in
        "4G")
            extra_info="CA-LTE"
            local arfcn_label="EARFCN (CA)"
            ;;
        "5G")
            extra_info="CA-NR"
            local arfcn_label="ARFCN (CA)"
            ;;
        *)
            return
            ;;
    esac
    
    add_plain_info_entry "Physical Cell ID (CA)" "$ca_pci" "Physical Cell ID (CA)"
    add_plain_info_entry "$arfcn_label" "$ca_arfcn" "$arfcn_label"
    add_plain_info_entry "Band (CA)" "$ca_band" "Band (CA)"
    add_plain_info_entry "UL Bandwidth (CA)" "$ca_ul_bw" "UL Bandwidth (CA)"
    add_plain_info_entry "DL Bandwidth (CA)" "$ca_dl_bw" "DL Bandwidth (CA)"
    
    unset extra_info
}

get_driver()
{
    local mode=""
    local modem_root="${modem_path:-}"
    [ -n "$modem_root" ] || {
        echo unknown
        return
    }
    # Determine the protocol from the selected data endpoint, not driver order.
    local endpoint endpoint_driver endpoint_path
    local sysroot="${QMODEM_SYSFS_ROOT:-/sys}"
    endpoint=$("${SCRIPT_DIR:-/usr/share/qmodem}/modem_netdev.sh" "${modem_config:-$config_section}" 2>/dev/null)
    if [ -n "$endpoint" ]; then
        endpoint_path=$(readlink -f "$sysroot/class/net/$endpoint")
        endpoint_driver=$(basename "$(readlink -f "$sysroot/class/net/$endpoint/device/driver")")
        case "$endpoint_driver" in
            mhi_net) echo qmi; return;;
            mhi_wwan_mbim) echo mbim; return;;
        esac
        # Native WWAN links may be parented to the controller, not its channel.
        case "$endpoint_path" in
            */mhi*/net/*|*/mhi*/wwan/*)
                local channel
                for channel in "$modem_root"/mhi*/mhi*_IP_HW0_MBIM; do
                    [ "$(basename "$(readlink -f "$channel/driver")")" = mhi_wwan_mbim ] || continue
                    echo mbim; return
                done
                ;;
        esac
    fi
    for i in $(find "$modem_root" -name driver);do
        lsfile=$(ls -l $i)
        type=${lsfile:0:1}
        if [ "$type" == "l" ];then
            link=$(basename $(ls -l $i | awk '{print $11}'))
            case $link in
                "mtk_t7xx")
                    mode="mtk_pcie"
                    break
                    ;;
                "qmi_wwan"*) 
                    mode="qmi"
                    break
                ;;
                "cdc_mbim")
                    mode="mbim"
                    break
                    ;;
                "cdc_ncm")
                    mode="ncm"
                    break
                    ;;
                "cdc_ether")
                    mode="ecm"
                    break
                    ;;
                "rndis_host")
                    mode="rndis"
                    break
                    ;;
                "mhi_netdev")
                    mode="mhi"
                    break
                    ;;
                *)
                    if [ -z "$mode" ]; then
                        mode="unknown"
                    fi
                ;;
            esac
        fi
    done
    echo "${mode:-unknown}"
}

get_dns()
{
    [ -z "$pdp_index" ] && {
        pdp_index="1"
    }

    local public_dns1_ipv4="223.5.5.5"
    local public_dns2_ipv4="119.29.29.29"
    local public_dns1_ipv6="2400:3200::1" #下一代互联网北京研究中心：240C::6666，阿里：2400:3200::1，腾讯：2402:4e00::
    local public_dns2_ipv6="2402:4e00::"

    local response ipv4_dns1 ipv4_dns2 ipv6_dns1 ipv6_dns2
    if [ "${vendor:-${manufacturer:-}}" = "fibocom" ]; then
        response=$(cmd_gtdns "$at_port" "$pdp_index" | grep "+GTDNS: ")
        ipv4_dns1=$(echo "${response}" | awk -F'"' '{print $2}' | awk -F',' '{print $1}')
        ipv4_dns2=$(echo "${response}" | awk -F'"' '{print $4}' | awk -F',' '{print $1}')
        ipv6_dns1=$(echo "${response}" | awk -F'"' '{print $2}' | awk -F',' '{print $2}')
        ipv6_dns2=$(echo "${response}" | awk -F'"' '{print $4}' | awk -F',' '{print $2}')
    else
        response=$(cmd_cgcontrdp "$at_port" "$pdp_index" 2>/dev/null | tr -d '\r' | grep '+CGCONTRDP:')
        if [ -n "$response" ]; then
            ipv4_dns1=$(printf '%s\n' "$response" | awk -F',' '{print $6}' | tr -d ' "' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1)
            ipv4_dns2=$(printf '%s\n' "$response" | awk -F',' '{print $7}' | tr -d ' "' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1)
            ipv6_dns1=$(printf '%s\n' "$response" | awk -F',' '{print $6}' | tr -d ' "' | grep -E '^([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}$' | head -n 1)
            ipv6_dns2=$(printf '%s\n' "$response" | awk -F',' '{print $7}' | tr -d ' "' | grep -E '^([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}$' | head -n 1)
        fi
    fi

    [ -z "$ipv4_dns1" ] && ipv4_dns1="${public_dns1_ipv4}"
    [ -z "$ipv4_dns2" ] && ipv4_dns2="${public_dns2_ipv4}"
    [ -z "$ipv6_dns1" ] && ipv6_dns1="${public_dns1_ipv6}"
    [ -z "$ipv6_dns2" ] && ipv6_dns2="${public_dns2_ipv6}"
    json_add_object "dns"
    json_add_string "ipv4_dns1" "$ipv4_dns1"
    json_add_string "ipv4_dns2" "$ipv4_dns2"
    json_add_string "ipv6_dns1" "$ipv6_dns1"
    json_add_string "ipv6_dns2" "$ipv6_dns2"
    json_close_object
}

get_sim_status()
{
    local sim_status
    case $1 in
        "") 
            sim_status="miss"
            sim_state_code=0
            ;;
        *"ERROR"*) 
            sim_status="miss"
            sim_state_code=0
            ;;
        *"READY"*) 
            sim_status="ready" 
            sim_state_code=1
            ;;
        *"SIM PIN"*) 
            sim_status="MT is waiting SIM PIN to be given"
            sim_state_code=2
             ;;
        *"SIM PUK"*) 
            sim_status="MT is waiting SIM PUK to be given"
            sim_state_code=3
            ;;
        *"PH-FSIM PIN"*)
            sim_status="MT is waiting phone-to-SIM card password to be given"
            sim_state_code=4
            ;;
        *"PH-FSIM PIN"*) 
            sim_status="MT is waiting phone-to-very first SIM card password to be given"
            sim_state_code=5
            ;;
        *"PH-FSIM PUK"*) 
            sim_status="MT is waiting phone-to-very first SIM card unblocking password to be given"
            sim_state_code=6
            ;;
        *"SIM PIN2"*) 
            sim_status="MT is waiting SIM PIN2 to be given"
            sim_state_code=7
            ;;
        *"SIM PUK2"*) 
            sim_status="MT is waiting SIM PUK2 to be given" 
            sim_state_code=8
            ;;
        *"PH-NET PIN"*) 
            sim_status="MT is waiting network personalization password to be given" 
            sim_state_code=9
            ;;
        *"PH-NET PUK"*) 
            sim_status="MT is waiting network personalization unblocking password to be given" 
            sim_state_code=10
            ;;
        *"PH-NETSUB PIN"*) 
            sim_status="MT is waiting network subset personalization password to be given" 
            sim_state_code=11
            ;;
        *"PH-NETSUB PUK"*) 
            sim_status="MT is waiting network subset personalization unblocking password to be given" 
            sim_state_code=12
            ;;
        *"PH-SP PIN"*) 
            sim_status="MT is waiting service provider personalization password to be given" 
            sim_state_code=13
            ;;
        *"PH-SP PUK"*)
            sim_status="MT is waiting service provider personalization unblocking password to be given"
            sim_state_code=14
            ;;
        *"PH-CORP PIN"*) 
            sim_status="MT is waiting corporate personalization password to be given" 
            sim_state_code=16
            ;;

        *"PH-CORP PUK"*) 
            sim_status="MT is waiting corporate personalization unblocking password to be given" 
            sim_state_code=17
            ;;
        *) 
            sim_status="unknown" 
            sim_state_code=99
            ;;
    esac
    echo "$sim_status"
}

#获取信号强度指示
# $1:信号强度指示数字
get_rssi()
{
    local rssi
    case $1 in
        "99") rssi="unknown" ;;
        * )  rssi=$((2 * $1 - 113)) ;;
    esac
    echo "$rssi"
}

#获取网络类型
# $1:网络类型数字
get_rat()
{
    local rat
    case $1 in
        "0"|"1"|"3"|"8") rat="GSM" ;;
        "2"|"4"|"5"|"6"|"9"|"10") rat="WCDMA" ;;
        "7") rat="LTE" ;;
        "11"|"12") rat="NR" ;;
        "13") rat="LTE-NR" ;;
    esac
    echo "${rat}"
}

# Return the first usable quoted IPv4 address from AT+CGPADDR output.
# FM350 reports IPv6 in dotted decimal notation after the IPv4 address.
get_cgpaddr_ipv4()
{
    echo "$1" | tr -d '"' | tr ',' '\n' | sed -E 's/^[[:space:]]*IPV[46]://i' \
        | grep -oE '^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$' \
        | grep -v '^0\.0\.0\.0$' | head -n 1
}

#获取连接状态
#return raw data
get_connect_status()
{
    connect_status="No"
    driver=$(get_driver)
    if [ "$driver" = "mtk_pcie" ]; then
        mbim_port=$(echo "$at_port" | sed 's/at/mbim/g')
        local config=$(umbim -d $mbim_port config)
        local ipv4=$(echo "$config" | grep "ipv4address:" | awk '{print $2}' | cut -d'/' -f1)
        local ipv6=$(echo "$config" | grep "ipv6address:" | awk '{print $2}' | cut -d'/' -f1)

        disallow_ipv4="0.0.0.0"
        if [ -n "$ipv4" ] && [ "$ipv4" != "$disallow_ipv4" ] || [ -n "$ipv6" ] && [ "$ipv6" != "::" ]; then
            connect_status="Yes"
        fi
    else
        expect="+CGACT:"
        result=$(cmd_cgact_query "$at_port" | tr -d '\r' | grep $expect)
        # for fm350 pdp_index 0, GGACT will return empty,so we need to add it manually
        if [ -z "$result" ]; then
            case "${vendor:-${manufacturer:-}}" in
                "fibocom")
                    case $platform in
                        "mediatek")
                            result="+CGACT: 0,1"
                            ;;
                    esac
                    ;;
            esac
        fi
        
        for pdp_index in $(echo "$result" | tr -d ' \r' | awk -F '[,:]' '$3 == 1 {print $2}'); do
            expect="+CGPADDR:"
            result=$(cmd_cgpaddr "$at_port" "$pdp_index" | tr -d '\r'| grep $expect)
            if [ -n "$result" ];then
                ipv6=$(echo "$result" | grep -oE "\b([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}\b")
                if [ -z "$ipv6" ]; then
                    ipv6=$(echo "$result" | tr -d '"' | tr ',' '\n' | grep -oE '^([0-9]{1,3}\.){15}[0-9]{1,3}$' | head -n 1)
                fi
                ipv4=$(get_cgpaddr_ipv4 "$result")
            fi
            if [ -n "$ipv4" ] || [ -n "$ipv6" ];then
                connect_status="Yes"
                break
            else
                connect_status="No"
            fi
        done
    fi
    add_plain_info_entry "connect_status" "$connect_status" "Connect Status"
    qmodem_append_link_info "$driver"
}

qmodem_is_pcie_path()
{
    [ -n "${modem_path:-}" ] || return 1
    [ -r "$modem_path/current_link_speed" ] && return 0
    case "${modem_path}" in
        */pci*/*) [ -r "$modem_path/vendor" ] && [ -r "$modem_path/device" ] && return 0 ;;
    esac
    local _di=""
    if [ -n "${config_section:-}" ] && command -v uci >/dev/null 2>&1; then
        _di=$(uci -q get "qmodem.${config_section}.data_interface" 2>/dev/null || true)
        [ "$_di" = "pcie" ] && return 0
    fi
    return 1
}

qmodem_detect_link_speed()
{
    local _raw_spd="" _raw_width="" _gen="" _usb_spd=""
    [ -n "${modem_path:-}" ] || return 0
    if [ -r "$modem_path/current_link_speed" ]; then
        _raw_spd=$(tr -d '\r\n' < "$modem_path/current_link_speed" 2>/dev/null)
        _raw_spd=$(printf '%s' "$_raw_spd" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        [ -r "$modem_path/current_link_width" ] && _raw_width=$(tr -d '[:space:]\r\n' < "$modem_path/current_link_width" 2>/dev/null)
        case "$_raw_width" in ''|*[!0-9]*) _raw_width="" ;; esac
        case "$_raw_spd" in
            16.0\ GT/s*|16\ GT/s*) _gen="Gen4" ;;
            8.0\ GT/s*|8\ GT/s*) _gen="Gen3" ;;
            5.0\ GT/s*|5\ GT/s*) _gen="Gen2" ;;
            2.5\ GT/s*|2.5\ GT/s*) _gen="Gen1" ;;
            32.0\ GT/s*|32\ GT/s*) _gen="Gen5" ;;
        esac
        _raw_spd="${_raw_spd% PCIe}"
        if [ -n "$_gen" ] && [ -n "$_raw_width" ]; then
            printf 'PCIe %s x%s (%s)' "$_gen" "$_raw_width" "$_raw_spd"
        elif [ -n "$_gen" ]; then
            printf 'PCIe %s (%s)' "$_gen" "$_raw_spd"
        elif [ -n "$_raw_width" ] && [ -n "$_raw_spd" ]; then
            printf 'PCIe x%s (%s)' "$_raw_width" "$_raw_spd"
        elif [ -n "$_raw_spd" ]; then
            printf 'PCIe (%s)' "$_raw_spd"
        fi
        return 0
    fi
    if [ -r "$modem_path/speed" ]; then
        _usb_spd=$(tr -d '[:space:]\r\n' < "$modem_path/speed" 2>/dev/null)
        case "$_usb_spd" in
            20000) printf 'USB 3.2 Gen2x2 (20 Gbps)' ;;
            10000) printf 'USB 3.1 Gen2 (10 Gbps)' ;;
            5000) printf 'USB 3.0 (5 Gbps)' ;;
            480) printf 'USB 2.0 (480 Mbps)' ;;
            12) printf 'USB 1.1 (12 Mbps)' ;;
            1.5) printf 'USB 1.0 (1.5 Mbps)' ;;
            '') ;;
            *) printf 'USB (%s Mbps)' "$_usb_spd" ;;
        esac
        return 0
    fi
}

qmodem_format_data_protocol()
{
    local _drv="${1:-}" _is_pcie=0
    [ -n "$_drv" ] || _drv=$(get_driver 2>/dev/null || true)
    qmodem_is_pcie_path && _is_pcie=1
    case "$_drv" in
        mtk_pcie) printf 'MTK PCIe (MBIM)' ;;
        mhi) printf 'QMI (MHI)' ;;
        qmi) [ "$_is_pcie" = "1" ] && printf 'QMI (MHI)' || printf 'QMI' ;;
        mbim) [ "$_is_pcie" = "1" ] && printf 'MBIM (MHI)' || printf 'MBIM' ;;
        ncm) printf 'NCM' ;;
        ecm) printf 'ECM' ;;
        rndis) printf 'RNDIS' ;;
    esac
}

qmodem_append_link_info()
{
    local _drv="${1:-}" _prev_class="${class:-}" _qlink="" _qproto=""
    _qlink=$(qmodem_detect_link_speed 2>/dev/null || true)
    _qproto=$(qmodem_format_data_protocol "$_drv" 2>/dev/null || true)
    [ -n "$_qlink" ] || [ -n "$_qproto" ] || return 0
    class="Base Information"
    [ -n "$_qlink" ] && add_plain_info_entry "Link Speed" "$_qlink" "Link Speed"
    [ -n "$_qproto" ] && add_plain_info_entry "Data Protocol" "$_qproto" "Data Protocol"
    class="$_prev_class"
}

# Cross-vendor live APN / PDP summary (zero IP addresses or PII)
qmodem_append_pdp_apn_info()
{
    local cid="${pdp_index:-1}"
    local fallback_apn="${1:-}"
    local state_file="${QMODEM_RUN:-/var/run/qmodem}/${config_section}_dir/apn_state.json"
    local rdp_resp="" dcont_resp=""
    local rdp_apn="" dcont_apn="" active_apn="" pdp_cid="$cid" pdp_type=""
    local st_mode="" st_source="" st_active="" st_effective="" apn_mode=""
    local cand="" cand_lc="" rdp_line="" dcont_line=""

    rdp_resp=$(cmd_cgcontrdp "$at_port" "$cid" 2>/dev/null | tr -d '\r')
    rdp_line=$(printf '%s\n' "$rdp_resp" | grep -E "^[[:space:]]*\+CGCONTRDP:[[:space:]]*${cid}[[:space:]]*," | head -n 1 || true)
    if [ -n "$rdp_line" ]; then
        rdp_apn=$(printf '%s\n' "$rdp_line" | awk -F'"' '{print $2}')
    fi

    dcont_resp=$(cmd_cgdcont_query "$at_port" 2>/dev/null | tr -d '\r')
    dcont_line=$(printf '%s\n' "$dcont_resp" | grep -E "^[[:space:]]*\+CGDCONT:[[:space:]]*${pdp_cid:-$cid}[[:space:]]*," | head -n 1 || true)
    if [ -n "$dcont_line" ]; then
        pdp_type=$(printf '%s\n' "$dcont_line" | awk -F'"' '{print $2}')
        dcont_apn=$(printf '%s\n' "$dcont_line" | awk -F'"' '{print $4}')
    fi

    if [ -r "$state_file" ] && command -v jq >/dev/null 2>&1; then
        st_mode=$(jq -r '.mode // empty' "$state_file" 2>/dev/null || true)
        st_source=$(jq -r '.source // empty' "$state_file" 2>/dev/null || true)
        st_active=$(jq -r '.active_apn // empty' "$state_file" 2>/dev/null || true)
        st_effective=$(jq -r '.effective_apn // empty' "$state_file" 2>/dev/null || true)
    fi

    for cand in "$rdp_apn" "$fallback_apn" "$dcont_apn" "$st_active" "$st_effective"; do
        cand=$(printf '%s' "$cand" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/\.[Mm][Nn][Cc][0-9]{2,3}\.[Mm][Cc][Cc][0-9]{3}(\.([Gg][Pp][Rr][Ss]|([Pp][Uu][Bb]\.)?3[Gg][Pp][Pp][Nn][Ee][Tt][Ww][Oo][Rr][Kk]\.[Oo][Rr][Gg]))?$//')
        cand_lc=$(printf '%s' "$cand" | tr 'A-Z' 'a-z')
        case "$cand_lc" in
            ""|/|n/a|na|null|nan) continue ;;
            *[!-]*) ;;
            *) continue ;;
        esac
        active_apn="$cand"
        break
    done
    case "$st_mode" in
        carrier_auto|auto)
            [ -n "$st_source" ] && apn_mode="auto ($st_source)" || apn_mode="auto"
            ;;
        auto_db)
            [ -n "$st_source" ] && apn_mode="auto_db ($st_source)" || apn_mode="auto_db"
            ;;
        explicit)
            apn_mode="manual"
            ;;
        "")
            apn_mode=""
            ;;
        *)
            apn_mode="$st_mode"
            ;;
    esac

    class="Network Information"
    [ -n "$active_apn" ] && add_plain_info_entry "Active APN" "$active_apn" "Active APN"
    [ -n "$apn_mode" ] && add_plain_info_entry "APN Mode" "$apn_mode" "APN Mode"
    if [ -n "$pdp_cid" ]; then
        if [ -n "$pdp_type" ]; then
            add_plain_info_entry "PDP Context" "CID $pdp_cid ($pdp_type)" "PDP Context"
        else
            add_plain_info_entry "PDP Context" "CID $pdp_cid" "PDP Context"
        fi
    fi
}

start_cell_scan()
{
    qmodem_select_result
    json_add_string "status" "unsupported"
    json_add_string "error" "cell scan is not supported by this vendor"
    json_close_object
}

get_cell_scan()
{
    printf '{"status":"unsupported","updated_at":0,"cells":[]}\n'
}

#获取移远模组信息
# $1:AT串口
# $2:平台
# $3:连接定义
get_info()
{
    #基本信息
    base_info

    #SIM卡信息
    sim_info
    if [ "$sim_status" != "ready" ]; then
        [ -n "$sim_status" ] && add_warning_message_entry "sim_status" "$sim_status" "SIM Error,Error code:" "warning"
        [ -z "$sim_status" ] && add_warning_message_entry "sim_status" "offline" "Modem Offline" "warning"
        return
    fi

    #网络信息
    network_info

    #小区信息 (collect whenever SIM is ready so serving/signal telemetry displays before dial)
    cell_info

    return

}

soft_reboot()
{
    cmd_cfun_soft_reboot "$at_port" >/dev/null 2>&1
}

hard_reboot()
{
    #get power_gpio_pin
    source "${QMODEM_LIB_FUNCTIONS:-/lib/functions.sh}"
    config_load qmodem
    config_foreach get_gpio_by_slot modem-slot
    if [ -z "$gpio" ] || [ -z "$gpio_up" ] || [ -z "$gpio_down" ]; then
        config_foreach get_gpio_by_device modem-device
    fi
    gpio="/sys/class/gpio/$gpio/value"
    [ ! -f "$gpio" ] || [ -z "$gpio_up" ] || [ -z "$gpio_down" ] && {
        soft_reboot
        m_debug "gpio not found, failback to soft reboot"
        return
    }
    echo $gpio_down > $gpio
    sleep 1
    echo $gpio_up > $gpio
    
}

get_gpio_by_slot()
{
    local cfg="$1"
    config_get slot "$cfg" slot
    if [ "$modem_slot" = "$slot" ];then
        config_get gpio "$cfg" gpio
        config_get gpio_up "$cfg" gpio_up
        config_get gpio_down "$cfg" gpio_down
    fi
}

get_gpio_by_device()
{
    local cfg="$1"

    [ "$config_section" = "$cfg" ] || return

    config_get gpio "$cfg" gpio
    config_get gpio_up "$cfg" gpio_up
    config_get gpio_down "$cfg" gpio_down
}

get_reboot_caps()
{
    source "${QMODEM_LIB_FUNCTIONS:-/lib/functions.sh}"
    config_load qmodem
    config_foreach get_gpio_by_slot modem-slot
    if [ -z "$gpio" ] || [ -z "$gpio_up" ] || [ -z "$gpio_down" ]; then
        config_foreach get_gpio_by_device modem-device
    fi
    json_init
    json_add_object "reboot_caps"
    json_add_int "soft_reboot_caps" "1"
    if [ -n "$gpio" ] && [ -n "$gpio_up" ] && [ -n "$gpio_down" ];then
         json_add_int "hard_reboot_caps" "1" 
    else
        json_add_int "hard_reboot_caps" "0"
    fi
    json_close_object
    json_dump
}

rate_convert()
{
    #check if bc is installed
    is_bc_installed=$(which bc)
    local rate=$1
    rate_units="bps Kbps Mbps Gbps"
    if [ -z "$is_bc_installed" ]; then
        for i in $(seq 0 3); do
            if [ $rate -lt 1024 ]; then
                break
            fi
            rate=$(($rate / 1024))
        done
    else
        for i in $(seq 0 3); do
            if [ $(echo "$rate < 1024" | bc) -eq 1 ]; then
                break
            fi
            rate=$(echo "scale=2; $rate / 1024" | bc)
        done
    fi
    echo "$rate `echo $rate_units | cut -d ' ' -f $(($i+1))`"
}

get_5g_lan()
{
    json_add_boolean supported 0
}

set_5g_lan()
{
    json_add_boolean supported 0
    json_add_string error "5G LAN is not supported by this modem"
    return 1
}

get_modem_disabled_features()
{
    . "${QMODEM_LIB_FUNCTIONS:-/lib/functions.sh}"
    config_load qmodem 
    config_list_foreach $config_section disabled_features _add_disabled_features
}

vendor_get_disabled_features()
{
    return 0
}

get_sms_capabilities() {
    local res sms_cap
    res=$(cmd_cpms_query "$at_port" | grep "CPMS:" | xargs)
    [ -z "$res" ] && return

    sms_cap=${res##*+CPMS:}
    set -- $(echo "$sms_cap" | tr ',' ' ')
    local mem1=$1 used1=$2 total1=$3
    local mem2=$4 used2=$5 total2=$6
    local mem3=$7 used3=$8 total3=$9

    json_add_object "sms_capabilities"
    json_add_string "mem1" "$mem1"
    json_add_string "mem2" "$mem2"
    json_add_string "mem3" "$mem3"
    json_add_object "ME"
    json_close_object
    json_add_object "SM"
    json_close_object

    for idx in 1 2 3; do
        eval "mem=\$mem$idx"
        eval "used=\$used$idx"
        eval "total=\$total$idx"

        case "$mem" in
            "SM")
                json_select "SM"
                ;;
            "MT"|"ME")
                json_select "ME"
                ;;
            *)
                continue
                ;;
        esac

        json_add_string "used" "$used"
        json_add_string "total" "$total"
        json_close_object
    done
}

qmodem_select_result()
{
    _json_no_warning=1 json_select "result" >/dev/null 2>&1 || json_add_object "result"
}

qmodem_at_ok()
{
    local cleaned
    cleaned=$(printf '%s\n' "$1" | tr -d '\r')
    printf '%s\n' "$cleaned" | grep -Eiq '^[[:space:]]*(ERROR|NOK|NO CARRIER|NO DIALTONE|NO ANSWER|BUSY|TIMEOUT|COMMAND NOT SUPPORT|\+CM[ES] ERROR)([:[:space:]]|$)' && return 1
    printf '%s\n' "$cleaned" | grep -qE '^[[:space:]]*OK[[:space:]]*$' || return 1
    return 0
}

qmodem_parse_lockband_param()
{
    local cfg="$1" allow_array="${2:-0}" raw trimmed
    if [ "$allow_array" = "1" ]; then
        raw=$(printf '%s' "$cfg" | jq -er '
            if type == "object" and has("lock_band") then
                (.lock_band | if type == "array" then
                    map(if type == "string" or type == "number" then tostring else error("invalid") end) | join(",")
                elif type == "string" then .
                else error("invalid") end) + "x"
            else error("missing") end
        ' 2>/dev/null) || return 1
    else
        raw=$(printf '%s' "$cfg" | jq -er '
            if type == "object" and has("lock_band") then
                (.lock_band | if type == "string" then . else error("invalid") end) + "x"
            else error("missing") end
        ' 2>/dev/null) || return 1
    fi
    case "$raw" in
        *x) raw=${raw%x} ;;
        *) return 1 ;;
    esac
    trimmed=$(printf '%s' "$raw" | tr '\r\n\t' '   ' | tr -s ' ' | sed -e 's/^ *//' -e 's/ *$//')
    if [ -n "$raw" ] && [ -z "$trimmed" ]; then
        return 1
    fi
    printf '%s' "$trimmed"
    return 0
}

set_sms_storage()
{
    mem1=$(echo $1 | jq -r '.mem1')
    mem2=$(echo $1 | jq -r '.mem2')
    mem3=$(echo $1 | jq -r '.mem3')
    json_add_string "raw" "$1"
    if [ -z "$mem1" ] || [ -z "$mem2" ]; then
        return
    fi
    if [ "$mem3" == "Loading" ];then
        res=$(cmd_cpms_set "$at_port" "$mem1" "$mem2")
    else
        res=$(cmd_cpms_set "$at_port" "$mem1" "$mem2" "$mem3")
    fi
    
    qmodem_select_result
    json_add_string "result" "$res"
    json_close_object
}

get_sim_switch_capabilities(){
    json_add_string "supportSwitch" "0"
}

get_usage_stats()
{
    json_add_boolean "available" 0
    json_add_int "updated_at" 0
    json_add_int "total_rx_bytes" 0
    json_add_int "total_tx_bytes" 0
}

write_usage_stats()
{
    return 1
}

clear_usage_stats()
{
    json_add_boolean "result" 0
}

get_global_disabled_features()
{
    . "${QMODEM_LIB_FUNCTIONS:-/lib/functions.sh}"
    config_load qmodem 
    config_list_foreach main disabled_features _add_disabled_features
}

_add_disabled_features()
{
    json_add_string "" "$1"
}

_copyright()
{
    json_add_object "copyright"
    json_add_string "Vendor" "${_Vendor}"
    json_add_string "Author" "${_Author}"
    json_add_string "Maintainer" "${_Maintainer}"
    json_close_object
}

#generic AT command wrappers (cmds layer); each vendor script loads its
#vendor-specific wrappers from cmds/<vendor>.sh
source "${SCRIPT_DIR}/cmds/generic.sh"
