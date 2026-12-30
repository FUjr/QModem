#!/bin/sh
. /lib/functions.sh
. /usr/share/qmodem/modem_util.sh

config_name="qmodem"
config_section=$1
init_type=$2

case $init_type in
    post_init)
        # pre-add at commands
        cfg_prefix="post_init"
        debug_subject="post_init"
		if [ -x /usr/sbin/qmodem-settings ]; then
			use_ubus=$(uci -q get "qmodem.$config_section.use_ubus")
			use_ubus=${use_ubus:-1}
			if [ "$use_ubus" = 1 ]; then
				exec /usr/sbin/qmodem-settings apply "$config_section"
			fi
			/usr/sbin/qmodem-settings apply "$config_section" >/dev/null 2>&1 ||
				m_debug "$config_section: direct settings state update failed"
		fi
        ;;
    pre_dial)
        # pre-dial at commands
        cfg_prefix="pre_dial"
        debug_subject="pre_dial"
        ;;
    *)
        m_debug "init_type error"
        exit 1
        ;;
esac

_execute_ats(){
    command=$1
    res=$(at "$at_port" "$command" | tr -d '\r')
    m_debug "execute_ats $config_section: $command $at_port"
    m_debug "execute_ats_result $config_section: $res"
}

_execute_lockcell_boot_hook(){
    local enabled lockcell_delay

    [ "$init_type" = "post_init" ] || return 0

    config_get enabled "$config_section" lockcell_boot_hook_enabled
    qmodem_bool_enabled "$enabled" || return 0

    config_get lockcell_delay "$config_section" lockcell_boot_hook_delay
    case "$lockcell_delay" in ''|*[!0-9]*) lockcell_delay="15" ;; esac
    sleep "$lockcell_delay"

    config_list_foreach "$config_section" lockcell_boot_hook_at_cmds _execute_ats
}

config_load "${config_name}"

config_get delay "$config_section" "${cfg_prefix}_delay"
case "$delay" in ''|*[!0-9]*) delay="" ;; esac

config_get use_ubus "$config_section" use_ubus "1"
if [ "$use_ubus" = "1" ]; then
    use_ubus_flag="-u"
else
    use_ubus_flag=""
fi
export use_ubus_flag

config_get at_port "$config_section" override_at_port
[ -n "$at_port" ] || config_get at_port "$config_section" at_port

if [ -z "$at_port" ] || [ ! -c "$at_port" ]; then
    m_debug "$config_section:at_port is not set or not a character device"
    m_debug "at_port $config_section: $at_port"
    exit 1
fi

if [ -n "$delay" ]; then
    sleep "$delay"
fi

config_list_foreach "$config_section" "${cfg_prefix}_at_cmds" _execute_ats
_execute_lockcell_boot_hook

if [ "$init_type" = post_init ] && [ "${use_ubus:-1}" != 1 ] &&
	[ -x /usr/sbin/qmodem-settings ]; then
	/usr/sbin/qmodem-settings direct-ready "$config_section" >/dev/null 2>&1 ||
		m_debug "$config_section: direct settings completion state failed"
fi
