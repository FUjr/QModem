#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

NET_INIT="$ROOT/files/etc/init.d/qmodem_network"
DIAL_SH="$ROOT/files/usr/share/qmodem/modem_dial.sh"

sh -n "$NET_INIT"
sh -n "$DIAL_SH"

mkdir -p "$TMP/usr/share/qmodem" "$TMP/run"
cat >"$TMP/usr/share/qmodem/instance.sh" <<'EOF'
qmodem_valid_instance() {
	case "$1" in m1|m2) return 0 ;; *) return 1 ;; esac
}
EOF

# Exercise qmodem_network start/reload/stop/reconfigure logic without OpenWrt procd.
cat >"$TMP/harness.sh" <<EOF
#!/bin/sh
set -eu
IPKG_INSTROOT="$TMP"
SCRIPT_DIR="/usr/share/qmodem"
MODEM_RUNDIR="$TMP/run"
service="qmodem_network"
initscript="$TMP/qmodem_network"
CALLS="$TMP/calls"
: >"\$CALLS"

extra_command() { :; }
logger() { :; }
sleep() { :; }
flock() { :; }
procd_add_reload_trigger() { :; }
procd_open_instance() { printf 'open:%s\n' "\$1" >>"\$CALLS"; }
procd_set_param() { :; }
procd_close_instance() { printf 'close\n' >>"\$CALLS"; }
procd_kill() { printf 'kill:%s:%s\n' "\$1" "\$2" >>"\$CALLS"; }
rc_procd() { printf 'rc_procd:%s:%s\n' "\$1" "\${2:-}" >>"\$CALLS"; "\$@"; }
_procd_ubus_call() { printf 'ubus\n'; }
jq() {
	case "\$2" in
		*.modem_m1) printf '%s\n' "\${STATE_M1:-null}" ;;
		*.modem_m2) printf '%s\n' "\${STATE_M2:-null}" ;;
		*) printf 'null\n' ;;
	esac
}
config_load() { :; }
config_get() {
	local out="\$1" sec="\$2" opt="\$3" val=""
	case "\$sec:\$opt" in
		main:enable_dial) val="\${G_EN:-1}" ;;
		m1:enable_dial) val="\${M1_EN:-1}" ;;
		m2:enable_dial) val="\${M2_EN:-1}" ;;
		m1:state) val="\${M1_ST:-enabled}" ;;
		m2:state) val="\${M2_ST:-enabled}" ;;
	esac
	eval "\$out=\\\$val"
}
config_foreach() {
	local fn="\$1"
	"\$fn" m1
	"\$fn" m2
}

# Strip rc.common shebang and load script functions.
sed '1d' "$NET_INIT" | sed -e "s|/var/run/qmodem|$TMP/run|g" -e 's|/usr/share/qmodem/modem_dial.sh|true|g' >"$TMP/qmodem_network.body"
. "$TMP/qmodem_network.body"

# Test 1: reload_service enabling m2 while m1 is already running must call rc_procd _dial m2.
: >"\$CALLS"
STATE_M1='{"running":true}' STATE_M2='null' M1_EN=1 M2_EN=1
reload_service
grep -qx 'rc_procd:_dial:m2' "\$CALLS"
! grep -qx 'rc_procd:_dial:m1' "\$CALLS"

# Test 2: start_service must re-declare already-running m1 AND m2 for procd method=set.
: >"\$CALLS"
STATE_M1='{"running":true}' STATE_M2='null' M1_EN=1 M2_EN=1
start_service
grep -qx 'open:modem_m1' "\$CALLS"
grep -qx 'open:modem_m2' "\$CALLS"
! grep -q '^rc_procd:' "\$CALLS"

# Test 3: stop_service must hang running m1 and never call _dial.
: >"\$CALLS"
STATE_M1='{"running":true}' STATE_M2='null' M1_EN=1 M2_EN=1
stop_service
grep -qx 'kill:qmodem_network:modem_m1' "\$CALLS"
! grep -q '^open:' "\$CALLS"

# Test 4: reconfigure m2 calls hang then rc_procd _dial m2.
: >"\$CALLS"
STATE_M1='{"running":true}' STATE_M2='null' M1_EN=1 M2_EN=1
reconfigure m2
grep -qx 'kill:qmodem_network:modem_m2' "\$CALLS"
grep -qx 'rc_procd:_dial:m2' "\$CALLS"
EOF
sh "$TMP/harness.sh"

# Test 5: modem_dial.sh unlock_sim handles existing lock file without BusyBox ash syntax errors.
mkdir -p "$TMP/var/run/qmodem/m1_dir"
printf '%s\n' '1234' >"$TMP/var/run/qmodem/m1_dir/pincode"
unlock_body=$(awk '/^unlock_sim\(\)/,/^}/' "$DIAL_SH" | sed "s|/var/run/qmodem|$TMP/var/run/qmodem|g")
sh -eu -c "
lock() { :; }
m_debug() { printf '%s\n' \"\$1\"; }
cmd_dial_cpin_unlock() { printf 'UNEXPECTED_UNLOCK\n'; return 1; }
modem_config=m1
at_port=/dev/ttyUSB0
$unlock_body
out=\$(unlock_sim 1234)
[ \"\$out\" = 'pin code is already try' ]
"

echo 'PASS: qmodem_network procd reload/start/stop/reconfigure and modem_dial unlock_sim'
