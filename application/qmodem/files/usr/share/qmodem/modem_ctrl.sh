#!/bin/sh
source "${QMODEM_JSHN:-/usr/share/libubox/jshn.sh}"
qmodem_home="${QMODEM_HOME:-/usr/share/qmodem}"
method=$1
config_section=$2
. "$qmodem_home/instance.sh"
qmodem_valid_instance "$config_section" || exit 2
[ "$(uci -q get "qmodem.$config_section.state")" != disabled ] || exit 2
at_port=$(uci -q get qmodem.$config_section.at_port)
override_at_port=$(uci -q get qmodem.$config_section.override_at_port)
[ -z "$override_at_port" ] || { qmodem_port_owned "$config_section" "$override_at_port" || exit 2; at_port=$override_at_port; }
sms_at_port=$(uci -q get "qmodem.$config_section.sms_at_port")
[ -z "$sms_at_port" ] || qmodem_port_owned "$config_section" "$sms_at_port" || exit 2
vendor=$(uci -q get qmodem.$config_section.manufacturer)
platform=$(uci -q get qmodem.$config_section.platform)
pdp_index=$(uci -q get qmodem.$config_section.pdp_index)
[ -z "$pdp_index" ] && pdp_index=$(uci -q get qmodem.$config_section.suggest_pdp_index)
use_ubus=$(uci -q get qmodem.$config_section.use_ubus)
[ -n "$use_ubus" ] || use_ubus=1
modem_path=$(uci -q get qmodem.$config_section.path)
modem_slot=$(basename "$modem_path" 2>/dev/null)

[ -z "$pdp_index" ] && {
    pdp_index="1"
}

use_ubus_flag=""
[ "$use_ubus" = "1" ] && use_ubus_flag="-u"

#please update dynamic_load.json to add new vendor
vendor_script_prefix="$qmodem_home/vendor"
dynamic_load_json="$vendor_script_prefix/dynamic_load.json"
vendor_file="${vendor_script_prefix}/$(jq -r --arg vendor "$vendor" '.[$vendor] // empty' "$dynamic_load_json")"
if [ -z "$vendor" ] || [ ! -f "$vendor_file" ]; then
    logger -t modem_ctrl "vendor $vendor not support"
    . "$qmodem_home/generic.sh"
else
    . "$vendor_file"
fi

. "$qmodem_home/cache.sh"

try_cache() {
    if qmodem_testcase_collect_enabled; then
        expected_dir="$(qmodem_testcase_profile_dir)/expected"
        mkdir -p "$expected_dir" 2>/dev/null
        # Capture separately so tee cannot mask a failed cache query.
        local cached_result cached_rc
        cached_result=$(qmodem_cached_query "$@")
        cached_rc=$?
        printf '%s\n' "$cached_result" | tee "$expected_dir/$method.json"
        exit "$cached_rc"
    fi
    qmodem_cached_query "$@"
    exit $?
}

get_sms(){
    [ -z "$override_at_port" ] && [ -n "$sms_at_port" ] && at_port=$sms_at_port
    cache_timeout=$1
    cache_file=$2
    lock_file="${cache_file}.lock"
    current_time=$(date +%s)
    (
        exec 7>"$lock_file" || exit 1
        flock -x 7 || exit 1
        file_time=0
        if [ -f "$cache_file" ]; then
            file_time=$(stat -c %Y "$cache_file" 2>/dev/null)
            case "$file_time" in ''|*[!0-9]*) file_time=0 ;; esac
        fi
        get_sms_capabilities
        if [ ! -f "$cache_file" ] || [ $((current_time - file_time)) -gt "$cache_timeout" ]; then
            tmp_cache=$(mktemp "${cache_file}.tmp.XXXXXX") || exit 1
            trap 'rm -f "$tmp_cache"' EXIT INT TERM
            if tom_modem $use_ubus_flag -d "$at_port" -t 10 -g -o r > "$tmp_cache" 2>/dev/null &&
               jq -e . "$tmp_cache" >/dev/null 2>&1; then
                mv -f "$tmp_cache" "$cache_file"
                tmp_cache=
            else
                rm -f "$tmp_cache"
                tmp_cache=
                printf '%s\n' '{"msg":[],"error":"Failed to read SMS from modem"}' "$(json_dump)" | jq -s 'add'
                exit 1
            fi
        fi
        if [ -f "$cache_file" ] && jq -e . "$cache_file" >/dev/null 2>&1; then
            printf '%s\n%s\n' "$(cat "$cache_file")" "$(json_dump)" | jq -s 'add'
        else
            printf '%s\n' '{"msg":[],"error":"Failed to read SMS from modem"}' "$(json_dump)" | jq -s 'add'
            exit 1
        fi
    )
}

get_at_cfg(){
    json_add_object at_cfg
    duns=$(ls /dev/mhi_DUN* 2>/dev/null || true)
    ttys=$(ls /dev/ttyUSB* 2>/dev/null || true)
    ttyacms=$(ls /dev/ttyACM* 2>/dev/null || true)
    wwanNatN=$(ls /dev/wwan* 2>/dev/null | grep -E 'wwan[0-9]at[0-9]' || true)
    all_ttys="$duns $ttys $ttyacms $wwanNatN"
    json_add_array other_ttys
    for tty in $all_ttys; do
        [ -n "$tty" ] && json_add_string "" "$tty"
    done
    json_close_array
    json_add_array ports
    ports=$(uci -q get qmodem.$config_section.ports)
    for port in $ports; do
        json_add_string "" "$port"
    done
    json_close_array
    json_add_array valid_ports
    v_ports=$(uci -q get qmodem.$config_section.valid_at_ports)
    for port in $v_ports; do
        json_add_string "" "$port"
    done
    json_close_array
    override_at_port=$(uci -q get qmodem.$config_section.override_at_port)
    at_port=$(uci -q get qmodem.$config_section.at_port)
    [ -z "$override_at_port" ] || { qmodem_port_owned "$config_section" "$override_at_port" || exit 2; at_port=$override_at_port; }
    json_add_string using_port "$at_port"
    json_add_array cmds
    
    # Determine language and select appropriate AT commands file
    lang=$(uci -q get luci.main.lang 2>/dev/null || echo "en")
    case "$lang" in
        zh*|cn|auto)
            at_commands_file="/usr/share/qmodem/at_commands_zh.json"
            ;;
        *)
            at_commands_file="/usr/share/qmodem/at_commands_en.json"
            ;;
    esac
    
    # Fallback to default file if language-specific file doesn't exist
    [ ! -f "$at_commands_file" ] && at_commands_file="/usr/share/qmodem/at_commands.json"
    
    general_cmd=$(jq -rc '.general[]?|to_entries| .[] | @sh "key=\(.key) value=\(.value)"' "$at_commands_file" 2>/dev/null)
    platform_cmd=$(jq -rc --arg v "$vendor" --arg p "$platform" '.[$v][$p][]?|to_entries| .[] | @sh "key=\(.key) value=\(.value)"' "$at_commands_file" 2>/dev/null)
    [ -z "$platform_cmd" ] && platform_cmd=$(jq -rc --arg v "$vendor" '.[$v].general[]?|to_entries| .[] | @sh "key=\(.key) value=\(.value)"' "$at_commands_file" 2>/dev/null)
    cmds=$(printf '%s\n%s\n' "$general_cmd" "$platform_cmd")
    IFS=$'\n'
    set -f
    for cmd in $cmds; do
        json_add_object cmd
        eval "$cmd"
        json_add_string "name" "$key"
        json_add_string "value" "$value"
        json_close_object
    done
    json_close_array
    json_close_object
    json_dump
    set +f
    unset IFS
}

#会初始化一个json对象 命令执行结果会保存在json对象中
json_init
json_add_object result
json_close_object
case $method in
    "base_info")
        cache_file="/tmp/cache_$1_$2"
        try_cache "$(qmodem_info_cache_ttl)" $cache_file base_info
        ;;
    "cell_info")
        cache_file="/tmp/cache_$1_$2"
        try_cache "$(qmodem_info_cache_ttl)" $cache_file cell_info
        ;;
    "clear_stats")
        json_init
        clear_usage_stats
        ;;
    "clear_dial_log")
        json_select result
        log_file="/var/run/qmodem/${config_section}_dir/dial_log"
        [ -f $log_file ] && echo "" > $log_file && json_add_string status "1" || json_add_string status "0"
        json_close_object
        ;;
    "delete_sms")
        json_select result
        index=$3
        [ -z "$override_at_port" ] && [ -n "$sms_at_port" ] && at_port=$sms_at_port
        all_ok=1
        deleted=0
        for i in $index; do
            case "$i" in
                ''|*[!0-9]*)
                    all_ok=0
                    continue
                    ;;
            esac
            if tom_modem $use_ubus_flag -d "$at_port" -o d -i "$i" >/dev/null 2>&1; then
                deleted=1
                json_add_string "index$i" "tom_modem $use_ubus_flag -d $at_port -t 10 -g -o d -i $i"
            else
                all_ok=0
            fi
        done
        if [ "$deleted" = "1" ] && [ "$all_ok" = "1" ]; then
            json_add_string status "1"
        else
            json_add_string status "0"
        fi
        json_close_object
        rm -rf "/tmp/cache_sms_$2"
        ;;
    "do_reboot")
        reboot_method=$(printf '%s' "$3" | jq -r '.method // empty')
        case $reboot_method in
            "hard")
                hard_reboot
                ;;
            "soft")
                soft_reboot
                ;;
        esac
        ;;
    "get_at_cfg")
        get_at_cfg
        exit
        ;;
    "get_copyright")
        _copyright
        ;;
    "get_current_band")
        get_current_band
        ;;
    "get_current_band_capabilities")
        get_current_band_capabilities
        ;;
    "get_disabled_features")
        json_add_array disabled_features
        vendor_get_disabled_features
        get_modem_disabled_features
        get_global_disabled_features
        json_close_array
        ;;
    "get_dns")
        get_dns
        ;;
    "get_imei")
        get_imei
        ;;
    "get_lockband")
        get_lockband
        ;;
    "get_mode")
        get_mode
        ;;
    "get_neighborcell")
        get_neighborcell
        ;;
    "start_cell_scan")
        start_cell_scan
        ;;
    "get_cell_scan")
        get_cell_scan
        exit 0
        ;;
    "get_network_prefer")
        get_network_prefer
        ;;
    "get_reboot_caps")
        get_reboot_caps
        exit
        ;;
    "get_stats")
        json_init
        get_usage_stats
        ;;
    "get_sms")
        get_sms 20 /tmp/cache_sms_$2
        exit
        ;;
    "info")
        cache_file="/tmp/cache_$1_$2"
        try_cache "$(qmodem_info_cache_ttl)" $cache_file get_info
        ;;
    "network_info")
        cache_file="/tmp/cache_$1_$2"
        try_cache "$(qmodem_info_cache_ttl)" $cache_file network_info
        ;;
    "send_at")
        cmd=$(printf '%s' "$3" | jq -r '.at // empty')
        port=$(printf '%s' "$3" | jq -r '.port // empty')
        if [ -z "$port" ] || ! qmodem_port_owned "$config_section" "$port"; then
            json_add_object at_cfg
            json_add_string status "0"
            json_add_string cmd "at $port $cmd"
            json_add_string error "Port is not owned by this modem instance"
            json_close_object
        else
            res=$(at "$port" "$cmd")
            ret=$?
            json_add_object at_cfg
            if [ "$ret" = "0" ]; then
                json_add_string status "1"
                json_add_string cmd "at $port $cmd"
                json_add_string "res" "$res"
            else
                json_add_string status "0"
                json_add_string cmd "at $port $cmd"
                json_add_string "res" "$res"
            fi
            json_close_object
        fi
        ;;
    "send_raw_pdu")
        cmd=$3
        [ -z "$override_at_port" ] && [ -n "$sms_at_port" ] && at_port=$sms_at_port
        res=$(tom_modem $use_ubus_flag -d "$at_port" -o s -p "$cmd")
        ret=$?
        json_select result
        if [ "$ret" = "0" ]; then
            json_add_string status "1"
            json_add_string cmd "tom_modem $use_ubus_flag -d $at_port -o s -p \"$cmd\""
            json_add_string "res" "$res"
        else
            json_add_string status "0"
        fi
        json_close_object
        ;;
    "send_sms")
        cmd_json=$3
        phone_number=$(printf '%s' "$cmd_json" | jq -r '.phone_number // empty')
        message_content=$(printf '%s' "$cmd_json" | jq -r '.message_content // empty')
        [ -z "$override_at_port" ] && [ -n "$sms_at_port" ] && at_port=$sms_at_port
        sms_tool_q -d "$at_port" send "$phone_number" "$message_content" > /dev/null
        ret=$?
        json_select result
        if [ "$ret" = "0" ]; then
            json_add_string status "1"
            json_add_string cmd "sms_tool_q -d $at_port send \"$phone_number\" \"$message_content\""
            json_add_string "cmd_json" "$cmd_json"
        else
            json_add_string status "0"
        fi
        json_close_object
        ;;
    "set_imei")
        case "$3" in
            [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9])
                set_imei "$3"
                ;;
            *)
                qmodem_select_result
                json_add_string status "0"
                json_add_string error "invalid IMEI: must be 15 digits"
                json_close_object
                ;;
        esac
        ;;
    "set_lockband")
        set_lockband "$3"
        ;;
    "set_mode")
        set_mode "$3"
        ;;
    "set_neighborcell")
        set_neighborcell "$3"
        ;;
    "set_network_prefer")
        set_network_prefer "$3"
        ;;
    "set_sms_storage")
        set_sms_storage "$3"
        ;;
    "sim_info")
        cache_file="/tmp/cache_$1_$2"
        try_cache "$(qmodem_info_cache_ttl)" $cache_file sim_info
        ;;
    #sim_switch
    "get_sim_switch_capabilities")
        if type sim_switch_capabilities >/dev/null 2>&1; then
            sim_switch_capabilities
        elif type get_sim_switch_capabilities >/dev/null 2>&1; then
            get_sim_switch_capabilities
        fi
        ;;
    "get_sim_slot")
        get_sim_slot
        ;;
    "set_sim_slot")
        set_sim_slot "$3"
        ;;
esac
#optionally keep a golden snapshot of the final JSON for fixture tests
if qmodem_testcase_collect_enabled; then
    expected_dir="$(qmodem_testcase_profile_dir)/expected"
    mkdir -p "$expected_dir" 2>/dev/null
    json_dump | tee "$expected_dir/$method.json"
else
    json_dump
fi
