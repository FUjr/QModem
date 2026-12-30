#!/bin/sh
source /lib/functions.sh
#运行目录
MODEM_RUNDIR="/var/run/qmodem"
SCRIPT_DIR="${QMODEM_HOME:-/usr/share/qmodem}"

modem_config=$1
. "$SCRIPT_DIR/instance.sh"
qmodem_valid_instance "$modem_config" || exit 2
mkdir -p "${MODEM_RUNDIR}/${modem_config}_dir"
log_file="${MODEM_RUNDIR}/${modem_config}_dir/dial_log"
debug_subject="modem_dial"
source "${SCRIPT_DIR}/generic.sh"
source "${SCRIPT_DIR}/cmds/modem_dial.sh"
source "${SCRIPT_DIR}/apn_resolve.sh"
touch $log_file

exec_pre_dial()
{
    section=$1
    /usr/share/qmodem/modem_hook.sh $section pre_dial
}

notify_qmodem_ttl()
{
    [ -x /etc/init.d/qmodem_ttl ] && /etc/init.d/qmodem_ttl reload >/dev/null 2>&1 || true
}

get_led()
{
    config_foreach get_led_by_slot modem-slot
}

get_led_by_slot()
{
    local cfg="$1"
    config_get slot "$cfg" slot
    if [ "$modem_slot" = "$slot" ];then
        config_get sim_led "$cfg" sim_led
        config_get net_led "$cfg" net_led
    fi
}

get_slot_network_config()
{
    local cfg="$1"
    local slot
    config_get slot "$cfg" slot
    if [ "$modem_slot" = "$slot" ];then
        config_get ethernet_5g "$cfg" ethernet_5g
        config_get slot_bridge_ports "$cfg" bridge_port
    fi
}

external_bridge_manager()
{
    local action="$1"
    local endpoint="$2"
    local hook="${QMODEM_BRIDGE_MANAGER_HOOK:-/usr/libexec/qmodem-bridge-manager}"

    [ "$bridge_manager" = "misectel-interface-v1" ] || return 2
    if [ ! -x "$hook" ]; then
        m_debug "configured bridge manager hook is unavailable: $hook"
        return 1
    fi
    bridge_device_name=$(resolve_bridge_device_name) || return 1
    if ! "$hook" "$action" "$modem_config" "$endpoint" "$bridge_device_name" "$bridge_management_ip" >/dev/null; then
        m_debug "external bridge manager failed: action=$action modem=$modem_config"
        return 1
    fi
    m_debug "external bridge manager completed: action=$action bridge=$bridge_device_name"
    return 0
}

sanitize_bridge_id()
{
    local value="$1"
    value=$(printf '%s' "$value" | tr -c 'A-Za-z0-9_-' '_')
    value=$(printf '%s' "$value" | sed 's/^_\+//; s/_\+$//')
    echo "$value"
}

make_bridge_device_name()
{
    local source="$1"
    local sanitized

    sanitized=$(sanitize_bridge_id "$source")
    [ -z "$sanitized" ] && return 1
    printf 'b%s\n' "$sanitized" | cut -c1-15
}

get_bridge_device_section()
{
    local safe_cfg
    safe_cfg=$(sanitize_bridge_id "$modem_config")
    [ -z "$safe_cfg" ] && safe_cfg="modem"
    echo "qmodem_bridge_${safe_cfg}"
}

get_bridge_backup_section()
{
    local bridge_cfg="$1"
    local safe_cfg
    local safe_bridge

    safe_cfg=$(sanitize_bridge_id "$modem_config")
    safe_bridge=$(sanitize_bridge_id "$bridge_cfg")
    [ -z "$safe_cfg" ] && safe_cfg="modem"
    [ -z "$safe_bridge" ] && safe_bridge="bridge"
    echo "qmodem_bridge_backup_${safe_cfg}_${safe_bridge}"
}

bridge_name_conflict_cb()
{
    local cfg="$1"
    local name

    [ "$cfg" = "$bridge_name_allow_section" ] && return
    config_get name "$cfg" name
    [ "$name" = "$bridge_name_candidate" ] && bridge_name_conflict=1
}

bridge_name_in_use()
{
    local candidate="$1"
    local allow_section="$2"
    local current_name

    [ -z "$candidate" ] && return 0

    bridge_name_candidate="$candidate"
    bridge_name_allow_section="$allow_section"
    bridge_name_conflict=0
    config_load network
    config_foreach bridge_name_conflict_cb device
    current_name=$(uci -q get network.${allow_section}.name)
    if [ -d "/sys/class/net/$candidate" ] && [ "$current_name" != "$candidate" ]; then
        bridge_name_conflict=1
    fi
    [ "$bridge_name_conflict" = "1" ]
}

resolve_bridge_device_name()
{
    local bridge_section
    local preferred_name
    local fallback_name
    local current_name
    local seed
    local suffix

    bridge_section=$(get_bridge_device_section)
    current_name=$(uci -q get network.${bridge_section}.name)
    preferred_name=$(make_bridge_device_name "$alias")
    fallback_name=$(make_bridge_device_name "$modem_config")

    if [ -n "$preferred_name" ] && ! bridge_name_in_use "$preferred_name" "$bridge_section"; then
        echo "$preferred_name"
        return
    fi

    if [ -n "$fallback_name" ] && ! bridge_name_in_use "$fallback_name" "$bridge_section"; then
        echo "$fallback_name"
        return
    fi

    if [ -n "$current_name" ]; then
        echo "$current_name"
        return
    fi

    seed=$(sanitize_bridge_id "$modem_config")
    [ -z "$seed" ] && seed="modem"
    suffix=$(printf '%s' "$modem_config" | sha256sum | cut -c1-4)
    printf 'b%s%s\n' "$(printf '%s' "$seed" | cut -c1-10)" "$suffix" | cut -c1-15
}

collect_bridge_ports()
{
    local port="$1"

    [ -n "$bridge_ports" ] && bridge_ports="$bridge_ports $port" || bridge_ports="$port"
    [ "$port" = "$bridge_scan_target_port" ] && bridge_port_found=1
}

save_bridge_port_backup()
{
    local source_section="$1"
    local source_ports="$2"
    local backup_section

    backup_section=$(get_bridge_backup_section "$source_section")
    [ -n "$(uci -q get qmodem.${backup_section})" ] && return

    uci -q set qmodem.${backup_section}=bridge-port-backup
    uci -q set qmodem.${backup_section}.modem_config="${modem_config}"
    uci -q set qmodem.${backup_section}.device_section="${source_section}"
    uci -q set qmodem.${backup_section}.bridge_port="${bridge_scan_target_port}"
    uci -q delete qmodem.${backup_section}.ports
    for port in $source_ports; do
        uci -q add_list qmodem.${backup_section}.ports="${port}"
    done
    bridge_qmodem_dirty=1
    m_debug "backup bridge device $source_section ports: $source_ports"
}

remove_bridge_port_from_device()
{
    local cfg="$1"
    local type

    [ "$cfg" = "$bridge_device_section" ] && return
    config_get type "$cfg" type
    [ "$type" = "bridge" ] || return

    bridge_ports=""
    bridge_port_found=0
    config_list_foreach "$cfg" ports collect_bridge_ports
    [ "$bridge_port_found" = "1" ] || return

    save_bridge_port_backup "$cfg" "$bridge_ports"
    uci -q delete network.${cfg}.ports
    for port in $bridge_ports; do
        [ "$port" = "$bridge_scan_target_port" ] && continue
        uci -q add_list network.${cfg}.ports="${port}"
    done
    bridge_network_dirty=1
    m_debug "remove bridge port $bridge_scan_target_port from bridge device $cfg"
}

remove_selected_bridge_ports()
{
    local port

    for port in $bridge_ports_selected; do
        bridge_scan_target_port="$port"
        config_load network
        config_foreach remove_bridge_port_from_device device
    done
}

ensure_bridge_device()
{
    local wwan_port="$1"
    local bridge_section
    local desired_ports
    local current_type
    local current_name
    local current_ports

    bridge_section=$(get_bridge_device_section)
    bridge_device_section="$bridge_section"
    bridge_device_name=$(resolve_bridge_device_name)
    current_type=$(uci -q get network.${bridge_section}.type)
    current_name=$(uci -q get network.${bridge_section}.name)
    current_ports=$(uci -q get network.${bridge_section}.ports)

    desired_ports="$bridge_ports_selected"
    case " $desired_ports " in
        *" $wwan_port "*) ;;
        *) [ -n "$wwan_port" ] && append desired_ports "$wwan_port" ;;
    esac

    if [ "$(uci -q get network.${bridge_section})" != "device" ] || [ "$current_type" != "bridge" ] || [ "$current_name" != "$bridge_device_name" ] || [ "$current_ports" != "$desired_ports" ]; then
        uci -q set network.${bridge_section}=device
        uci -q set network.${bridge_section}.name="${bridge_device_name}"
        uci -q set network.${bridge_section}.type='bridge'
        uci -q delete network.${bridge_section}.ports
        for port in $desired_ports; do
            uci -q add_list network.${bridge_section}.ports="${port}"
        done
        bridge_network_dirty=1
        m_debug "set dedicated bridge ${bridge_device_name} ports: ${desired_ports}"
    fi
}

ensure_bridge_passthrough()
{
    local wwan_port="$1"

    bridge_device_name=""
    bridge_device_section=$(get_bridge_device_section)
    remove_selected_bridge_ports
    ensure_bridge_device "$wwan_port" || return 1
}

get_bridge_management_section()
{
    local safe_cfg
    safe_cfg=$(sanitize_bridge_id "$modem_config")
    [ -z "$safe_cfg" ] && safe_cfg="modem"
    echo "qmodem_mgmt_${safe_cfg}"
}

find_lan_firewall_zone()
{
    local cfg="$1"
    local name

    config_get name "$cfg" name
    [ "$name" = "lan" ] && lan_firewall_zone="$cfg"
}

ensure_bridge_management_interface()
{
    local management_section
    local management_address
    local management_prefix
    local octets
    local octet

    management_section=$(get_bridge_management_section)
    management_address=${bridge_management_ip%/*}
    management_prefix=${bridge_management_ip#*/}
    [ "$management_address" = "$bridge_management_ip" ] && return 1
    case "$management_prefix" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$management_prefix" -ge 1 ] && [ "$management_prefix" -le 31 ] || return 1
    octets=$(printf '%s\n' "$management_address" | tr '.' ' ')
    [ "$(printf '%s\n' "$octets" | wc -w)" -eq 4 ] || return 1
    for octet in $octets; do
        case "$octet" in
            ''|*[!0-9]*) return 1 ;;
        esac
        [ "$octet" -ge 0 ] && [ "$octet" -le 255 ] || return 1
    done

    uci -q set network.${management_section}=interface
    uci -q set network.${management_section}.modem_config="${modem_config}"
    uci -q set network.${management_section}.proto='static'
    uci -q set network.${management_section}.device="${bridge_device_name}"
    uci -q set network.${management_section}.ipaddr="${management_address}/${management_prefix}"

    lan_firewall_zone=""
    config_load firewall
    config_foreach find_lan_firewall_zone zone
    if [ -n "$lan_firewall_zone" ]; then
        append_to_fw_zone "$lan_firewall_zone" "$management_section"
        firewall_reload_flag=1
    fi
    bridge_network_dirty=1
    m_debug "set bridge management interface $management_section to $bridge_management_ip in lan firewall zone"
}

restore_bridge_backup_ports()
{
    local port="$1"

    [ -n "$port" ] && uci -q add_list network.${restore_bridge_section}.ports="${port}"
}

restore_bridge_port_backup()
{
    local cfg="$1"
    local bind_modem_config
    local source_section

    config_get bind_modem_config "$cfg" modem_config
    [ "$bind_modem_config" = "$modem_config" ] || return

    config_get source_section "$cfg" device_section
    if [ -n "$source_section" ] && [ -n "$(uci -q get network.${source_section})" ]; then
        uci -q delete network.${source_section}.ports
        restore_bridge_section="$source_section"
        config_list_foreach "$cfg" ports restore_bridge_backup_ports
        bridge_network_dirty=1
        m_debug "restore bridge device $source_section"
    fi

    uci -q delete qmodem.${cfg}
    bridge_qmodem_dirty=1
}

cleanup_bridge_passthrough()
{
    local bridge_section
    local management_section

    bridge_network_dirty=0
    bridge_qmodem_dirty=0

    config_load qmodem
    config_foreach restore_bridge_port_backup bridge-port-backup

    bridge_section=$(get_bridge_device_section)
    if [ -n "$(uci -q get network.${bridge_section})" ]; then
        uci -q delete network.${bridge_section}
        bridge_network_dirty=1
        m_debug "delete dedicated bridge section $bridge_section"
    fi
    management_section=$(get_bridge_management_section)
    if [ -n "$(uci -q get network.${management_section})" ]; then
        uci -q delete network.${management_section}
        bridge_network_dirty=1
        m_debug "delete bridge management interface $management_section"
    fi
    lan_firewall_zone=""
    config_load firewall
    config_foreach find_lan_firewall_zone zone
    if [ -n "$lan_firewall_zone" ] && remove_from_fw_zone "$lan_firewall_zone" "$management_section"; then
        firewall_reload_flag=1
    fi
}

set_led()
{
    local type=$1
    local modem_config=$2
    local value=$3
    get_led "$modem_slot"
    case $type in
        sim)
            [ -z "$sim_led" ] && return
            echo $value > /sys/class/leds/$sim_led/brightness
            ;;
        net)
            [ -z "$net_led" ] && return
            cfg_name=$(echo $net_led |tr ":" "_") 
            uci batch << EOF
set system.n${cfg_name}=led
set system.n${cfg_name}.name=${modem_slot}_net_indicator
set system.n${cfg_name}.sysfs=${net_led}
set system.n${cfg_name}.trigger=netdev
set system.n${cfg_name}.dev=${value:-$modem_netcard}
set system.n${cfg_name}.mode="link tx rx"
commit system
EOF

            /etc/init.d/led restart
            ;;
    esac
}

unlock_sim()
{
    pin=$1
    sim_lock_file="/var/run/qmodem/${modem_config}_dir/pincode"
    lock ${sim_lock_file}.lock
    if [ -f "$sim_lock_file" ] && [ "$pin" = "$(cat "$sim_lock_file")" ]; then
        m_debug "pin code is already try"
    else
        
        res=$(cmd_dial_cpin_unlock "$at_port" "$pin")
        case "$?" in
            0)
                m_debug "unlock sim card with pin code $pin success"
                ;;
            *)
                echo $pin > $sim_lock_file
                m_debug "info" "unlock sim card with pin code $pin failed,block try until nextboot"
                ;;
        esac
    fi
    lock -u ${sim_lock_file}.lock

}

get_platform_suggest_pdp_index()
{
    case $manufacturer in
    quectel)
        case $platform in
            lte)
                echo 1
                ;;
            *)
                echo 1
                ;;
        esac
    ;;
    fibocom)
        case $platform in
            mediatek)
                echo 0
                ;;
            *)
                echo 1
                ;;
        esac
    ;;
    *)
        echo 1
        ;;
    esac
}

update_config()
{
    config_load qmodem
    config_get state $modem_config state
    config_get enable_dial $modem_config enable_dial
    config_get modem_path $modem_config path
    config_get dial_tool $modem_config dial_tool
    config_get pdp_type $modem_config pdp_type
    config_get network_bridge $modem_config network_bridge
    config_get metric $modem_config metric
    config_get at_port $modem_config at_port
    config_get manufacturer $modem_config manufacturer
    config_get platform $modem_config platform
    config_get use_ubus $modem_config use_ubus 1
    config_get force_set_apn $modem_config force_set_apn
    config_get pdp_index $modem_config pdp_index
    [ -n "$pdp_index" ] && userset_pdp_index="1" || userset_pdp_index="0"
    config_get suggest_pdp_index $modem_config suggest_pdp_index
    [ -z "$suggest_pdp_index" ] && suggest_pdp_index=$(get_platform_suggest_pdp_index)
    [ -z "$pdp_index" ] && pdp_index=$suggest_pdp_index
    config_get ra_master $modem_config ra_master
    config_get extend_prefix $modem_config extend_prefix
    config_get en_bridge $modem_config en_bridge
    config_get bridge_manager $modem_config bridge_manager
    config_get do_not_add_dns $modem_config do_not_add_dns 1
    config_get dns_list $modem_config dns_list
    config_get dns_v4 $modem_config dns_v4
    config_get dns_v6 $modem_config dns_v6
    config_get huawei_dial_mode $modem_config huawei_dial_mode
    config_get donot_nat $modem_config donot_nat 0
    config_get global_dial main enable_dial
    modem_slot=$(basename $modem_path)
    slot_bridge_ports=""
    ethernet_5g=""
    bridge_ports_selected=""
    bridge_management_ip=""
    bridge_enabled=0
    # config_get ethernet_5g u$modem_config ethernet 转往口获取命令更新，待测试
    config_foreach get_slot_network_config modem-slot
    config_get alias $modem_config alias
    config_get device_bridge_ports "$modem_config" bridge_port
    bridge_ports_selected="$slot_bridge_ports"
    [ -n "$device_bridge_ports" ] && bridge_ports_selected="$device_bridge_ports"
    config_get bridge_management_ip $modem_config bridge_management_ip
    if [ "$en_bridge" = "1" ]; then
        bridge_enabled=1
        donot_nat=1
    fi
    driver=$(get_driver)
    if [ "$use_ubus" = "1" ]; then
        use_ubus_flag="-u"
    else
        use_ubus_flag=""
    fi
    vendor=$(printf '%s' "${manufacturer:-}" | tr 'A-Z' 'a-z')
    update_sim_slot
    case $sim_slot in
        1)
        config_get apn $modem_config apn
        config_get username $modem_config username
        config_get password $modem_config password
        config_get auth $modem_config auth
        config_get pincode $modem_config pincode
        ;;
        2)
        config_get apn $modem_config apn2
        config_get username $modem_config username2
        config_get password $modem_config password2
        config_get auth $modem_config auth2
        config_get pincode $modem_config pincode2
        [ -z "$apn" ] && config_get apn $modem_config apn
        [ -z "$username" ] && config_get username $modem_config username
        [ -z "$password" ] && config_get password $modem_config password
        [ -z "$auth" ] && config_get auth $modem_config auth
        [ -z "$pincode" ] && config_get pincode $modem_config pincode
        ;;
        *)
            config_get apn $modem_config apn
            config_get username $modem_config username
            config_get password $modem_config password
            config_get auth $modem_config auth
            config_get pincode $modem_config pincode
            ;;
    esac
    modem_netcard=$("${SCRIPT_DIR}/modem_netdev.sh" "$modem_config")
    interface_name=$modem_config
    [ -n "$alias" ] && [ "$alias" != "-" ] && interface_name=$alias
    interface6_name=${interface_name}v6
}

check_dial_prepare()
{
    sim_fullfill=0
    config_fullfill=0
    netdev_fullfill=0
    qmodem_port_owned "$modem_config" "$at_port" || return 0
    cpin=$(cmd_dial_cpin_query "$at_port")
    get_sim_status "$cpin"
    [ "$manufacturer" = "neoway" ] && {
        local res
        res=$(cmd_dial_neoway_simcross_iccid "$at_port" | grep -q "ERROR")
        if [ $? -ne 0 ]; then
            sim_state_code="1"
        else
            sim_state_code="0"
        fi
    }
    case $sim_state_code in
        "0")
            m_debug "info sim card is miss"
            ;;
        "1")
            m_debug "info sim card is ready"
            sim_fullfill=1
            ;;
        "2")
            m_debug "pin code required"
            [ -n "$pincode" ] && unlock_sim $pincode
            ;;
        *)
            m_debug "info sim card state is $sim_state_code"
            ;;
    esac
    
    if [ "$sim_fullfill" = "1" ];then
        set_led "sim" $modem_config 255
    else
        set_led "sim" $modem_config 0
    fi
    if [ -n "$modem_netcard" ] && [ -d "/sys/class/net/$modem_netcard" ];then
        netdev_fullfill=1
    else
        netdev_fullfill=0
    fi

    if [ "$enable_dial" = "1" ] && [ "$sim_fullfill" = "1" ] && [ "$state" != "disabled" ] && [ "$global_dial" != 0 ];then
        config_fullfill=1
    fi
    if [ "$config_fullfill" = "1" ] && [ "$sim_fullfill" = "1" ] && [ "$netdev_fullfill" = "1" ] ;then
        cmd_dial_cfun_enable "$at_port"
        return 1
    else
        return 0
    fi
}

check_ip()
{
    case $manufacturer in
            "simcom")
                case $platform in
                    "qualcomm")
                        check_ip_command="AT+CGPADDR=6"
                        ;;
                esac
                ;;
            "neoway")
                case $platform in
                    "unisoc")
                        check_ip_command="AT+CGPADDR=1"
                        ;;
                esac
                ;;
            *)
                check_ip_command="AT+CGPADDR=$pdp_index"
                ;;
        esac

        if [ "$driver" = "mtk_pcie" ]; then
            mbim_port=$(echo "$at_port" | sed 's/at/mbim/g')
            local config=$(umbim -d $mbim_port config)
            ipaddr=$(echo "$config" | grep "ipv4address:" | awk '{print $2}' | cut -d'/' -f1)
            ipaddr="$ipaddr $(echo "$config" | grep "ipv6address:" | awk '{print $2}' | cut -d'/' -f1)"
        else
            ipaddr=$(cmd_dial_command "$at_port" "$check_ip_command" | grep +CGPADDR:)
        fi

        if [ -n "$ipaddr" ];then
            ipv6=$(printf '%s\n' "$ipaddr" | grep -oE "\b([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}\b" | head -n 1)
            if [ -z "$ipv6" ]; then
                ipv6=$(printf '%s\n' "$ipaddr" | tr -d '"' | tr ',' '\n' | sed 's/^[[:space:]]*//' | grep -oE '^([0-9]{1,3}\.){15}[0-9]{1,3}$' | head -n 1)
            fi
            ipv4=$(get_cgpaddr_ipv4 "$ipaddr")
            if [ "$manufacturer" = "simcom" ];then
                ipv4=$(echo $ipaddr | grep -oE "\b([0-9]{1,3}\.){3}[0-9]{1,3}\b" | grep -v "0\.0\.0\.0" | head -n 1)
                ipv6=$(echo $ipaddr | grep -oE "\b([0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4}\b")
            fi
            # disallow_ipv4="0.0.0.0"
            # #remove the disallow ip
            # if [[ "$ipv4" == *"$disallow_ipv4"* ]];then
            #     ipv4=""
            # fi
            connection_status=0
            if [ -n "$ipv4" ];then
                connection_status=1
            fi
            if [ -n "$ipv6" ];then
                connection_status=2
            fi
            if [ -n "$ipv4" ] && [ -n "$ipv6" ];then
                connection_status=3
            fi
        else
            connection_status="-1"
            m_debug "at port response unexpected $ipaddr"
        fi
}

append_to_fw_zone()
{
    local fw_zone=$1
    local if_name=$2
    local fw_zone_path
    source /etc/os-release
    local os_version=${VERSION_ID:0:2}
    case "$fw_zone" in
        ''|*[!0-9]*) fw_zone_path="firewall.${fw_zone}" ;;
        *) fw_zone_path="firewall.@zone[${fw_zone}]" ;;
    esac
    origin_line=$(uci -q get ${fw_zone_path}.network)
    for i in $origin_line; do
        [ "$i" = "$if_name" ] && return
    done
    if [ "$os_version" -le 21 ];then
        if [ -n "$origin_line" ];then
            uci set ${fw_zone_path}.network="${origin_line} ${if_name}"
        elif [ -z "$origin_line" ];then
            uci set ${fw_zone_path}.network="${if_name}"
        fi
    else
        uci add_list ${fw_zone_path}.network=${if_name}
    fi
}

remove_from_fw_zone()
{
    local fw_zone=$1
    local if_name=$2
    local fw_zone_path
    local origin_line
    local network
    local retained_networks=""
    local found=0

    case "$fw_zone" in
        ''|*[!0-9]*) fw_zone_path="firewall.${fw_zone}" ;;
        *) fw_zone_path="firewall.@zone[${fw_zone}]" ;;
    esac
    origin_line=$(uci -q get ${fw_zone_path}.network)
    for network in $origin_line; do
        if [ "$network" = "$if_name" ]; then
            found=1
        else
            append retained_networks "$network"
        fi
    done
    [ "$found" = "1" ] || return 1

    uci -q delete ${fw_zone_path}.network
    for network in $retained_networks; do
        uci -q add_list ${fw_zone_path}.network="$network"
    done
    return 0
}

resolve_dns_lists()
{
    v4_dns_list=""
    v6_dns_list=""
    local entry
    if [ -n "${dns_v4:-}" ] || [ -n "${dns_v6:-}" ]; then
        v4_dns_list="${dns_v4:-}"
        v6_dns_list="${dns_v6:-}"
    elif [ -n "${dns_list:-}" ]; then
        for entry in $dns_list; do
            case "$entry" in
                *:*)
                    v6_dns_list="${v6_dns_list:+$v6_dns_list }$entry"
                    ;;
                *.*)
                    v4_dns_list="${v4_dns_list:+$v4_dns_list }$entry"
                    ;;
            esac
        done
    fi
}

sync_interface_dns()
{
    local iface="$1"
    local desired="$2"
    local cur_peerdns cur_dns norm_desired dns
    cur_peerdns=$(uci -q get "network.${iface}.peerdns")
    cur_dns=$(uci -q get "network.${iface}.dns")
    norm_desired=$(printf '%s\n' "$desired" | xargs)
    if [ -n "$norm_desired" ]; then
        if [ "$cur_peerdns" != "0" ] || [ "$(printf '%s\n' "$cur_dns" | xargs)" != "$norm_desired" ]; then
            uci set "network.${iface}.peerdns=0"
            uci -q del "network.${iface}.dns"
            for dns in $norm_desired; do
                uci add_list "network.${iface}.dns=${dns}"
            done
            network_reload_flag=1
        fi
    else
        if [ -n "$cur_peerdns" ] || [ -n "$cur_dns" ]; then
            uci -q del "network.${iface}.peerdns"
            uci -q del "network.${iface}.dns"
            network_reload_flag=1
        fi
    fi
}

set_if()
{
    qmodem_config_lock || return 1
    if ! qmodem_interface_owned "$interface_name" || ! qmodem_interface_owned "$interface6_name"; then
        m_debug "interface alias belongs to another owner: $interface_name"
        qmodem_config_unlock
        return 1
    fi
    firewall_reload_flag=0
    dhcp_reload_flag=0
    network_reload_flag=0
    interface_update_flag=0
    bridge_network_dirty=0
    bridge_qmodem_dirty=0
    #check if exist
    proto="dhcp"
    protov6="dhcpv6"
    case $manufacturer in
        "quectel")
            case $platform in
                "unisoc")
                    case $driver in
                        "mbim")
                            proto="none"
                            protov6="none"
                            ;;
                        esac
                    ;;
            esac
            ;; 
        "fibocom")
            case $platform in
                "mediatek")
                    proto="static"
                    protov6="dhcpv6"
                    ;;
                esac
            ;;
    esac
    if [ "$bridge_enabled" != "1" ] && [ "$managed_ipv4" = 1 ]; then
        proto="qmodem_runtime"
    fi
    if [ "$bridge_enabled" != "1" ] && [ "$managed_ipv6" = 1 ]; then
        protov6="qmodem_runtime"
    fi
    if [ "$bridge_enabled" = "1" ]; then
        proto="none"
        protov6="none"
    fi
    local effective_metric_v4="$metric" effective_metric_v6=""
    case "$effective_metric_v4" in
        ''|*[!0-9]*|0)
            local _cur_m=""
            _cur_m=$(uci -q get "network.$interface_name.metric" 2>/dev/null || true)
            case "$_cur_m" in
                ''|*[!0-9]*|0) effective_metric_v4="20" ;;
                *) effective_metric_v4="$_cur_m" ;;
            esac
            ;;
    esac
    effective_metric_v6="$metric"
    case "$effective_metric_v6" in
        ''|*[!0-9]*|0)
            local _cur_m6=""
            _cur_m6=$(uci -q get "network.$interface6_name.metric" 2>/dev/null || true)
            case "$_cur_m6" in
                ''|*[!0-9]*|0) effective_metric_v6="$effective_metric_v4" ;;
                *) effective_metric_v6="$_cur_m6" ;;
            esac
            ;;
    esac
    env4="1"
    env6="0"
    case "$(printf '%s' "$pdp_type" | tr 'A-Z' 'a-z')" in
        "ip"|"ethernet")
            env4="1"
            env6="0"
            ;;
        "ipv6")
            env4="0"
            env6="1"
            ;;
        "ipv4v6")
            env4="1"
            env6="1"
            ;;
    esac
    resolve_dns_lists
    if [ "$bridge_enabled" = "1" ]; then
        env4="1"
        env6="0"
    fi
    interface=$(uci -q get network.$interface_name)
    interfacev6=$(uci -q get network.$interface6_name)
    if [ -n "$interface" ] && [ "$(uci -q get network.$interface_name.proto)" != "$proto" ]; then
        uci set network.$interface_name.proto="$proto"
        network_reload_flag=1
    fi
    num=$(qmodem_wan_zone)
    [ -n "$num" ] || { qmodem_config_unlock; return 1; }
    if [ "$env4" -eq 1 ];then
        if [ -z "$interface" ];then
            uci set network.${interface_name}=interface
            uci set network.${interface_name}.modem_config="${modem_config}"
            uci set network.${interface_name}.proto="${proto}"
            [ "$proto" = "qmodem_runtime" ] && uci set network.${interface_name}.family='ipv4'
            uci set network.${interface_name}.defaultroute='1'
            uci set network.${interface_name}.metric="${effective_metric_v4}"
            [ -z "$(uci -q get network.${interface_name}.dns_metric)" ] && uci set network.${interface_name}.dns_metric="${effective_metric_v4}"
            local wwan_num=$(uci -q get firewall.$num.network | grep -w "${interface_name}" | wc -l)
            if [ "$wwan_num" = "0" ]; then
                append_to_fw_zone $num ${interface_name}
            fi
            network_reload_flag=1
            firewall_reload_flag=1
            m_debug "create interface $interface_name with proto $proto and metric $effective_metric_v4"
        else
            [ "$proto" = "qmodem_runtime" ] && [ "$(uci -q get network.${interface_name}.family)" != "ipv4" ] && {
                uci set network.${interface_name}.family='ipv4'
                network_reload_flag=1
            }
            [ -z "$(uci -q get network.${interface_name}.dns_metric)" ] && {
                uci set network.${interface_name}.dns_metric="${effective_metric_v4}"
                network_reload_flag=1
            }
        fi
        sync_interface_dns "$interface_name" "$v4_dns_list"
    else
        if [ -n "$interface" ];then
            uci delete network.${interface_name}
            network_reload_flag=1
            m_debug "delete interface $interface_name"
        fi
    fi
    if [ "$env6" -eq 1 ];then
        if [ -z "$interfacev6" ];then
            # uci set network.lan.ipv6='1' # user decide themself whether to enable IPv6 on LAN.
            # uci set network.lan.ip6assign='64'
            uci set network.${interface6_name}='interface'
            uci set network.${interface6_name}.modem_config="${modem_config}"
            uci set network.${interface6_name}.proto="${protov6}"
            [ "$protov6" = "qmodem_runtime" ] && uci set network.${interface6_name}.family='ipv6'
            [ "$protov6" = "qmodem_runtime" ] && uci set network.${interface6_name}.sourcefilter='1'
            uci set network.${interface6_name}.ifname="@${interface_name}"
            uci set network.${interface6_name}.device="@${interface_name}"
            uci set network.${interface6_name}.metric="${effective_metric_v6}"
            [ -z "$(uci -q get network.${interface6_name}.dns_metric)" ] && uci set network.${interface6_name}.dns_metric="${effective_metric_v6}"
            
            local wwan6_num=$(uci -q get firewall.$num.network | grep -w "${interface6_name}" | wc -l)
            if [ "$wwan6_num" = "0" ]; then
                append_to_fw_zone $num ${interface6_name}
            fi
            network_reload_flag=1
            firewall_reload_flag=1
            m_debug "create interface $interface6_name with proto $protov6 and metric $effective_metric_v6"
        else
            [ "$protov6" = "qmodem_runtime" ] && [ "$(uci -q get network.${interface6_name}.family)" != "ipv6" ] && {
                uci set network.${interface6_name}.family='ipv6'
                network_reload_flag=1
            }
            [ "$protov6" = "qmodem_runtime" ] && [ -z "$(uci -q get network.${interface6_name}.sourcefilter)" ] && {
                uci set network.${interface6_name}.sourcefilter='1'
                network_reload_flag=1
            }
            [ -z "$(uci -q get network.${interface6_name}.dns_metric)" ] && {
                uci set network.${interface6_name}.dns_metric="${effective_metric_v6}"
                network_reload_flag=1
            }
        fi
        sync_interface_dns "$interface6_name" "$v6_dns_list"
        if [ "$ra_master" = "1" ];then
            uci set dhcp.${interface6_name}='dhcp'
            uci set dhcp.${interface6_name}.interface="${interface6_name}"
            uci set dhcp.${interface6_name}.ra='relay'
            uci set dhcp.${interface6_name}.ndp='relay'
            uci set dhcp.${interface6_name}.master='1'
            uci set dhcp.${interface6_name}.ignore='1'
            uci set dhcp.lan.ra='relay'
            uci set dhcp.lan.ndp='relay'
            uci set dhcp.lan.dhcpv6='relay'
            dhcp_reload_flag=1
        elif [ "$extend_prefix" = "1" ];then
            [ "$(uci -q get network.${interface6_name}.extendprefix)" = "1" ] || {
                uci set network.${interface6_name}.extendprefix=1
                network_reload_flag=1
            }
            dhcpv6=$(uci -q get dhcp.${interface6_name})
            if [ -n "$dhcpv6" ];then
                uci delete dhcp.${interface6_name}
                dhcp_reload_flag=1
            fi
        elif [ "$extend_prefix" = "0" ];then
            if [ -n "$(uci -q get network.${interface6_name}.extendprefix)" ]; then
                uci -q delete network.${interface6_name}.extendprefix
                network_reload_flag=1
            fi
            dhcpv6=$(uci -q get dhcp.${interface6_name})
            if [ -n "$dhcpv6" ];then
                uci delete dhcp.${interface6_name}
                dhcp_reload_flag=1
            fi
        else
            dhcpv6=$(uci -q get dhcp.${interface6_name})
            if [ -n "$dhcpv6" ];then
                uci delete dhcp.${interface6_name}
                dhcp_reload_flag=1
            fi
        fi
    else
        if [ -n "$interfacev6" ];then
            uci delete network.${interface6_name}
            network_reload_flag=1
            dhcpv6=$(uci -q get dhcp.${interface6_name})
            if [ -n "$dhcpv6" ];then
                uci delete dhcp.${interface6_name}
                dhcp_reload_flag=1
            fi
            m_debug "delete interface $interface6_name"
        fi
    fi


    set_modem_netcard=$modem_netcard
    if [ -z "$set_modem_netcard" ];then
        m_debug "no netcard found"
    fi
    ethernet_check=$(handle_5gethernet)
    if [ -n "$ethernet_check" ] && [ -n "$ethernet_5g" ] && [ -d "/sys/class/net/$ethernet_5g" ];then
        set_modem_netcard=$ethernet_5g
    fi
    if [ "$bridge_manager" = "misectel-interface-v1" ]; then
        if [ "$bridge_enabled" = "1" ]; then
            if ! external_bridge_manager apply "$set_modem_netcard"; then
                ifdown "${interface_name}" >/dev/null 2>&1
                m_debug "managed bridge setup failed; interface remains down"
                qmodem_config_unlock
                return 1
            fi
            target_netcard="$bridge_device_name"
        else
            if ! external_bridge_manager release "$set_modem_netcard"; then
                m_debug "managed bridge release failed"
                qmodem_config_unlock
                return 1
            fi
            target_netcard="$set_modem_netcard"
        fi
    elif [ "$bridge_enabled" = "1" ]; then
        if ! ensure_bridge_passthrough "$set_modem_netcard"; then
            m_debug "modem bridge port policy failed; interface remains down"
            qmodem_config_unlock
            return 1
        fi
        if ! ensure_bridge_management_interface; then
            m_debug "invalid bridge management IP: $bridge_management_ip"
        fi
        target_netcard="$bridge_device_name"
    else
        cleanup_bridge_passthrough || { qmodem_config_unlock; return 1; }
        target_netcard="$set_modem_netcard"
    fi
    [ -z "$target_netcard" ] && target_netcard="$set_modem_netcard"

    #set led
    set_led "net" $modem_config $set_modem_netcard
    if [ "$env4" -eq 1 ]; then
        origin_netcard=$(uci -q get network.$interface_name.ifname)
        origin_device=$(uci -q get network.$interface_name.device)
        origin_metric=$(uci -q get network.$interface_name.metric)
        origin_proto=$(uci -q get network.$interface_name.proto)
        if [ "$origin_netcard" = "$target_netcard" ] && [ "$origin_device" = "$target_netcard" ] && [ "$origin_metric" = "$effective_metric_v4" ] && [ "$origin_proto" = "$proto" ]; then
            m_debug "interface $interface_name already set to $target_netcard"
        else
            uci set network.${interface_name}.ifname="${target_netcard}"
            uci set network.${interface_name}.device="${target_netcard}"
            uci set network.${interface_name}.modem_config="${modem_config}"
            uci set network.${interface_name}.proto="${proto}"
            [ "$proto" = "qmodem_runtime" ] && uci set network.${interface_name}.family='ipv4'
            uci set network.${interface_name}.metric="${effective_metric_v4}"
            interface_update_flag=1
            m_debug "set interface $interface_name to $target_netcard"
        fi
    fi
    if [ "$env6" -eq 1 ]; then
        local target_v6_dev="@${interface_name}"
        if [ "$env4" -eq 0 ] || [ "$managed_ipv4" = "1" ] || [ "$managed_ipv6" = "1" ]; then
            [ -n "$target_netcard" ] && target_v6_dev="$target_netcard"
        fi
        local origin_v6_metric origin_v6_fam
        origin_v6_metric=$(uci -q get network.${interface6_name}.metric)
        origin_v6_fam=$(uci -q get network.${interface6_name}.family)
        if [ "$(uci -q get network.${interface6_name}.ifname)" != "$target_v6_dev" ] || \
           [ "$(uci -q get network.${interface6_name}.device)" != "$target_v6_dev" ] || \
           [ "$(uci -q get network.${interface6_name}.proto)" != "$protov6" ] || \
           [ "$origin_v6_metric" != "$effective_metric_v6" ] || \
           { [ "$protov6" = "qmodem_runtime" ] && [ "$origin_v6_fam" != "ipv6" ]; }; then
            uci set network.${interface6_name}.ifname="${target_v6_dev}"
            uci set network.${interface6_name}.device="${target_v6_dev}"
            uci set network.${interface6_name}.modem_config="${modem_config}"
            uci set network.${interface6_name}.proto="${protov6}"
            [ "$protov6" = "qmodem_runtime" ] && uci set network.${interface6_name}.family='ipv6'
            uci set network.${interface6_name}.metric="${effective_metric_v6}"
            interface_update_flag=1
        fi
    fi

    [ "$bridge_qmodem_dirty" -eq 0 ] || uci commit qmodem
    if [ "$network_reload_flag" -eq 1 ] || [ "$interface_update_flag" -eq 1 ] || [ "$bridge_network_dirty" -eq 1 ]; then uci commit network; fi
    [ "$firewall_reload_flag" -eq 0 ] || uci commit firewall
    [ "$dhcp_reload_flag" -eq 0 ] || uci commit dhcp
    qmodem_config_unlock
    if [ "$network_reload_flag" -eq 1 ] || [ "$interface_update_flag" -eq 1 ] || [ "$bridge_network_dirty" -eq 1 ]; then
        if [ "$bridge_network_dirty" -eq 1 ]; then /etc/init.d/network restart
        else [ "$env4" != 1 ] || ifup "$interface_name"; [ "$env6" != 1 ] || ifup "$interface6_name"; fi
    fi
    [ "$firewall_reload_flag" -eq 0 ] || /etc/init.d/firewall restart
    [ "$dhcp_reload_flag" -eq 0 ] || /etc/init.d/dhcp restart
    return 0
}

flush_if()
{
    qmodem_config_lock || return 1
    network_reload_needed=0
    qmodem_reload_needed=0
    firewall_reload_flag=0
    config_load network
    remove_target="$modem_config"
    config_foreach flush_ip_cb "interface"
    if [ "$bridge_manager" = "misectel-interface-v1" ]; then
        external_bridge_manager release "" || m_debug "managed bridge release failed during flush"
    else
        cleanup_bridge_passthrough || { qmodem_config_unlock; return 1; }
        [ "$bridge_network_dirty" -eq 1 ] && network_reload_needed=1
        [ "$bridge_qmodem_dirty" -eq 1 ] && qmodem_reload_needed=1
    fi
    set_led "net" $modem_config
    set_led "sim" $modem_config 0
    m_debug "delete interface $interface_name"
    uci commit network
    uci commit dhcp
    [ "$firewall_reload_flag" -eq 0 ] || uci commit firewall
    [ "$qmodem_reload_needed" -eq 1 ] && uci commit qmodem
    qmodem_config_unlock
    if [ "$firewall_reload_flag" -eq 1 ]; then
        /etc/init.d/firewall restart
    fi
    if [ "$network_reload_needed" -eq 1 ]; then
        if [ "$bridge_network_dirty" -eq 1 ]; then /etc/init.d/network restart
        else /etc/init.d/network reload; fi
    fi
}

flush_ip_cb()
{
    local network_cfg=$1
    local bind_modem_config
    config_get bind_modem_config "$network_cfg" modem_config
    if [ "$remove_target" = "$bind_modem_config" ];then
        ifdown "$network_cfg" >/dev/null 2>&1
        local zone
        for zone in $(uci -q show firewall | sed -n "s/^firewall\.\(.*\)=zone$/\1/p"); do
            remove_from_fw_zone "$zone" "$network_cfg" && firewall_reload_flag=1
        done
        uci -q delete dhcp.$network_cfg
        uci delete network.$network_cfg
        network_reload_needed=1
    fi
    
}

dial(){
    exec 7>"$MODEM_RUNDIR/${modem_config}_dir/dial.lock"
    flock -n 7 || return 1
    update_config
    [ "$state" != disabled ] && [ "$enable_dial" = 1 ] && [ "$global_dial" != 0 ] || return 1
    export QMODEM_INSTANCE="$modem_config" QMODEM_INTERFACE="$interface_name"
    QMODEM_GENERATION="$$-$(date +%s)"
    export QMODEM_GENERATION
    ( exec 9>"$MODEM_RUNDIR/${modem_config}_dir/event.lock"; flock -x 9
      printf '%s\n' "$QMODEM_GENERATION" > "$MODEM_RUNDIR/${modem_config}_dir/generation" )
    m_debug "modem_path=$modem_path,driver=$driver,interface=$interface_name,at_port=$at_port,using_sim_slot:$sim_slot,dns_list:$dns_list,dns_v4:$dns_v4,dns_v6:$dns_v6,bridge_enabled:$bridge_enabled,bridge_ports:$bridge_ports_selected,bridge_management_ip:$bridge_management_ip"
    while [ "$dial_prepare" != 1 ] ; do
        sleep 5
        update_config
        [ "$state" != disabled ] && [ "$enable_dial" = 1 ] && [ "$global_dial" != 0 ] || return 1
        check_dial_prepare
        dial_prepare=$?
    done
    resolve_dns_lists
    managed_ipv4=0
    pdp_type_lower=$(printf '%s' "$pdp_type" | tr 'A-Z' 'a-z')
    case "$driver" in qmi|mbim|mhi)
        if [ "$bridge_enabled" != 1 ] && [ "$pdp_type_lower" != ipv6 ] && [ -x /usr/bin/quectel-CM-M ]; then
            if [ "$(uci -q get "qmodem.$modem_config.host_ipv4_owner")" = netifd ] ||
                { [ -x /usr/libexec/qmodem-host-ipv4-owner ] && /usr/libexec/qmodem-host-ipv4-owner "$modem_config"; } ||
                { [ -n "$v4_dns_list" ] && [ "$(uci -q get "qmodem.$modem_config.host_ipv4_owner")" != legacy ]; }; then
                managed_ipv4=1
            fi
        fi;;
    rndis|mtk_pcie)
        if [ "${manufacturer:-}" = "fibocom" ] && [ "${platform:-}" = "mediatek" ] &&
           [ "$bridge_enabled" != 1 ] && [ "$pdp_type_lower" != ipv6 ] &&
           [ "$(uci -q get "qmodem.$modem_config.host_ipv4_owner")" != legacy ]; then
            managed_ipv4=1
        fi;;
    esac
    managed_ipv6=0
    skip_cm_ipv6=0
    host_v6_pref=$(uci -q get "qmodem.$modem_config.host_ipv6_owner" 2>/dev/null || true)
    if [ "$bridge_enabled" != 1 ] && [ "$pdp_type_lower" != ip ]; then
        case "$driver" in
            qmi|mbim|mhi)
                if [ -x /usr/bin/quectel-CM-M ]; then
                    case "$host_v6_pref" in
                        dhcpv6) managed_ipv6=0; skip_cm_ipv6=1 ;;
                        legacy) managed_ipv6=0; skip_cm_ipv6=0 ;;
                        *) managed_ipv6=1; skip_cm_ipv6=0 ;;
                    esac
                fi
                ;;
            mtk_pcie)
                if [ "${manufacturer:-}" = "fibocom" ] && [ "${platform:-}" = "mediatek" ]; then
                    case "$host_v6_pref" in
                        dhcpv6|legacy) managed_ipv6=0 ;;
                        *) managed_ipv6=1 ;;
                    esac
                fi
                ;;
        esac
    fi
    set_if || return 1
    export QMODEM_INTERFACE="$interface_name"
    export QMODEM_INTERFACE6="$interface6_name"
    host_owner=unsupported
    [ "$proto" != dhcp ] || host_owner=netifd
    case "$driver" in qmi|mhi|mbim) host_owner=legacy;; esac
    [ "$managed_ipv4" != 1 ] || host_owner=netifd
    host_v6_owner=dhcpv6
    [ "$protov6" != none ] || host_v6_owner=none
    [ "$managed_ipv6" != 1 ] || host_v6_owner=netifd
    if [ "$host_v6_pref" = legacy ] && [ "$managed_ipv6" != 1 ]; then
        host_v6_owner=legacy
    fi
    jq -n --arg driver "$driver" --arg owner "$host_owner" --arg v6owner "$host_v6_owner" --arg generation "$QMODEM_GENERATION" \
        '{driver:$driver,ipv4_owner:$owner,ipv6_owner:$v6owner,generation:$generation}' > "$MODEM_RUNDIR/${modem_config}_dir/backend.json.tmp"
    mv "$MODEM_RUNDIR/${modem_config}_dir/backend.json.tmp" "$MODEM_RUNDIR/${modem_config}_dir/backend.json"
    notify_qmodem_ttl
    m_debug "dialing $modem_path driver $driver"
    exec_pre_dial $modem_config
    case $driver in
        "qmi")
            qmi_dial
            ;;
        "mbim")
            mbim_dial
            ;;
        "mhi")
            mhi_dial
            ;;
        "ncm")
            at_dial_monitor
            ;;
        "ecm")
            at_dial_monitor
            ;;
        "rndis")
            at_dial_monitor
            ;;
        "mtk_pcie")
            at_dial_monitor
            ;;
        *)
            mbim_dial
            ;;
    esac
}

wwan_hang()
{
    local pid expected actual attempt state
    pid=$(cat "${MODEM_RUNDIR}/${modem_config}_dir/$modem_config.pid" 2>/dev/null)
    expected=$(cat "${MODEM_RUNDIR}/${modem_config}_dir/cm.start" 2>/dev/null)
    case "$pid" in ''|*[!0-9]*) return 0;; esac
    actual=$(awk '{print $22}' "/proc/$pid/stat" 2>/dev/null)
    if [ -n "$expected" ] && [ "$actual" = "$expected" ]; then
        kill "$pid" 2>/dev/null || :
        attempt=0
        while [ "$(awk '{print $22}' "/proc/$pid/stat" 2>/dev/null)" = "$expected" ]; do
            state=$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null)
            [ "$state" != Z ] || break
            attempt=$((attempt+1))
            if [ "$attempt" -eq 10 ]; then kill -KILL "$pid" 2>/dev/null || :; fi
            [ "$attempt" -lt 15 ] || return 1
            sleep 1
        done
    fi
    rm -f "${MODEM_RUNDIR}/${modem_config}_dir/$modem_config.pid" "${MODEM_RUNDIR}/${modem_config}_dir/cm.start"

}

ecm_hang()
{
    m_debug "ecm_hang"
    auto_dial_hang_fail=0
    auto_dial_hang
    auto_dial_hang_fail=$?
    if [ $auto_dial_hang_fail -eq 0 ]; then
        return
    fi
    case "$manufacturer" in
        "quectel")
            at_command="AT+QNETDEVCTL=0,$pdp_index,1"
            ;;
        "fibocom")
            case "$platform" in
                "mediatek")
                    at_command="AT+CGACT=0,$pdp_index"
                    ;;
                *)
                    at_command="AT+GTRNDIS=0,$pdp_index"
                    ;;
            esac
            ;;
        "meig")
            at_command='AT$QCRMCALL=0,0,3,2,'$pdp_index
            ;;
        "huawei")
            case "$platform" in
                "hisilicon")
                    at_command="AT^NDISDUP=${pdp_index:-1},0"
                    ;;
                *)
                    at_command="ATI"
                    ;;
            esac
            ;;
        "neoway")
            delay=3
            at_command='AT$MYUSBNETACT=0,0'
            ;;
        "gosuncn")
            at_command="AT+ZECMCALL=0"
            ;;
        *)
            at_command="ATI"
            ;;
    esac
    cmd_dial_command "${at_port}" "${at_command}"
    [ -n "$delay" ] && sleep "$delay"
}

auto_dial_stop(){
    m_debug "stop auto dial"
    case "$manufacturer" in
        "huawei")
        case "$platform" in
            "unisoc")
            ;;
        esac
        ;;
    esac
}


hang()
{
    m_debug "hang up $modem_path driver $driver"
    case $driver in
        "ncm")
            ecm_hang
            ;;
        "ecm")
            ecm_hang
            ;;
        "rndis")
            ecm_hang
            ;;
        "qmi")
            wwan_hang || return 1
            ;;
        "mbim")
            wwan_hang || return 1
            ;;
        "mhi")
            wwan_hang || return 1
            ;;
    esac
    flush_if
}

mbim_dial(){
    qmi_dial
}

mhi_dial()
{
    qmi_dial
}

qmi_dial()
{
    local apn_auto_mode dial_apn dial_user dial_pass cm_bin qmi_if
    config_get apn_auto_mode "$modem_config" apn_auto_mode ""
    apn_resolve_for_modem "$at_port" "${pdp_index:-1}" "${apn:-}" "$driver" "$manufacturer" "$platform" "${MODEM_RUNDIR}/${modem_config}_dir/apn_state.json" "$apn_auto_mode"
    dial_apn="$RESOLVED_APN"
    dial_user="${username:-}"
    dial_pass="${password:-}"
    [ -z "$dial_user" ] && [ -n "$RESOLVED_APN_USER" ] && dial_user="$RESOLVED_APN_USER"
    [ -z "$dial_pass" ] && [ -n "$RESOLVED_APN_PASS" ] && dial_pass="$RESOLVED_APN_PASS"
    cm_bin="quectel-CM"
    [ -e "/usr/bin/quectel-CM-M" ] && cm_bin="quectel-CM-M" && tom_modified=1
    set -- "$cm_bin"
    case "$(printf '%s' "$pdp_type" | tr 'A-Z' 'a-z')" in
        "ip") set -- "$@" -4 ;;
        "ipv6") set -- "$@" -6 ;;
        "ipv4v6") set -- "$@" -4 -6 ;;
        *) set -- "$@" -4 -6 ;;
    esac

    if [ -n "$pdp_index" ] && [ "$userset_pdp_index" = "1" ]; then
        set -- "$@" -n "$pdp_index"
    fi
    if [ "$manufacturer" = "telit" ] && [ "$force_set_apn" != "1" ];then
        m_debug 'please use force apn set for telit modem'
    fi
    if [ -z "$dial_apn" ] && [ "$driver" = "mbim" ]; then
        dial_apn="auto"
    fi
    if [ -n "$dial_apn" ]; then
        set -- "$@" -s "$dial_apn"
        if [ -n "$dial_user" ]; then
            set -- "$@" "$dial_user"
            if [ -n "$dial_pass" ]; then
                set -- "$@" "$dial_pass"
                [ -n "$auth" ] && [ "$auth" != "none" ] && set -- "$@" "$auth"
            elif [ -n "$auth" ] && [ "$auth" != "none" ]; then
                set -- "$@" "" "$auth"
            fi
        fi
    fi
    if [ -n "$modem_netcard" ]; then
        qmi_if="$modem_netcard"
        local _lower_dir="" _parent_net=""
        for _lower_dir in "/sys/class/net/$modem_netcard"/lower_*; do
            if [ -e "$_lower_dir" ]; then
                _parent_net="${_lower_dir##*lower_}"
                break
            fi
        done
        if [ -z "$_parent_net" ] && [ -f "/sys/class/net/$modem_netcard/device/ifindex" ]; then
            _parent_net=$(basename "$(readlink -f "/sys/class/net/$modem_netcard/device")")
        fi
        if [ -n "$_parent_net" ] && [ "$_parent_net" != "$modem_netcard" ]; then
            qmi_if="$_parent_net"
        else
            case "$modem_netcard" in
                wwan*[_.]*|rmnet*[_.]*)
                    qmi_if="${modem_netcard%%[_.]*}"
                    ;;
                qmimux*)
                    # Fallback when sysfs lower_* is absent
                    qmi_if="$modem_netcard"
                    ;;
            esac
        fi
        set -- "$@" -i "$qmi_if"
    fi
    if [ "$bridge_enabled" = "1" ];then
        set -- "$@" -b
    fi
    if [ "$do_not_add_dns" = "1" ];then
        set -- "$@" -D
    fi
    if [ -e "/usr/bin/quectel-CM-M" ];then
        [ -n "$metric" ] && set -- "$@" -d -M "$metric"
        [ "$managed_ipv4" = 1 ] && set -- "$@" -E
        [ "$managed_ipv6" = 1 ] && set -- "$@" -W
        [ "$skip_cm_ipv6" = 1 ] && set -- "$@" -K
        [ "$force_set_apn" = "1" ] && set -- "$@" -F
    fi
    set -- "$@" -f "$log_file"
    while true; do
        m_debug "dialing: $*"
        "$@" 7>&- &
        local cm_pid=$!
        echo "$cm_pid" > "${MODEM_RUNDIR}/${modem_config}_dir/$modem_config.pid"
        awk '{print $22}' "/proc/$cm_pid/stat" > "${MODEM_RUNDIR}/${modem_config}_dir/cm.start"
        m_debug "pid: $!"
        wait "$cm_pid"
        [ "$(cat "$MODEM_RUNDIR/${modem_config}_dir/generation" 2>/dev/null)" = "$QMODEM_GENERATION" ] || return
        sleep 5
        m_debug "quectel-CM exited, retrying dial"
    done
}

at_dial()
{
    if [ -z "$pdp_type" ];then
        pdp_type="IP"
    fi
    local apn_auto_mode dial_apn dial_user dial_pass apn_append
    config_get apn_auto_mode "$modem_config" apn_auto_mode ""
    apn_resolve_for_modem "$at_port" "${pdp_index:-1}" "${apn:-}" "$driver" "$manufacturer" "$platform" "${MODEM_RUNDIR}/${modem_config}_dir/apn_state.json" "$apn_auto_mode"
    dial_apn="$RESOLVED_APN"
    dial_user="${username:-}"
    dial_pass="${password:-}"
    [ -z "$dial_user" ] && [ -n "$RESOLVED_APN_USER" ] && dial_user="$RESOLVED_APN_USER"
    [ -z "$dial_pass" ] && [ -n "$RESOLVED_APN_PASS" ] && dial_pass="$RESOLVED_APN_PASS"
    [ -n "$dial_apn" ] && apn_append=",\"$dial_apn\"" || apn_append=""
    pdp_type=$(echo $pdp_type | tr 'a-z' 'A-Z')
    case $manufacturer in
        "quectel")
            [ "$donot_nat" = "1" ] && nat_cfg="AT+QCFG=\"nat\",0" || nat_cfg="AT+QCFG=\"nat\",1"
            case $platform in
                "hisilicon")
                    at_command="AT+QNETDEVCTL=1,1,1"
                    cgdcont_command=""
                    ;;

                "unisoc")
                    at_command="AT+QNETDEVCTL=1,$pdp_index,1" # +QNETDEVCTL: <cid>,<op>,<state> 
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    ;;
                *)
                    at_command="AT+QNETDEVCTL=3,$pdp_index,1" #LTE Standard AT+QNETDEVCTL=<connect_type>[,<CID>[,<URC_switch>]] 
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    ;;
            esac
            ;;
        "fibocom")
            case $platform in
                "qualcomm")
                    at_command="AT+GTRNDIS=1,$pdp_index"
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    if [ -n "$auth" ]; then
                        case $auth in
                            "pap")
                                auth_num=1 ;;
                            "chap")
                                auth_num=2 ;;
                            "auto"|"both"|"MsChapV2")
                                auth_num=3 ;;
                            *)
                                auth_num=0 ;;
                        esac
                        if [ -n "$dial_user" ] || [ -n "$dial_pass" ] && [ "$auth_num" != "0" ] ; then
                            ppp_auth_command="AT+MGAUTH=$pdp_index,$auth_num,\"$dial_user\",\"$dial_pass\""
                        fi
                    fi
                    ;;
                "mediatek")
                    # delay=3
                    # [ "$dial_apn" = "auto" ] || [ -z "$dial_apn" ] && dial_apn="cbnet"
                    if [ "$pdp_index" = "3" ];then
                        delay=3
                        [ "$dial_apn" = "auto" ] || [ -z "$dial_apn" ] && dial_apn="cbnet"
                        m_debug "Due to a historical issue (https://github.com/FUjr/QModem/issues/179#issuecomment-3968653343), the fm350 pdp_index was incorrectly set to 3, which caused dialing to work but remain unstable. In version 2026.2.27, we have fixed this issue."
                        m_debug "To avoid unexpectedly removing legacy configuration files, we applied additional handling to ensure consistent behavior with previous versions. However, if you see this message, please manually set the pdp_index to 0. We apologize for any inconvenience caused."
                    fi
                    at_command="AT+CGACT=1,$pdp_index"
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\",\"$dial_apn\""
                    ;;
                "lte")
                    at_command="AT+GTRNDIS=1,$pdp_index"
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    if [ -n "$auth" ]; then
                        case $auth in
                            "pap") 
                                auth_num=1 ;;
                            "chap") 
                                auth_num=2 ;;
                            "auto"|"both"|"MsChapV2") 
                                auth_num=3 ;;
                            *) 
                                auth_num=0 ;;
                        esac
                        if [ -n "$dial_user" ] || [ -n "$dial_pass" ] && [ "$auth_num" != "0" ] ; then
                            ppp_auth_command="AT+MGAUTH=$pdp_index,$auth_num,\"$dial_user\",\"$dial_pass\""
                        fi
                    fi
                    ;;
                "unisoc")
                    at_command="AT+GTRNDIS=1,$pdp_index"
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    if [ -n "$auth" ]; then
                        case $auth in
                            "pap") 
                                auth_num=1 ;;
                            "chap") 
                                auth_num=2 ;;
                            "auto"|"both"|"MsChapV2") 
                                auth_num=3 ;;
                            *) 
                                auth_num=0 ;;
                        esac
                        if [ -n "$dial_user" ] || [ -n "$dial_pass" ] && [ "$auth_num" != "0" ] ; then
                            ppp_auth_command="AT+MGAUTH=$pdp_index,$auth_num,\"$dial_user\",\"$dial_pass\""
                        fi
                    fi
            esac
            ;;
        "huawei")
            case $platform in
                "hisilicon")
                    at_command="AT^NDISDUP=${pdp_index:-1},1"
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    if [ -n "$auth" ]; then
                        case $auth in
                            "pap")
                                auth_num=1 ;;
                            "chap"|"auto"|"both"|"MsChapV2")
                                auth_num=2 ;;
                            *)
                                auth_num=0 ;;
                        esac
                        if { [ -n "$dial_user" ] || [ -n "$dial_pass" ]; } && [ "$auth_num" != "0" ] ; then
                            plmn=$(cmd_dial_cops_numeric_query "$at_port" 2>/dev/null | tr -d '\r' | grep '+COPS:' | sed 's/+COPS: //g' | cut -d',' -f3 | tr -d ' "' | grep -oE '^[0-9]{5,6}$' | head -n 1)
                            if [ -z "$plmn" ]; then
                                imsi_full=$(cmd_generic_cimi "$at_port" 2>/dev/null | tr -d '\r' | grep -oE '[0-9]{14,15}' | head -n 1)
                                if [ -n "$imsi_full" ]; then
                                    if type apn_plmn_from_imsi >/dev/null 2>&1; then
                                        plmn=$(apn_plmn_from_imsi "$imsi_full" 2>/dev/null || printf '%s' "$imsi_full" | cut -c1-5)
                                    else
                                        plmn=$(printf '%s' "$imsi_full" | cut -c1-5)
                                    fi
                                fi
                            fi
                            [ -z "$plmn" ] && plmn="00000"
                            ppp_auth_command="AT^AUTHDATA=$pdp_index,$auth_num,$plmn,\"$dial_pass\",\"$dial_user\""
                        fi
                    fi
                    ;;
            esac
            ;;
        "simcom")
            case $platform in
                "asrmicro")                    
                    at_command="AT+CGACT=1,$pdp_index"
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    ;;
                "qualcomm")
                    local cnmp=$(cmd_dial_cnmp_query "$at_port" | grep "+CNMP:" | sed 's/+CNMP: //g' | sed 's/\r//g')
                    at_command="AT+CNMP=$cnmp;+CNWINFO=1"
                    cgdcont_command="AT+CGDCONT=1,\"$pdp_type\""$apn_append
                    ;;
                "lte")
                    at_command="AT+CGACT=1,$pdp_index"
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    ;;
            esac
            ;;
        "meig")
            case $platform in
                "qualcomm")
                    at_command='AT$QCRMCALL=1,0,3,2,'$pdp_index
                    cgdcont_command="AT+CGDCONT=1,\"$pdp_type\""$apn_append
                    ;;
            esac
            ;;
        "neoway")
            case $platform in
                "unisoc")
                    at_command='AT$MYUSBNETACT=0,1'
                    cgdcont_command="AT+CGDCONT=1,\"$pdp_type\""$apn_append
                    ;;
            esac
            ;;
        "telit")
            case $platform in
                "qualcomm")
                    at_command="AT#ICMAUTOCONN=1,$pdp_index"
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    ;;
            esac
            ;;
        "gosuncn")
            case $platform in
                "lte")
                    at_command="AT+ZECMCALL=1"
                    cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_type\""$apn_append
                    ;;
            esac
            ;;
    esac
	m_debug "dialing: vendor:$manufacturer; platform:$platform; driver:$driver; apn:$dial_apn; command:$at_command pdp_index:$pdp_index"
    m_debug "dial_cmd: $at_command; cgdcont_cmd: $cgdcont_command; ppp_auth_cmd: $ppp_auth_command"
	case $driver in
        "mtk_pcie")
            mbim_port=$(echo "$at_port" | sed 's/at/mbim/g')
            [ -n "$dial_apn" ] || dial_apn="auto"
        	rf_status=$(umbim -d  $mbim_port radio|sed -n 's/.*swradiostate: *//p')
        	[ "$rf_status" = "off" ] && umbim -d  $mbim_port radio on
        	umbim -d $mbim_port disconnect
        	sleep 1
        	umbim -d $mbim_port connect 0 --apn "$dial_apn"
		 	;;
		*)
			if [ "$manufacturer" = "fibocom" ] && [ "$platform" = "mediatek" ]; then
				cmd_dial_command "${at_port}" "AT+CGPIAF=1,0,0,0" >/dev/null 2>&1 || true
			fi
			[ -n "$cgdcont_command" ] && cmd_dial_command "${at_port}" "${cgdcont_command}"
            [ -n "$ppp_auth_command" ] && cmd_dial_command "${at_port}" "$ppp_auth_command"
            [ -n "$nat_cfg" ] && cmd_dial_command "${at_port}" "$nat_cfg"
			cmd_dial_command "${at_port}" "$at_command"
		 	;;
	esac
}

at_auto_dial()
{
    case $manufacturer in
        "huawei")
            case "$platform" in
                "unisoc")
                    huawei_auto_dial_unisoc
                    return 0
                    ;;
            esac
            ;;
        "openluat")
            case "$platform" in
                "unisoc")
                    openluat_auto_dial_unisoc
                    return 0
                    ;;
            esac
            ;;
    esac
    return 1
}

openluat_auto_dial_unisoc()
{
    local at_command="AT+RNDISCALL=1"
    local at_res
    local at_res_log
    m_debug "openluat_auto_dial: enable RNDIS/ECM auto dial(no monitor)"
    m_debug "openluat_auto_dial: vendor:$manufacturer; platform:$platform; driver:$driver; command:$at_command; pdp_index:$pdp_index; at_port:$at_port"
    at_res=$(cmd_dial_command "$at_port" "$at_command")
    at_res_log=$(echo "$at_res" | tr '\r\n' '  ')
    if echo "$at_res" | grep -q "OK"; then
        m_debug "openluat_auto_dial: RNDIS/ECM enabled successfully"
    else
        m_debug "openluat_auto_dial: unexpected response from $at_command: $at_res_log"
    fi
    # Air724UG maintains the PDP connection itself. Always report auto-dial
    # support so the generic AT dialer does not fall back to AT+COPS=0,0.
    return 0
}

huawei_auto_dial_unisoc()
{
    local apn_auto_mode dial_apn pdp_upper
    config_get apn_auto_mode "$modem_config" apn_auto_mode ""
    apn_resolve_for_modem "$at_port" "${pdp_index:-1}" "${apn:-}" "$driver" "$manufacturer" "$platform" "${MODEM_RUNDIR}/${modem_config}_dir/apn_state.json" "$apn_auto_mode"
    dial_apn="$RESOLVED_APN"
    pdp_upper=$(printf '%s' "${pdp_type:-IPV4V6}" | tr 'a-z' 'A-Z')
    m_debug "huawei_auto_dial: auto dial(no monitor)"
    m_debug "huawei_auto_dial: vendor:$manufacturer; platform:$platform; driver:$driver; apn:$dial_apn; command:$at_command; pdp_index:$pdp_index; huawei_dial_mode:$huawei_dial_mode; at_port:$at_port"
    # dial prepare
    if [ -n "$dial_apn" ]; then
        cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_upper\",\"$dial_apn\""
    else
        cgdcont_command="AT+CGDCONT=$pdp_index,\"$pdp_upper\""
    fi
    cmd_dial_command "$at_port" "$cgdcont_command"
    # get current auto dial setting
    at_command='AT^SETAUTODIAL?'
    at_res=$(cmd_dial_command "$at_port" "$at_command" | grep 'SETAUTO')
    # return ^SETAUTODAIL:1,x
    current_setting=${at_res##*:}
    dial_status=$(echo "$current_setting" | cut -d ',' -f 1)
    current_dial_mode=$(echo "$current_setting" | cut -d ',' -f 2)
    m_debug "current dial status: $dial_status, current dial mode: $current_dial_mode"
    # if dial stat is disabled, or when huawei_dial_mode is not empty and current dial mode is not equal to huawei_dial_mode, enable dial
    if [ "$dial_status" = "0" ] || [ ! -z "$huawei_dial_mode" ] && [ "$current_dial_mode" != "$huawei_dial_mode" ]; then
        [ -n "$huawei_dial_mode" ] && dial_mode=",$huawei_dial_mode" || dial_mode=",4"
        at_command="AT^SETAUTODIAL=1$dial_mode"
        cmd_dial_command "$at_port" "$at_command"
    fi
}

auto_dial_hang_huawei_unisoc()
{
    m_debug "huawei_auto_hang"
    at_command='AT^SETAUTODIAL?'
    current_setting=$(cmd_dial_command "$at_port" "$at_command" | grep 'SETAUTO')
    # return ^SETAUTODAIL:1,x
    current_setting=${current_setting##*:}
    dial_status=$(echo "$current_setting" | cut -d ',' -f 1)
    if [ "$dial_status" = "1" ]; then 
        at_command="AT^SETAUTODIAL=0"
        cmd_dial_command "$at_port" "$at_command"
        m_debug "huawei_at_hang: auto hang done"
        m_debug "huawei_at_hang: turning radio off"
        off_cmd="AT+CFUN=0"
        on_cmd="AT+CFUN=1"
        cmd_dial_command "$at_port" "$off_cmd"
        m_debug "huawei_at_hang: turning radio on"
        cmd_dial_command "$at_port" "$on_cmd"
        return 0
    fi
    return 1
}

auto_dial_hang_openluat_unisoc()
{
    m_debug "openluat auto dial hang: keep modem PDP/RNDIS active; stop host interface only"
    return 0
}

auto_dial_hang(){
    m_debug "auto_dial_hang"
    case "$manufacturer" in 
        "huawei")
            case "$platform" in
                "unisoc")
                    auto_dial_hang_huawei_unisoc
                    return $?
                    ;;
            esac
            ;;
        "openluat")
            case "$platform" in
                "unisoc")
                    auto_dial_hang_openluat_unisoc
                    return $?
                    ;;
            esac
            ;;
    esac
    return 1
}

fm350_safe_gateway()
{
    local _ip="$1" _prefix _last
    _prefix="${_ip%.*}"
    _last="${_ip##*.}"
    if [ "$_last" = "1" ]; then
        printf '%s.2' "$_prefix"
    else
        printf '%s.1' "$_prefix"
    fi
}

fm350_parse_gtdns_v4()
{
    printf '%s\n' "$1" | awk -F'"' '
        /\+GTDNS:/ {
            c = 0
            for (i = 2; i <= NF; i += 2) {
                n = split($i, parts, ",")
                for (j = 1; j <= n; j++) {
                    gsub(/[[:space:]\r]/, "", parts[j])
                    if (parts[j] ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && parts[j] != "0.0.0.0") {
                        out[++c] = parts[j]
                    }
                }
            }
            if (c >= 1) print out[1]
            if (c >= 2) print out[2]
            exit
        }'
}

fm350_publish_down()
{
    local _dev="${modem_netcard:-}"
    [ -n "$_dev" ] || return 0
    if [ "${managed_ipv4:-0}" = "1" ] && [ -x /usr/libexec/qmodem-ipv4-event ]; then
        /usr/libexec/qmodem-ipv4-event down "$_dev" 0.0.0.0 255.255.255.0 0.0.0.0 0.0.0.0 0.0.0.0 0 >/dev/null 2>&1 || true
    fi
    if [ "${managed_ipv6:-0}" = "1" ] && [ -x /usr/libexec/qmodem-ipv6-event ]; then
        /usr/libexec/qmodem-ipv6-event down "$_dev" :: 0 :: :: :: 0 >/dev/null 2>&1 || true
    fi
}

ip_change_fm350()
{
    m_debug "ip_change_fm350"
    local public_dns1_ipv4="223.5.5.5"
    local public_dns2_ipv4="119.29.29.29"
    local netmask="255.255.255.0"
    local ipv4_config="" gateway="" ipv4_dns1="" ipv4_dns2="" v4_mtu="0"
    local v6_addr="" v6_plen="64" v6_gw="::" v6_dns1="::" v6_dns2="::" v6_mtu="0"

    if [ "$driver" = "mtk_pcie" ]; then
        mbim_port=$(echo "$at_port" | sed 's/at/mbim/g')
        local config
        config=$(umbim -d "$mbim_port" config)
        ipv4_config=$(printf '%s\n' "$config" | awk '/ipv4address:/ {split($2,a,"/"); print a[1]; exit}')
        gateway=$(printf '%s\n' "$config" | awk '/ipv4gateway:/ {print $2; exit}')
        ipv4_dns1=$(printf '%s\n' "$config" | awk '/ipv4dnsserver:/ {print $2; exit}')
        ipv4_dns2=$(printf '%s\n' "$config" | awk '/ipv4dnsserver:/ {a[++n]=$2} END {if(n>=2) print a[2]}')
        v4_mtu=$(printf '%s\n' "$config" | awk '/ipv4mtu:/ {print $2; exit}')
        case "$v4_mtu" in ''|*[!0-9]*) v4_mtu="0" ;; esac
        if [ "${managed_ipv6:-0}" = "1" ]; then
            local v6_raw
            v6_raw=$(printf '%s\n' "$config" | awk '/ipv6address:/ {print $2; exit}')
            v6_addr="${v6_raw%%/*}"
            case "$v6_raw" in */*) v6_plen="${v6_raw##*/}" ;; *) v6_plen="64" ;; esac
            v6_gw=$(printf '%s\n' "$config" | awk '/ipv6gateway:/ {print $2; exit}')
            v6_dns1=$(printf '%s\n' "$config" | awk '/ipv6dnsserver:/ {print $2; exit}')
            v6_dns2=$(printf '%s\n' "$config" | awk '/ipv6dnsserver:/ {a[++n]=$2} END {if(n>=2) print a[2]}')
            v6_mtu=$(printf '%s\n' "$config" | awk '/ipv6mtu:/ {print $2; exit}')
            case "$v6_mtu" in ''|*[!0-9]*) v6_mtu="0" ;; esac
            [ -n "$v6_gw" ] || v6_gw="::"
            [ -n "$v6_dns1" ] || v6_dns1="::"
            [ -n "$v6_dns2" ] || v6_dns2="::"
        fi
    else
        response=$(cmd_dial_cgpaddr "$at_port" "$pdp_index")
        ipv4_config=$(get_cgpaddr_ipv4 "$response")
        local rdp_resp
        rdp_resp=$(cmd_dial_command "$at_port" "AT+CGCONTRDP=$pdp_index" 2>/dev/null | tr -d '\r' | grep '+CGCONTRDP:' | head -n 1 || true)
        if [ -n "$rdp_resp" ]; then
            local rdp_gw rdp_dns1 rdp_dns2
            rdp_gw=$(printf '%s' "$rdp_resp" | awk -F',' '{gsub(/[ "]/,"",$5); print $5}')
            rdp_dns1=$(printf '%s' "$rdp_resp" | awk -F',' '{gsub(/[ "]/,"",$6); print $6}')
            rdp_dns2=$(printf '%s' "$rdp_resp" | awk -F',' '{gsub(/[ "]/,"",$7); print $7}')
            case "$rdp_gw" in [0-9]*.[0-9]*.[0-9]*.[0-9]*) [ "$rdp_gw" != "0.0.0.0" ] && gateway="$rdp_gw" ;; esac
            case "$rdp_dns1" in [0-9]*.[0-9]*.[0-9]*.[0-9]*) [ "$rdp_dns1" != "0.0.0.0" ] && ipv4_dns1="$rdp_dns1" ;; esac
            case "$rdp_dns2" in [0-9]*.[0-9]*.[0-9]*.[0-9]*) [ "$rdp_dns2" != "0.0.0.0" ] && ipv4_dns2="$rdp_dns2" ;; esac
        fi
        if [ -z "$ipv4_dns1" ]; then
            response=$(cmd_dial_gtdns "$at_port" "$pdp_index")
            local _gtdns_lines
            _gtdns_lines=$(fm350_parse_gtdns_v4 "$response")
            ipv4_dns1=$(printf '%s\n' "$_gtdns_lines" | sed -n '1p')
            [ -z "$ipv4_dns2" ] && ipv4_dns2=$(printf '%s\n' "$_gtdns_lines" | sed -n '2p')
        fi
    fi

    if [ -n "$ipv4_config" ]; then
        if [ -z "$gateway" ] || [ "$gateway" = "0.0.0.0" ] || [ "$gateway" = "$ipv4_config" ]; then
            gateway=$(fm350_safe_gateway "$ipv4_config")
        fi
        [ -z "$ipv4_dns1" ] && ipv4_dns1="$public_dns1_ipv4"
        [ -z "$ipv4_dns2" ] && ipv4_dns2="$public_dns2_ipv4"
    fi

    resolve_dns_lists
    if [ "${managed_ipv4:-0}" = "1" ] && [ -x /usr/libexec/qmodem-ipv4-event ]; then
        if [ -n "$ipv4_config" ] && [ -n "$modem_netcard" ]; then
            /usr/libexec/qmodem-ipv4-event up "$modem_netcard" "$ipv4_config" "$netmask" "$gateway" "$ipv4_dns1" "$ipv4_dns2" "$v4_mtu" || \
                m_debug "qmodem-ipv4-event up rejected for $modem_netcard"
            m_debug "runtime updated interface $interface_name ($modem_netcard) to $ipv4_config gw $gateway"
        elif [ -n "$modem_netcard" ]; then
            /usr/libexec/qmodem-ipv4-event down "$modem_netcard" 0.0.0.0 255.255.255.0 0.0.0.0 0.0.0.0 0.0.0.0 0 >/dev/null 2>&1 || true
        fi
    elif [ -n "$ipv4_config" ]; then
        # Legacy host_ipv4_owner=legacy static fallback
        qmodem_config_lock || return 1
        uci set network.${interface_name}.proto='static'
        uci set network.${interface_name}.ipaddr="${ipv4_config}"
        uci set network.${interface_name}.netmask="${netmask}"
        uci set network.${interface_name}.gateway="${gateway}"
        uci set network.${interface_name}.peerdns='0'
        uci -q del network.${interface_name}.dns
        if [ -n "$v4_dns_list" ]; then
            for dns in $v4_dns_list; do
                uci add_list network.${interface_name}.dns="${dns}"
            done
        else
            uci add_list network.${interface_name}.dns="${ipv4_dns1}"
            uci add_list network.${interface_name}.dns="${ipv4_dns2}"
        fi
        uci commit network
        qmodem_config_unlock
        ifdown ${interface_name}
        ifup ${interface_name}
        m_debug "set interface $interface_name to $ipv4_config"
    fi

    if [ "${managed_ipv6:-0}" = "1" ] && [ -x /usr/libexec/qmodem-ipv6-event ] && [ -n "$modem_netcard" ]; then
        if [ -n "$v6_addr" ]; then
            /usr/libexec/qmodem-ipv6-event up "$modem_netcard" "$v6_addr" "$v6_plen" "$v6_gw" "$v6_dns1" "$v6_dns2" "$v6_mtu" || \
                m_debug "qmodem-ipv6-event up rejected for $modem_netcard"
            m_debug "runtime updated interface $interface6_name ($modem_netcard) to $v6_addr/$v6_plen"
        else
            /usr/libexec/qmodem-ipv6-event down "$modem_netcard" :: 0 :: :: :: 0 >/dev/null 2>&1 || true
        fi
    fi
}

handle_5gethernet()
{
    case $manufacturer in
        "quectel")
            case $platform in
                "qualcomm")
                    quectel_qualcomm_ethernet
                    ;;
                "unisoc")
                    quectel_unisoc_ethernet
                    ;;
            esac
            ;;
    esac
}

quectel_unisoc_ethernet()
{
    case "$driver" in
        "ncm"|\
        "ecm"|\
        "rndis")
            check_ethernet_cmd="AT+QCFG=\"ethernet\""
            time=0
            while [ $time -lt 5 ]; do
                result=$(cmd_dial_command "$at_port" "$check_ethernet_cmd" | grep "+QCFG:")
                if [ -n "$result" ]; then
                    if [ -n "$(echo $result | grep "ethernet\",1")" ]; then
                        echo "1"
                        m_debug "5G Ethernet mode is enabled"
                        break
                    fi
                fi
                sleep 5
                time=$((time+1))
            done
        ;;
    esac
}

quectel_qualcomm_ethernet()
{
     case "$driver" in
        "mbim")
            eth_driver_at="AT+QETH=\"eth_driver\""
            data_interface_at="AT+QCFG=\"data_interface\""
            ehter_driver_expect="\"r8125\",1"
            data_interface_expect="\"data_interface\",1"

            time=0
            while [ $time -lt 5 ]; do
                eth_driver_result=$(cmd_dial_command "$at_port" "$eth_driver_at" | grep "+QETH:")
                time=$(($time+1))
                sleep 1
                if [ -n "$eth_driver_result" ];then
                    break
                fi
            done
            time=0
            while [ $time -lt 5 ]; do
                data_interface_result=$(cmd_dial_command "$at_port" "$data_interface_at" | grep "+QCFG:")
                time=$(($time+1))
                sleep 1
                if [ -n "$data_interface_result" ];then
                    break
                fi
            done
            eth_driver_pass=$(echo $eth_driver_result | grep "$ehter_driver_expect")
            data_interface_pass=$(echo $data_interface_result | grep "$data_interface_expect")
            if  [ -n "$eth_driver_pass" ] && [ -n "$data_interface_pass" ];then
                echo "1"
                m_debug "5G Ethernet mode is enabled"
            fi
            ;;
    esac
}

handle_ip_change()
{
    export ipv4
    export ipv6
    export connection_status
    m_debug  "ip changed from $ipv6_cache,$ipv4_cache to $ipv6,$ipv4"
    case $manufacturer in
        "fibocom")
            case $platform in
                "mediatek")
                    ip_change_fm350
                    ;;
            esac
            ;;
    esac
}

check_cfun(){
    at_command="AT+CFUN?"
    response=$(cmd_dial_command "$at_port" "${at_command}")
    cfun_status=$(echo "$response" | tr -d "\r" | grep "+CFUN:" | awk '{print $2}')
    cfun_status=$(echo "$cfun_status" | cut -d',' -f1)
    if [ "$cfun_status" = "1" ]; then
        return 0
    else
        at_command="AT+CFUN=1"
        response=$(cmd_dial_command "$at_port" "${at_command}")
        return 1
    fi
}

check_logfile_line()
{
    local line=$(wc -l $log_file | awk '{print $1}')
    if [ $line -gt 300 ];then
        echo "" > $log_file
        m_debug  "log file line is over 300,clear it"
    fi
}

unexpected_response_count=0
at_dial_monitor()
{
    #check if support auto dial
    check_cfun
    if [ $? -ne 0 ]; then
        m_debug "CFUN is not 1, try to set it to 1"
        sleep 5
        check_cfun
        if [ $? -ne 0 ]; then
            m_debug "Failed to set CFUN to 1, dailing may not work properly"
        else
            m_debug "Successfully set CFUN to 1"
        fi
    fi
    auto_dial_support=0
    at_auto_dial
    auto_dial_support=$?
    if [ $auto_dial_support -eq 0 ]; then
        m_debug "dialing service is managed by modem(auto dial), do not need monitor"
        while true; do
            sleep 30
        done
    fi
    at_dial
    local poll_interval=15 fm350_published=1 err_backoff=15
    if [ "$manufacturer" = "fibocom" ] && [ "$platform" = "mediatek" ]; then
        poll_interval=30
        fm350_published=0
    fi
    ipv4_cache=""
    ipv6_cache=""
    sleep 5
    while true; do
        check_ip
        case $connection_status in
            0)
                if [ "$manufacturer" = "fibocom" ] && [ "$platform" = "mediatek" ] && [ "$fm350_published" = "1" ]; then
                    fm350_publish_down
                    fm350_published=0
                fi
                ipv4_cache=""
                ipv6_cache=""
                err_backoff=15
                at_dial
                sleep 3
                ;;
            -1)
                unexpected_response_count=$((unexpected_response_count+1))
                if [ "$manufacturer" = "fibocom" ] && [ "$platform" = "mediatek" ]; then
                    if [ $unexpected_response_count -gt 3 ]; then
                        at_dial
                        unexpected_response_count=0
                    fi
                    sleep "$err_backoff"
                    [ "$err_backoff" -lt 60 ] && err_backoff=$((err_backoff * 2))
                else
                    if [ $unexpected_response_count -gt 3 ]; then
                        at_dial
                        unexpected_response_count=0
                    fi
                    sleep 5
                fi
                ;;
            *)
                unexpected_response_count=0
                err_backoff=15
                if [ "$fm350_published" != "1" ] || [ "$ipv4" != "$ipv4_cache" ] || [ "$ipv6" != "$ipv6_cache" ]; then
                    handle_ip_change
                    ipv4_cache=$ipv4
                    ipv6_cache=$ipv6
                    [ "$manufacturer" = "fibocom" ] && [ "$platform" = "mediatek" ] && fm350_published=1
                fi

                pdp_type=$(echo "$pdp_type" | tr 'A-Z' 'a-z')
                if [ "${managed_ipv6:-0}" != "1" ] && { [ "$pdp_type" = "ipv4v6" ] || [ "$pdp_type" = "ipv6" ]; }; then
                    local ifup_time
                    ifup_time=$(ubus call "network.interface.$interface6_name" status 2>/dev/null | jsonfilter -e '@.uptime' 2>/dev/null || echo 0)
                    case "$ifup_time" in ''|*[!0-9]*) ifup_time=0 ;; esac
                    if [ "$ifup_time" -ge 5 ]; then
                        local origin_device
                        origin_device=$(uci -q get "network.$interface_name.device" 2>/dev/null || echo "")
                        case "$origin_device" in ''|@*) origin_device="" ;; esac
                        if [ -z "$origin_device" ]; then
                            origin_device=$(uci -q get "network.$interface6_name.device" 2>/dev/null || echo "")
                            case "$origin_device" in ''|@*) origin_device="" ;; esac
                        fi
                        [ -z "$origin_device" ] && origin_device="$modem_netcard"
                        if [ -n "$origin_device" ]; then
                            if command -v rdisc6 >/dev/null 2>&1; then
                                rdisc6 "$origin_device" 7>&- &
                            fi
                            if command -v ndisc6 >/dev/null 2>&1; then
                                ndisc6 fe80::1 "$origin_device" 7>&- &
                            fi
                        fi
                    fi
                fi
                sleep "$poll_interval"
                ;;
        esac
        check_logfile_line
    done
}

case "$2" in
    "hang")
        ( mkdir -p "$MODEM_RUNDIR/${modem_config}_dir"
          exec 9>"$MODEM_RUNDIR/${modem_config}_dir/event.lock"; flock -x 9
          rm -f "$MODEM_RUNDIR/${modem_config}_dir/generation" "$MODEM_RUNDIR/${modem_config}_dir/ipv4.json" "$MODEM_RUNDIR/${modem_config}_dir/ipv6.json" "$MODEM_RUNDIR/${modem_config}_dir/backend.json" )
        notify_qmodem_ttl
        debug_subject="modem_hang"
        update_config
        hang;;
    "dial")
        case "$state" in
            "disabled")
                debug_subject="modem_hang"
                hang;;
            *)
                dial;;
        esac
esac
