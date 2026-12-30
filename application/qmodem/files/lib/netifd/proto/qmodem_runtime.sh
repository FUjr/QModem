#!/bin/sh
[ -n "$INCLUDE_ONLY" ] || { . /lib/functions.sh; . ../netifd-proto.sh; init_proto "$@"; }
proto_qmodem_runtime_init_config() {
    proto_config_add_string modem_config
    proto_config_add_string family
    proto_config_add_boolean extendprefix
    proto_config_add_boolean sourcefilter
    available=1
    no_device=0
    no_proto_task=1
}
proto_qmodem_runtime_setup() {
    local interface="$1" instance family flag_file replay_bin
    instance=$(uci -q get "network.$interface.modem_config")
    family=$(uci -q get "network.$interface.family")
    . /usr/share/qmodem/instance.sh
    qmodem_valid_instance "$instance" || return 1
    local base="/var/run/qmodem/${instance}_dir"
    mkdir -p "$base"
    if [ "$family" = "ipv6" ]; then
        flag_file="$base/netifd-enabled-v6"
        replay_bin="/usr/libexec/qmodem-ipv6-event"
    else
        flag_file="$base/netifd-enabled"
        replay_bin="/usr/libexec/qmodem-ipv4-event"
    fi
    ( exec 9>"$base/event.lock"; flock -x 9
      printf '%s\n' "$interface" > "$flag_file" )
    "$replay_bin" replay "$instance" "$interface"
    # The existing procd dial worker is the only PDP owner. Events complete setup.
}
proto_qmodem_runtime_teardown() {
    local interface="$1" instance family base flag_file
    instance=$(uci -q get "network.$interface.modem_config")
    family=$(uci -q get "network.$interface.family")
    . /usr/share/qmodem/instance.sh
    if qmodem_valid_instance "$instance"; then
        base="/var/run/qmodem/${instance}_dir"
        mkdir -p "$base"
        if [ "$family" = "ipv6" ]; then
            flag_file="$base/netifd-enabled-v6"
        else
            flag_file="$base/netifd-enabled"
        fi
        ( exec 9>"$base/event.lock"; flock -x 9
          [ "$(cat "$flag_file" 2>/dev/null)" != "$interface" ] || rm -f "$flag_file" )
    fi
    proto_init_update "*" 0
    proto_send_update "$interface"
}
[ -n "$INCLUDE_ONLY" ] || add_protocol qmodem_runtime
