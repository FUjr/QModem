#!/bin/sh
. /lib/functions.sh
. /usr/share/qmodem/modem_util.sh
sim_gpio="/sys/class/gpio/sim/value"
modem_gpio="/sys/class/gpio/4g/value"
debug=0
debug_log()
{
    [ "$debug" -eq 1 ] && echo $1
}
# get detect config
load_detect_config()
{
    config_load qmodem_hc_sim
    config_get ping_dest main ping_dest
    config_get judge_time main judge_time 5
    config_get detect_interval main detect_interval 10
    config_get modem_config main modem_config
    judge_time=$(printf '%s' "$judge_time" | awk '/^[0-9]+$/ { v = $1 + 0; if (v >= 1) print v }')
    [ -n "$judge_time" ] || judge_time=5
    detect_interval=$(printf '%s' "$detect_interval" | awk '/^[0-9]+$/ { v = $1 + 0; if (v >= 1) print v }')
    [ -n "$detect_interval" ] || detect_interval=10
    [ -z "$modem_config" ] && get_first_avalible_config
    debug_log "ping_dest:$ping_dest"
    debug_log "judge_time:$judge_time"
    debug_log "detect_interval:$detect_interval"
    debug_log "modem_config:$modem_config"
}

_enabled_config()
{
    cfg=$1
    local state
    config_get state "$cfg" state
    [ -n "$state" ] && [ "$state" != "disabled" ] && modem_config=$cfg
}

get_first_avalible_config()
{
    config_load qmodem
    config_foreach _enabled_config modem-device
}

reboot_modem() {
    echo 0 > "$modem_gpio"
    sleep 1
    echo 1 > "$modem_gpio"
}

switch_sim() {
    if [ -f "$sim_gpio" ]; then
        sim_status=$(cat "$sim_gpio")
        if [ "$sim_status" = "0" ]; then
            echo 1 > "$sim_gpio"
        else
            echo 0 > "$sim_gpio"
        fi
        reboot_modem
        logger -t modem_sim "switch sim from $sim_status to $(cat "$sim_gpio")"
    fi
}

_get_netdev() {
    local modemconfig dev
    config_get modemconfig "$1" modem_config
    [ "$modemconfig" != "$target_modemconfig" ] && return 1
    config_get dev "$1" ifname
    case "$dev" in ''|@*) config_get dev "$1" device ;; esac
    case "$dev" in ''|@*) return 1 ;; esac
    netdev="$dev"
}

get_associa_netdev() {
    netdev=""
    config_load network
    target_modemconfig=$1
    config_foreach _get_netdev interface
    unset target_modemconfig
}


ping_monitor() {
    #ping_dest为空则不进行ping检测 ，如果有多个，用空格隔开
    local old_noglob=0
    [ -n "$netdev" ] || return 0
    case "$-" in *f*) old_noglob=1 ;; esac
    set -f
    for dest in $ping_dest; do
        case "$dest" in
            ''|-*|*[[:space:]]*|*[!A-Za-z0-9.:_-]*) continue ;;
        esac
        if ping -c 1 -W 1 -I "$netdev" -- "$dest" >/dev/null 2>&1; then
            [ "$old_noglob" -eq 1 ] || set +f
            return 1
        fi
    done
    [ "$old_noglob" -eq 1 ] || set +f
    return 0
}

at_sim_monitor() {
    ttydev=$1
    #检查sim卡状态，有sim卡则返回1
    expect="+CPIN: READY"
    result=$(at "$ttydev" "AT+CPIN?" | grep -F -o -- "$expect")
    debug_log "$result"
    if [ -n "$result" ]; then
        return 1
    fi
    return 0
}

at_dial_monitor() {
    ttydev=$1
    pdp_index=$2
#检查dial状态，有dial则返回1
    [ -z "$pdp_index" ] && pdp_index=1
    at_cmd="AT+CGPADDR=$pdp_index"
    expect="+CGPADDR:"
    result=$(at "$ttydev" "$at_cmd" | grep -F -- "$expect")
    debug_log "$result"
    if [ -n "$result" ]; then
            ipv6=$(printf '%s\n' "$result" | grep -oE "\b([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}\b")
            ipv4=$(printf '%s\n' "$result" | grep -oE "\b([0-9]{1,3}\.){3}[0-9]{1,3}\b")
            disallow_ipv4="0.0.0.0"
            #remove the disallow ip
            if [ "$ipv4" = "$disallow_ipv4" ]; then
                ipv4=""
            fi
            if [ -n "$ipv4" ] || [ -n "$ipv6" ]; then
                return 1
            fi
    fi
    return 0
}

precheck()
{
    config_load qmodem
    modem_config=$1
    config_get state "$modem_config" state
    # is empty or is disabled
    config_get at_port "$modem_config" at_port
    config_get enable_dial "$modem_config" enable_dial 0
    config_get pdp_index "$modem_config" pdp_index 1
    config_get global_en main enable_dial 0
    debug_log "state:$state"
    debug_log "at_port:$at_port"
    debug_log "enable_dial:$enable_dial"
    debug_log "pdp_index:$pdp_index"
    debug_log "global_en:$global_en"
    { [ -z "$state" ] || [ "$state" = "disabled" ]; } && return 1
    [ "$global_en" = "0" ] && return 1
    { [ -z "$enable_dial" ] || [ "$enable_dial" = "0" ]; } && return 1
    [ -z "$at_port" ] && return 1
    [ ! -e "$at_port" ] && return 1
    return 0
}

main_loop()
{
    local fail_times=0
    local ping_result=0 dial_result=0 sim_result=0 fail_total=0
    while true; do
        precheck "$modem_config"
        if [ $? -eq 1 ]; then
            sleep "$detect_interval"
            continue
        fi
        get_associa_netdev "$modem_config"
        ping_result=0
        dial_result=0
        sim_result=0
        if [ -n "$ping_dest" ]; then
             ping_monitor
             ping_result=$?
        fi
        if [ -n "$at_port" ] && [ -n "$pdp_index" ]; then
             at_dial_monitor "$at_port" "$pdp_index"
             dial_result=$?
        fi
        if [ -n "$at_port" ]; then
            at_sim_monitor "$at_port"
            sim_result=$?
        fi

        debug_log "ping_result:$ping_result dial_result:$dial_result sim_result:$sim_result"

        if [ -n "$ping_dest" ]; then
            #策略：ping成功则重置fail_times，否则fail_times累加
            [ -z "$dial_result" ] && dial_result=1
            [ -z "$sim_result" ] && sim_result=1
            fail_total=$((3 - ping_result - dial_result - sim_result))
            if [ "$ping_result" -eq 1 ]; then
                fail_times=0
            else
                fail_times=$((fail_times + fail_total))
            fi
        else
            #策略 无ping则检测拨号和sim卡状态，拨号成功则重置fail_times，否则fail_times累加
            [ -z "$dial_result" ] && dial_result=1
            [ -z "$sim_result" ] && sim_result=1
            fail_total=$((2 - dial_result - sim_result))
            if [ "$dial_result" -eq 1 ]; then
                fail_times=0
            else
                fail_times=$((fail_times + fail_total))
            fi
        fi
        logger -t modem_sim "ping_result:$ping_result dial_result:$dial_result sim_result:$sim_result fail_times:$fail_times fail_total:$fail_total"
        if [ "$fail_times" -ge $((judge_time * 2)) ]; then
            switch_sim
            fail_times=0
            sleep 240
        fi
        sleep "$detect_interval"
    done
}
if [ ! "$debug" -eq 1 ]; then
    sleep 180
fi
load_detect_config
main_loop
