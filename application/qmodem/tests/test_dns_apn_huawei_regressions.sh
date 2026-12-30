#!/usr/bin/env bash
set -eu

PKG_DIR="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
QM_HOME="${PKG_DIR}/files/usr/share/qmodem"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM

extract_function()
{
	awk -v name="$1" '
		$0 ~ "^" name "\\(\\)[ \t]*\\{?$" { capture = 1 }
		capture { print }
		capture && $0 == "}" { exit }
	' "$2"
}

# 1. DNS split + independent peerdns (synthetic RFC 5737 / RFC 3849 vectors)
eval "$(extract_function resolve_dns_lists "$QM_HOME/modem_dial.sh")"
eval "$(extract_function sync_interface_dns "$QM_HOME/modem_dial.sh")"

dns_v4="" dns_v6="" dns_list="192.0.2.1 2001:db8::53 198.51.100.2"
resolve_dns_lists
[ "$v4_dns_list" = "192.0.2.1 198.51.100.2" ]
[ "$v6_dns_list" = "2001:db8::53" ]

dns_v4="198.51.100.53" dns_v6="2001:db8:53::1" dns_list="203.0.113.9"
resolve_dns_lists
[ "$v4_dns_list" = "198.51.100.53" ]
[ "$v6_dns_list" = "2001:db8:53::1" ]

STATE_DIR="$TMP/uci"
mkdir -p "$STATE_DIR"
uci() {
	case "$1:$2" in
		-q:get)
			key="${3#network.}"
			cat "$STATE_DIR/$key" 2>/dev/null || true
			;;
		set:*)
			kv="$2"
			key="${kv#network.}"; val="${kv#*=}"; key="${key%%=*}"
			printf '%s' "$val" > "$STATE_DIR/$key"
			;;
		-q:del)
			key="${3#network.}"
			rm -f "$STATE_DIR/$key"
			;;
		add_list:*)
			kv="$2"
			key="${kv#network.}"; val="${kv#*=}"; key="${key%%=*}"
			if [ -f "$STATE_DIR/$key" ]; then
				printf ' %s' "$val" >> "$STATE_DIR/$key"
			else
				printf '%s' "$val" > "$STATE_DIR/$key"
			fi
			;;
	esac
}

network_reload_flag=0
sync_interface_dns USB ""
[ ! -f "$STATE_DIR/USB.peerdns" ]
sync_interface_dns USBv6 "2001:db8::53"
[ "$(cat "$STATE_DIR/USBv6.peerdns")" = "0" ]
[ "$(cat "$STATE_DIR/USBv6.dns")" = "2001:db8::53" ]
[ ! -f "$STATE_DIR/USB.peerdns" ]
[ "$network_reload_flag" = "1" ]

network_reload_flag=0
sync_interface_dns USBv6 "2001:db8::53"
[ "$network_reload_flag" = "0" ]

sync_interface_dns USBv6 ""
[ ! -f "$STATE_DIR/USBv6.peerdns" ]
[ ! -f "$STATE_DIR/USBv6.dns" ]
[ "$network_reload_flag" = "1" ]

# 2. APN resolver (synthetic PLMN + AT+CGCONTRDP ERROR soft fallback)
at() {
	case "$2" in
		'AT+CIMI') printf '\n460000000000000\nOK\n' ;;
		'AT+CGCONTRDP=1'|'AT+CGCONTRDP') printf '\nERROR\n' ;;
		'AT+CGDCONT?') printf '\n+CGDCONT: 1,"IPV4V6","","",0,0\nOK\n' ;;
		*) printf '\nERROR\n' ;;
	esac
}
QMODEM_HOME="$QM_HOME"
. "$QM_HOME/apn_resolve.sh"

# Blank APN on ncm keeps carrier default_attach
apn_resolve_for_modem /dev/ttyUSB1 1 "" ncm huawei hisilicon "$TMP/apn1.json" ""
[ -z "$RESOLVED_APN" ]
[ "$RESOLVED_APN_SOURCE" = "default_attach" ]
grep -q '"db_matched_apn":"cmnet"' "$TMP/apn1.json"
grep -q '"source":"default_attach"' "$TMP/apn1.json"

# Explicit auto_db selects cmnet for 460-00
apn_resolve_for_modem /dev/ttyUSB1 1 "auto_db" ncm huawei hisilicon "$TMP/apn2.json" ""
[ "$RESOLVED_APN" = "cmnet" ]
[ "$RESOLVED_APN_SOURCE" = "apns.json" ]

# MBIM requires non-empty APN
apn_resolve_for_modem /dev/ttyUSB1 1 "" mbim quectel qualcomm "$TMP/apn3.json" ""
[ "$RESOLVED_APN" = "cmnet" ]

# Override file takes precedence
printf '{"apns":{"apn":[{"_carrier":"Custom","_mcc":"460","_mnc":"00","_apn":"vpdn.example","_type":"default","_user":"u1","_password":"p1"}]}}\n' > "$TMP/override.json"
QMODEM_APN_OVERRIDE="$TMP/override.json"
APN_OVERRIDE_FILE="$TMP/override.json"
apn_resolve_for_modem /dev/ttyUSB1 1 "auto_db" ncm huawei hisilicon "$TMP/apn4.json" ""
[ "$RESOLVED_APN" = "vpdn.example" ]
[ "$RESOLVED_APN_USER" = "u1" ]
[ "$RESOLVED_APN_PASS" = "p1" ]
[ "$RESOLVED_APN_SOURCE" = "override" ]

# Explicit user APN must keep source="user" and must NOT inject override DB credentials
apn_resolve_for_modem /dev/ttyUSB1 1 "custom.apn" ncm huawei hisilicon "$TMP/apn_exp.json" ""
[ "$RESOLVED_APN" = "custom.apn" ]
[ "$RESOLVED_APN_SOURCE" = "user" ]
[ -z "$RESOLVED_APN_USER" ]
[ -z "$RESOLVED_APN_PASS" ]

# MBIM AT failure preserves literal "auto" (source="mbim_auto")
at() { printf '\nERROR\n'; }
apn_resolve_for_modem /dev/ttyUSB1 1 "" mbim quectel qualcomm "$TMP/apn_mbim.json" ""
[ "$RESOLVED_APN" = "auto" ]
[ "$RESOLVED_APN_SOURCE" = "mbim_auto" ]

# 3-digit MNC MVNO beats 2-digit MNO fallback
printf '{"apns":{"apn":[{"_carrier":"MNO2","_mcc":"206","_mnc":"01","_apn":"mno2.apn","_type":"default"},{"_carrier":"MVNO3","_mcc":"206","_mnc":"018","_apn":"mvno3.apn","_type":"default","_mvno_type":"spn","_user":"mvno","_password":"pw"}]}}\n' > "$TMP/mnc3.json"
QMODEM_APN_OVERRIDE="$TMP/mnc3.json"
APN_OVERRIDE_FILE="$TMP/mnc3.json"
at() {
	case "$2" in
		'AT+CIMI') printf '\n206018123456789\nOK\n' ;;
		*) printf '\nERROR\n' ;;
	esac
}
apn_resolve_for_modem /dev/ttyUSB1 1 "auto_db" ncm quectel qualcomm "$TMP/apn_mnc3.json" ""
[ "$RESOLVED_APN" = "mvno3.apn" ]
[ "$RESOLVED_APN_USER" = "mvno" ]
[ "$RESOLVED_APN_PASS" = "pw" ]

# 3. Huawei/HiSilicon telemetry, DNS, masks, lockband, neighborcell, stats, current_band (synthetic vectors)
json_out="$TMP/json.log"
at_log="$TMP/at.log"
: > "$json_out"
: > "$at_log"
json_add_object() { printf 'OBJ:%s\n' "$1" >> "$json_out"; }
json_close_object() { printf 'ENDOBJ\n' >> "$json_out"; }
json_add_array() { printf 'ARR:%s\n' "$1" >> "$json_out"; }
json_close_array() { printf 'ENDARR\n' >> "$json_out"; }
json_select() { printf 'SEL:%s\n' "$1" >> "$json_out"; }
json_add_string() { printf 'STR:%s=%s\n' "$1" "$2" >> "$json_out"; }
json_add_int() { printf 'INT:%s=%s\n' "$1" "$2" >> "$json_out"; }
json_add_boolean() { printf 'BOOL:%s=%s\n' "$1" "$2" >> "$json_out"; }
qmodem_select_result() { printf 'SEL:result\n' >> "$json_out"; }
add_plain_info_entry() { printf 'PLAIN:%s:%s=%s(%s)\n' "$class" "$1" "$2" "$3" >> "$json_out"; }
add_bar_info_entry() { printf 'BAR:%s:%s=%s[%s..%s %s]\n' "$class" "$1" "$2" "$4" "$5" "$6" >> "$json_out"; }
add_avalible_band_entry() { printf 'BAND:%s=%s\n' "$1" "$2" >> "$json_out"; }
add_ca_info() { printf 'CA:%s:arfcn=%s:pci=%s\n' "$1" "$2" "$3" >> "$json_out"; }
qmodem_add_current_band_cell() { printf 'CB:%s:%s:band=%s:ch=%s:pci=%s:ul=%s:dl=%s:scs=%s\n' "$1" "$2" "$3" "$4" "$6" "$7" "$8" "$9" >> "$json_out"; }
qmodem_bool_enabled() { [ "$1" = "1" ] || [ "$1" = "true" ]; }
get_connect_status() { add_plain_info_entry "connect_status" "Yes" "Connect Status"; }
QMODEM_RUN="$TMP/run"
qmodem_is_pcie_path() { return 1; }
qmodem_detect_link_speed() { :; }
qmodem_append_link_info() { :; }
qmodem_lookup_sim_number_by_iccid() { :; }
eval "$(extract_function qmodem_parse_cnum "$QM_HOME/generic.sh")"
eval "$(extract_function qmodem_add_sim_number_entry "$QM_HOME/generic.sh")"
eval "$(extract_function qmodem_append_pdp_apn_info "$QM_HOME/generic.sh")"

at() {
	printf '%s\n' "$2" >> "$at_log"
	case "$2" in
		'AT^DHCP?') printf '\n^DHCP: 0A00000A,00FFFFFF,0100000A,0100000A,016433C6,357100CB, 1000000000, 500000000\nOK\n' ;;
		'AT^DHCPV6?') printf '\n^DHCPV6: 2001:db8:1:2::1,::,::,::,2001:db8:53::1,2001:db8:53::2\nOK\n' ;;
		'AT^SYSINFOEX') printf '\n^SYSINFOEX: 2,2,0,1,,11,"NR-5GC",111,"NR-5GC"\nOK\n' ;;
		'AT^ICCID?') printf '\n^ICCID: 89010000000000000001\nOK\n' ;;
		'AT+COPS?') printf '\n+COPS: 0,0,"TEST CARRIER",12\nOK\n' ;;
		'AT+CPIN?') printf '+CPIN: READY\nOK\n' ;;
		'AT^SCICHG?') printf '^SCICHG: 0,1\nOK\n' ;;
		'AT^USBMODE?') printf 'super-speed\nOK\n' ;;
		'AT^CARDMODE') printf '^CARDMODE: 2\nOK\n' ;;
		'AT^TDSIMHP?') printf '^TDSIMHP: 1\nOK\n' ;;
		'AT^MBBHWVERSION?') printf '^MBBHWVERSION: "TEST-HW-VA"\nOK\n' ;;
		'AT^CHIPTEMP?') printf '^CHIPTEMP: 350,360,370,380,390,420,430,440,450,460,410,400\nOK\n' ;;
		'AT^THERMLDAUTOSTATUS?') printf '^THERMLDAUTOSTATUS: 1, 0, 0, 0, 0, 0, 11\nOK\n' ;;
		'AT+CGMM') printf '\nTEST-MODEM\nOK\n' ;;
		'AT+CGMI') printf '\nTEST-VENDOR\nOK\n' ;;
		'ATI') printf 'Revision: TEST-REV-1\nOK\n' ;;
		'AT+CIREG?') printf '+CIREG: 1,1\nOK\n' ;;
		'AT^IMSSWITCH?') printf '^IMSSWITCH: 1,0,0\nOK\n' ;;
		'AT^NRIMSSWITCH?') printf '^NRIMSSWITCH: 1\nOK\n' ;;
		'AT^RRCSTAT?') printf '^RRCSTAT: 0,1\nOK\n' ;;
		'AT^C5GOPTION?') printf '^C5GOPTION: 1,1,1\nOK\n' ;;
		'AT^NDISSTATQRY?') printf '^NDISSTATQRY: 1,1,,,"IPV4",1,,,"IPV6"\nOK\n' ;;
		'AT+C5GNSSAIRDP=3') printf '+C5GNSSAIRDP: 3,1,"01"\nOK\n' ;;
		'AT^LENDC?') printf '^LENDC: 1,0,0,0,0\nOK\n' ;;
		'AT+C5GQOSRDP') printf '+C5GQOSRDP: 1,9,,,,,300000,75000\n+C5GQOSRDP: 5,5,,,,,0,0\nOK\n' ;;
		'AT+CGCONTRDP=1'|'AT+CGCONTRDP') printf '\nERROR\n' ;;
		'AT+CGDCONT?') printf '\n+CGDCONT: 1,"IPV4V6","","",0,0\nOK\n' ;;
		'AT^DSAMBR=1') printf '^DSAMBR: 1,200000,50000,"internet",6\nOK\n' ;;
		'AT^DSFLOWQRY') printf '^DSFLOWQRY: 00000010,0000000000001000,0000000000002000,00000100,0000000180000000,0000000200000000\nOK\n' ;;
		'AT^DSFLOWCLR') printf 'OK\n' ;;
		'AT+CNUM') printf '\n+CNUM: "","+10005550100",145\nOK\n' ;;
		'AT+CIMI') printf '\n001010000000000\nOK\n' ;;
		'AT+CGSN') printf '\n860000000000001\nOK\n' ;;
		'AT^MONSC') printf '\n^MONSC: NR,001,01,630000,1,000001A2B,12C,001234,-85,-10,18\nOK\n' ;;
		'AT^HFREQINFO?') printf '\n^HFREQINFO: 0,7,78,630000,3450000,100000,630000,3450000,100000\nOK\n' ;;
		'AT^MONSSC') printf '^MONSSC: NR,632000,064,-96,-11,12,0\n^MONSSC: NR,634000,0C8,-98,-12,10,0\nOK\n' ;;
		'AT^ANTRSSI?') printf '^ANTRSSI: 6,4,-692,-786,-728,-758\nOK\n' ;;
		'AT^NTXPOWER?') printf '^NTXPOWER: 13,-8,25,8,3450000\nOK\n' ;;
		'AT^NRSSBID?') printf '^NRSSBID: 3,-82\nOK\n' ;;
		'AT^MCS=0') printf '^MCS: 18\nOK\n' ;;
		'AT^MCS=1') printf '^MCS: 255\nOK\n' ;;
		'AT^CERSSI?') printf '^CERSSI: 0,0,0,0,0,0,0,0,2,13\nOK\n' ;;
		'AT^SYSCFGEX=?') printf '^SYSCFGEX: ("01","02","03","08"),(2000000680380),(0-2),(0-4),(1E200000095)\nOK\n' ;;
		'AT^SYSCFGEX?') printf '^SYSCFGEX: "080302",2000000680380,1,2,1E200000095\nOK\n' ;;
		'AT^NRFREQLOCK?') printf '^NRFREQLOCK: 3\n0,1\n41,78\nOK\n' ;;
		'AT^LTEFREQLOCK?') printf '^LTEFREQLOCK: 0\nOK\n' ;;
		AT^SYSCFGEX=*|AT^C5GOPTION=*|AT^NRFREQLOCK=*|AT^LTEFREQLOCK=*|AT^SETMODE=*) printf 'OK\n' ;;
		*) printf '\nOK\n' ;;
	esac
}

platform="hisilicon"
_Vendor="huawei"
at_port="/dev/ttyUSB1"
config_section="test_modem"
pdp_index="1"
rm -rf /tmp/qmodem_huawei_static_test_modem
. "$QM_HOME/cmds/generic.sh"
. "$QM_HOME/cmds/huawei.sh"
eval "$(extract_function qmodem_parse_lockband_param "$QM_HOME/generic.sh")"
for fn in \
	_huawei_at_ok _huawei_static_cache_dir _huawei_static_cache_prepare \
	_huawei_static_cache_get _huawei_static_cache_set \
	_huawei_hex_mask_to_bands _huawei_bands_to_hex_mask _huawei_hex_u64_to_dec \
	_huawei_parse_syscfgex_current _huawei_parse_syscfgex_supported_lte _huawei_uci_nr_bands \
	_huawei_query_c5goption _huawei_is_tdd_band _huawei_parse_freqlock \
	_huawei_nrarfcn_to_nr_band _huawei_nr_default_scs \
	_huawei_first_value_line _huawei_earfcn_to_lte_band \
	_le_hex_to_ipv4 _huawei_hex_to_dec _huawei_query_sim_slot \
	get_dns network_info base_info _get_temperature _parse_hfreqinfo get_scs \
	sim_info sim_switch_capabilities get_sim_slot \
	_huawei_append_hisi_cell_metrics _huawei_append_monssc_ca_cells cell_info \
	get_current_band get_current_band_capabilities \
	get_usage_stats write_usage_stats clear_usage_stats \
	get_network_prefer set_network_prefer \
	_get_lockband_hisilicon _set_lockband_hisilicon get_lockband set_lockband \
	get_neighborcell set_neighborcell set_mode
do
	eval "$(extract_function "$fn" "$QM_HOME/vendor/huawei.sh")"
done

# 3a. 64-bit nibble mask math (no BusyBox awk 32-bit overflow)
[ "$(_huawei_hex_mask_to_bands 1E200000095)" = "1 3 5 8 34 38 39 40 41" ]
[ "$(_huawei_bands_to_hex_mask "1,3,5,8,34,38,39,40,41")" = "1E200000095" ]
[ "$(_huawei_bands_to_hex_mask "41,1,41,3")" = "10000000005" ]
[ "$(_huawei_hex_u64_to_dec 0000000180000000)" = "6442450944" ]
[ "$(_huawei_hex_u64_to_dec 0000000200000000)" = "8589934592" ]

# 3b. DNS
[ "$(_le_hex_to_ipv4 016433C6)" = "198.51.100.1" ]
[ "$(_le_hex_to_ipv4 357100CB)" = "203.0.113.53" ]
get_dns
grep -q 'STR:ipv4_dns1=198.51.100.1' "$json_out"
grep -q 'STR:ipv4_dns2=203.0.113.53' "$json_out"
grep -q 'STR:ipv6_dns1=2001:db8:53::1' "$json_out"
grep -q 'STR:ipv6_dns2=2001:db8:53::2' "$json_out"

# 3c. base_info + 12-sensor peak temp + thermal status
: > "$json_out"
base_info
grep -q 'PLAIN:Base Information:Hardware Version=TEST-HW-VA' "$json_out"
grep -q 'PLAIN:Base Information:temperature=46 ' "$json_out"
grep -q 'PLAIN:Base Information:Thermal Sensors=Modem 46.0 / AP 44.0 / BBP 41.0 / RF 37.0 ' "$json_out"
grep -q 'PLAIN:Base Information:Thermal Status=Normal' "$json_out"

# 3d. network_info
: > "$json_out"
network_info
grep -q 'PLAIN:Network Information:network_type=NR-5GC' "$json_out"
grep -q 'PLAIN:Network Information:AMBR DL=1000.0 Mbps' "$json_out"
grep -q 'PLAIN:Network Information:AMBR UL=500.0 Mbps' "$json_out"
grep -q 'PLAIN:Network Information:USB Speed=super-speed' "$json_out"
grep -q 'PLAIN:Network Information:5G Option=SA + NSA' "$json_out"
grep -q 'PLAIN:Network Information:IMS Registration=Registered' "$json_out"
grep -q 'PLAIN:Network Information:VoLTE=Enabled' "$json_out"
grep -q 'PLAIN:Network Information:VoNR=Enabled' "$json_out"
grep -q 'PLAIN:Network Information:RRC State=Connected' "$json_out"
grep -q 'PLAIN:Network Information:PDN Bearer=IPv4 / IPv6' "$json_out"
grep -q 'PLAIN:Network Information:5G Slice=01 (eMBB)' "$json_out"
grep -q 'PLAIN:Network Information:5QI=9' "$json_out"
grep -q 'PLAIN:Network Information:Active APN=internet' "$json_out"
grep -q 'PLAIN:Network Information:PDP Context=CID 1 (IPV4V6)' "$json_out"
! grep -q 'PLAIN:Network Information:APN=' "$json_out"
grep -q 'PLAIN:Network Information:QoS AMBR=DL 300.0 Mbps / UL 75.0 Mbps' "$json_out"
! grep -q 'PLAIN:Network Information:5QI=5' "$json_out"

# 3e. sim_info: single AT+CNUM + CARDMODE + TDSIMHP
: > "$json_out"
: > "$at_log"
sim_info
[ "$(grep -c '^AT+CNUM$' "$at_log")" -eq 1 ]
grep -q 'PLAIN:SIM Information:SIM Status=ready' "$json_out"
grep -q 'PLAIN:SIM Information:SIM Slot=0' "$json_out"
grep -q 'PLAIN:SIM Information:ISP=TEST CARRIER' "$json_out"
grep -q 'PLAIN:SIM Information:ICCID=89010000000000000001' "$json_out"
grep -q 'PLAIN:SIM Information:SIM Type=USIM' "$json_out"
grep -q 'PLAIN:SIM Information:SIM Hot-Swap=Enabled' "$json_out"

# 3f. cell_info: Duplex Mode, ANTRSSI, NTXPOWER, MCS (255 omitted), CQI/RI, SSB Beam, multi-SCell
: > "$json_out"
nr_duplex_mode="" nr_rxlev="" nr_srxlev=""
cell_info
grep -q 'PLAIN:Cell Information:MCC=001' "$json_out"
grep -q 'PLAIN:Cell Information:Duplex Mode=TDD' "$json_out"
grep -q 'PLAIN:Cell Information:Cell ID=6699' "$json_out"
grep -q 'PLAIN:Cell Information:Physical Cell ID=300' "$json_out"
grep -q 'PLAIN:Cell Information:Band=N78' "$json_out"
grep -q 'PLAIN:Cell Information:Antenna RSSI=-69.2 / -78.6 / -72.8 / -75.8 dBm' "$json_out"
grep -q 'PLAIN:Cell Information:TX Power=-8 dBm' "$json_out"
grep -q 'PLAIN:Cell Information:SSB Beam=ID 3 (-82 dBm)' "$json_out"
grep -q 'PLAIN:Cell Information:MCS=DL 18' "$json_out"
! grep -q 'UL 255' "$json_out"
grep -q 'PLAIN:Cell Information:CQI=13' "$json_out"
grep -q 'PLAIN:Cell Information:RI=2' "$json_out"
[ "$(grep -c '^CA:5G:' "$json_out")" -eq 2 ]
grep -q 'PLAIN:Cell Information:CA SCell=NR ARFCN 632000 PCI 100 RSRP -96 dBm RSRQ -11 dB SINR 12 dB' "$json_out"

# 3g. get_current_band + get_current_band_capabilities
: > "$json_out"
get_current_band
grep -q 'STR:network_mode=NR5G-SA' "$json_out"
grep -q 'CB:pcc:NR:band=78:ch=630000:pci=300:ul=100.0MHz:dl=100.0MHz:scs=30' "$json_out"
grep -q 'CB:scc:NR:band=:ch=632000:pci=100:' "$json_out"
grep -q 'CB:scc:NR:band=:ch=634000:pci=200:' "$json_out"
get_current_band_capabilities
grep -q 'BOOL:supported=1' "$json_out"

# 3h. get_usage_stats (>4 GiB 64-bit hex) + write_usage_stats + clear_usage_stats
: > "$json_out"
: > "$at_log"
get_usage_stats
grep -q 'BOOL:available=1' "$json_out"
grep -q 'INT:total_tx_bytes=6442450944' "$json_out"
grep -q 'INT:total_rx_bytes=8589934592' "$json_out"
write_usage_stats
! grep -q 'DSFLOWSAVE' "$at_log"
: > "$json_out"
clear_usage_stats
grep -q 'BOOL:result=1' "$json_out"

# 3i. get_network_prefer / set_network_prefer
: > "$json_out"
get_network_prefer
grep -q 'STR:5G_SA=1' "$json_out"
grep -q 'STR:5G_NSA=1' "$json_out"
grep -q 'ENDOBJ' "$json_out"
! grep -q 'ENDARR' "$json_out"

: > "$json_out"
set_network_prefer '["5G_NSA"]' && exit 1 || true
grep -q 'BOOL:success=0' "$json_out"
grep -q '5G NSA requires 4G' "$json_out"

: > "$json_out"
: > "$at_log"
set_network_prefer '["4G","5G_SA"]'
grep -q 'STR:code=0803' "$json_out"
grep -q '^AT\^C5GOPTION=1,0,1$' "$at_log"
grep -q '^AT\^SYSCFGEX="0803",2000000680380,1,2,1E200000095,,$' "$at_log"
! grep -q 'AT+CFUN=0' "$at_log"

# 3j. lockband (LTE + NR mode 3, empty unlock)
: > "$json_out"
get_lockband
grep -q 'BAND:41=LTE_B41' "$json_out"
grep -q 'BAND:78=NR_N78' "$json_out"

: > "$json_out"
: > "$at_log"
set_lockband '{"band_class":"LTE","lock_band":["1","3","41"]}'
grep -q 'BOOL:success=1' "$json_out"
grep -q '^AT\^SYSCFGEX="080302",2000000680380,1,2,10000000005,,$' "$at_log"

: > "$at_log"
set_lockband '{"band_class":"LTE","lock_band":""}'
grep -q '^AT\^SYSCFGEX="080302",2000000680380,1,2,7FFFFFFFFFFFFFFF,,$' "$at_log"

: > "$at_log"
set_lockband '{"band_class":"NR","lock_band":["41","78"]}'
grep -q '^AT\^NRFREQLOCK=3,0,2,"41","78"$' "$at_log"

: > "$at_log"
set_lockband '{"band_class":"NR","lock_band":""}'
grep -q '^AT\^NRFREQLOCK=0$' "$at_log"

# explicit lock_band: explicit [] unlocks; missing/null/wrong-type/bad-element/newline fail closed with 0 AT
: > "$json_out"
: > "$at_log"
set_lockband '{"band_class":"LTE","lock_band":[]}'
grep -q 'BOOL:success=1' "$json_out"
grep -q '^AT\^SYSCFGEX="080302",2000000680380,1,2,7FFFFFFFFFFFFFFF,,$' "$at_log"

for hw_bad in \
	'{"band_class":"LTE"}' \
	'{"band_class":"LTE","lock_band":null}' \
	'{"band_class":"LTE","lock_band":123}' \
	'{"band_class":"LTE","lock_band":[1,null]}' \
	'{"band_class":"LTE","lock_band":"\n"}'; do
	: > "$json_out"
	: > "$at_log"
	if set_lockband "$hw_bad"; then
		echo "FAIL: huawei accepted invalid lock_band payload: $hw_bad" >&2
		exit 1
	fi
	[ ! -s "$at_log" ] || { echo "FAIL: huawei sent AT for $hw_bad" >&2; exit 1; }
	grep -q 'BOOL:success=0' "$json_out"
done

# 3k. neighborcell (Branch B-OK: Scan + Lock PCI + Unlock)
: > "$json_out"
: > "$at_log"
set_neighborcell '{"rat":"1","band":"41","arfcn":"504990","scs":"1","pci":"300"}'
grep -q 'BOOL:success=1' "$json_out"
grep -q '^AT\^NRFREQLOCK=2,0,1,"41","504990","1","300"$' "$at_log"

: > "$json_out"
: > "$at_log"
set_neighborcell '{"rat":"0","band":"3","arfcn":"1300","pci":"120"}'
grep -q 'BOOL:success=1' "$json_out"
grep -q '^AT\^LTEFREQLOCK=2,0,1,"3","1300","120"$' "$at_log"

: > "$json_out"
: > "$at_log"
set_neighborcell '{"rat":"0","pci":"","arfcn":""}'
grep -q 'BOOL:success=1' "$json_out"
grep -q '^AT\^NRFREQLOCK=0$' "$at_log"
grep -q '^AT\^LTEFREQLOCK=0$' "$at_log"

# 3l. set_mode mappings + reject unknown
: > "$json_out"
: > "$at_log"
set_mode rndis
grep -q '^AT\^SETMODE=6$' "$at_log"
set_mode mbim
grep -q '^AT\^SETMODE=7$' "$at_log"
set_mode bogus && exit 1 || true
grep -q 'unsupported mode' "$json_out"

# 3m. modem_dial AT^NDISDUP parameter order (pdp_index=2)
eval "$(extract_function ecm_hang "$QM_HOME/modem_dial.sh")"
eval "$(extract_function at_dial "$QM_HOME/modem_dial.sh")"
at_cmd_seen=""
delay=""
apn_auto_mode=""
ppp_auth_command=""
nat_cfg=""
m_debug() { :; }
auto_dial_hang() { return 1; }
config_get() { eval "$1=\${4:-}"; }
MODEM_RUNDIR="$TMP"
modem_config="test_modem"
cmd_dial_command() { at_cmd_seen="$2"; }
pdp_index="2" manufacturer="huawei" platform="hisilicon" apn="internet" username="" password="" auth="" driver="ncm" pdp_type="IPV4V6"
apn_resolve_for_modem() { RESOLVED_APN="internet"; RESOLVED_APN_USER=""; RESOLVED_APN_PASS=""; }
set +e
ecm_hang
set -e
[ "$at_cmd_seen" = "AT^NDISDUP=2,0" ]
platform="unisoc"
set +e
ecm_hang
set -e
[ "$at_cmd_seen" = "ATI" ]
platform="hisilicon"
cmd_cgdcont() { :; }
set +u
at_dial
set -u
[ "$at_command" = "AT^NDISDUP=2,1" ]

# 4. Cleanup static cache
rm -rf /tmp/qmodem_huawei_static_test_modem

# 5. IPV4: prefix in get_cgpaddr_ipv4 (RFC 5737)
eval "$(extract_function get_cgpaddr_ipv4 "$QM_HOME/generic.sh")"
[ "$(get_cgpaddr_ipv4 '+CGPADDR: 5,"IPV4:198.51.100.13"')" = "198.51.100.13" ]

# 6. Signal and band parser regressions: numeric coercion after gsub (ANTRSSI/NTXPOWER/NRSSBID/CQI),
#    SYSCFGEX multi-tuple & All-bands-only GW non-leak, NDISSTATQRY CID-prefixed variants,
#    EARFCN->LTE band beating serving cell band & NR N41 prefix stripping, freqlock quotes.
cmd_antrssi_query() { printf '^ANTRSSI: 0,0,-1050,-1125,-980,-1200\r\nOK\r\n'; }
cmd_ntxpower_query() { printf '^NTXPOWER: 1,5\r\nOK\r\n'; }
cmd_nrssbid_query() { printf '^NRSSBID: 3,-105\r\nOK\r\n'; }
cmd_cerssi_query() { printf '^CERSSI: 0,0,0,0,0,0,0,0,2,5\r\nOK\r\n'; }
: > "$json_out"
_huawei_append_hisi_cell_metrics 1
grep -q 'Antenna RSSI=-105.0 / -112.5 / -98.0 / -120.0 dBm(' "$json_out"
grep -q 'TX Power=5 dBm(' "$json_out"
grep -q 'SSB Beam=ID 3 (-105 dBm)(' "$json_out"
grep -q 'CQI=5(' "$json_out"

cmd_ntxpower_query() { printf '^NTXPOWER: 1,-20\r\nOK\r\n'; }
cmd_cerssi_query() { printf '^CERSSI: 0,0,0,0,0,0,0,0,2,9\r\nOK\r\n'; }
: > "$json_out"
_huawei_append_hisi_cell_metrics 1
grep -q 'TX Power=-20 dBm(' "$json_out"
grep -q 'CQI=9(' "$json_out"

cmd_syscfgex_test() { printf '^SYSCFGEX: ("01","02"),((2000000400380,"GSM/WCDMA")),(0-2),(0-4),((800c5,"LTE BC1/3/7/8/20"),(7fffffffffffffff,"All bands"))\r\nOK\r\n'; }
[ "$(_huawei_parse_syscfgex_supported_lte)" = "1 3 7 8 20" ]
cmd_syscfgex_test() { printf '^SYSCFGEX: ("01","02"),((2000000400380,"GSM/WCDMA")),(0-2),(0-4),((1e200000095,"LTE BC1/BC41"),(7fffffffffffffff,"All bands"))\r\nOK\r\n'; }
[ "$(_huawei_parse_syscfgex_supported_lte)" = "1 3 5 8 34 38 39 40 41" ]
cmd_syscfgex_test() { printf '^SYSCFGEX: ("01","02"),((2000000400380,"GSM/WCDMA")),(0-2),(0-4),((5,"LTE BC1/BC3"),(7fffffffffffffff,"All bands"))\r\nOK\r\n'; }
[ "$(_huawei_parse_syscfgex_supported_lte)" = "1 3" ]
cmd_syscfgex_test() { printf '^SYSCFGEX: ("01","02"),((2000000400380,"GSM/WCDMA")),(0-2),(0-4),((7fffffffffffffff,"All bands"))\r\nOK\r\n'; }
[ "$(_huawei_parse_syscfgex_supported_lte)" = "1 3 5 8 34 38 39 40 41" ]

# NDISSTATQRY multi-format checks
_test_ndis() {
    local ndis_sample="$1" expected="$2"
    cmd_ndisstatqry_query() { printf '%s\r\nOK\r\n' "$ndis_sample"; }
    cmd_sysinfoex_query() { printf '^SYSINFOEX: 2,2,0,1,,11,"NR-5GC",111,"NR-5GC"\r\nOK\r\n'; }
    cmd_hfreqinfo_query() { :; }
    cmd_c5gnssairdp_query() { :; }
    cmd_lendc_query() { :; }
    cmd_dsambr_query() { :; }
    cmd_cqi_query() { :; }
    cmd_cireg_query() { :; }
    cmd_imsswitch_query() { :; }
    cmd_nrimsswitch_query() { :; }
    cmd_rrcstat_query() { :; }
    cmd_usbmode_query() { :; }
    cmd_c5goption_query() { return 1; }
    : > "$json_out"
    pdp_index="1" srv_status_num="2"
    platform="hisilicon"
    network_info >/dev/null 2>&1 || true
    grep -q "PDN Bearer=${expected}(" "$json_out" || { echo "FAIL ndis: $ndis_sample expected=$expected got:"; grep "PDN Bearer" "$json_out" || true; exit 1; }
}
_test_ndis '^NDISSTATQRY: 1,,,"IPV4",1,,,"IPV6"' 'IPv4 / IPv6'
_test_ndis '^NDISSTATQRY: 1,0,,,"IPV4",0,,,"IPV6"' 'Disconnected'
_test_ndis '^NDISSTATQRY: 2,1,,,"IPV4",1,,,"IPV6"' 'IPv4 / IPv6'
_test_ndis '^NDISSTATQRY: 1,0,33,0,"IPV4",1,0,0,"IPV6"' 'IPv6'
_test_ndis '^NDISSTATQRY: 1,1,0,0,"IPV4V6"' 'IPv4 / IPv6'
_test_ndis '^NDISSTATQRY: 1,1,0,0,"IPV4"' 'IPv4'
_test_ndis '^NDISSTATQRY: 1,0,0,"IPV4"' 'IPv4'
_test_ndis '^NDISSTATQRY: 1,0,0,0,"IPV4"' 'Disconnected'

# set_neighborcell: EARFCN->LTE band must beat serving band B3; NR N41 prefix stripping
cmd_hfreqinfo_query() { printf '^HFREQINFO: 0,3,3,1300,10000,10000,19300,10000,10000\r\nOK\r\n'; }
: > "$json_out"
: > "$at_log"
set_neighborcell '{"rat":"0","band":"","arfcn":"40936","pci":"200"}'
grep -q 'BOOL:success=1' "$json_out"
grep -q '^AT\^LTEFREQLOCK=2,0,1,"41","40936","200"$' "$at_log"

: > "$json_out"
: > "$at_log"
set_neighborcell '{"rat":"1","band":"N41","arfcn":"504990","scs":"1","pci":"300"}'
grep -q 'BOOL:success=1' "$json_out"
grep -q '^AT\^NRFREQLOCK=2,0,1,"41","504990","1","300"$' "$at_log"

# Quoted multi-line NRFREQLOCK? parsing + numeric JSON array lock_band
_huawei_parse_freqlock "$(printf '^NRFREQLOCK: 3,0\r\n0,2\r\n"41"\r\n"78"\r\nOK')" 'NRFREQLOCK'
[ "$FREQLOCK_MODE" = "3" ]
[ "$FREQLOCK_PARAMS" = "41,78" ]
: > "$json_out"
: > "$at_log"
set_lockband '{"band_class":"NR","lock_band":[41,78]}'
grep -q '^AT\^NRFREQLOCK=3,0,2,"41","78"$' "$at_log"

# F2: single-line NRFREQLOCK? / LTEFREQLOCK? parsing
_huawei_parse_freqlock '^NRFREQLOCK: 3,0,2,"41","78"' 'NRFREQLOCK'
[ "$FREQLOCK_MODE" = "3" ]
[ "$FREQLOCK_NV" = "0" ]
[ "$FREQLOCK_COUNT" = "2" ]
[ "$FREQLOCK_PARAMS" = "41,78" ]

_huawei_parse_freqlock '^LTEFREQLOCK: 2,0,1,"3","1300","120"' 'LTEFREQLOCK'
[ "$FREQLOCK_MODE" = "2" ]
[ "$FREQLOCK_NV" = "0" ]
[ "$FREQLOCK_COUNT" = "1" ]
[ "$FREQLOCK_PARAMS" = "3,1300,120" ]

# F2: get_scs bounded 3GPP TS 38.211 numerologies (sentinel 255 -> "")
eval "$(extract_function get_scs "$QM_HOME/vendor/huawei.sh")"
[ "$(get_scs 0)" = "15" ]
[ "$(get_scs 1)" = "30" ]
[ "$(get_scs 4)" = "240" ]
[ "$(get_scs 6)" = "960" ]
[ "$(get_scs 255)" = "" ]
[ "$(get_scs 1024)" = "" ]

# F2: _parse_hfreqinfo empty no-service fields must not emit 0.0MHz
LTE_INFO_DL="" NR_INFO_DL=""
_parse_hfreqinfo '^HFREQINFO: 0,7,78,,,,,'
[ "$NR_INFO_DL" = " @ MHz" ]
_parse_hfreqinfo '^HFREQINFO: 0,7,78,630000,3450000,100000,630000,3450000,100000'
[ "$NR_INFO_DL" = "345000 @ 100.0MHz" ]

# F2: get_mode handles blank lines & ^SETMODE: prefix
eval "$(extract_function _huawei_first_value_line "$QM_HOME/vendor/huawei.sh")"
eval "$(extract_function get_mode "$QM_HOME/vendor/huawei.sh")"
platform="hisilicon"
config_section="1_1"
uci() { echo "ncm mbim"; }
cmd_setmode_query() { printf 'AT^SETMODE?\r\n\r\n4\r\nOK\r\n'; }
: > "$json_out"
get_mode
grep -q 'STR:ncm=1' "$json_out"
cmd_setmode_query() { printf '^SETMODE: 7\r\nOK\r\n'; }
: > "$json_out"
get_mode
grep -q 'STR:mbim=1' "$json_out"

# v3 P2 regressions: AT^NRSSBID? (23-field + legacy + sentinel/ARFCN rejection),
#                    AT^MCS=0/1 (5-field codeword extraction), and AT^LENDC? (5-field nr_pscell).
_assert_beam() {
    local sample="$1" expected="$2"
    cmd_antrssi_query() { :; }
    cmd_ntxpower_query() { :; }
    cmd_mcs_query() { :; }
    cmd_cerssi_query() { :; }
    cmd_nrssbid_query() { printf '%s\r\nOK\r\n' "$sample"; }
    : > "$json_out"
    _huawei_append_hisi_cell_metrics 1
    if [ -z "$expected" ]; then
        if grep -q 'SSB Beam=' "$json_out"; then
            echo "FAIL nrssbid expected empty for '$sample', got: $(grep 'SSB Beam=' "$json_out")"
            exit 1
        fi
    else
        grep -q "SSB Beam=${expected}(" "$json_out" || {
            echo "FAIL nrssbid for '$sample': expected='$expected' got:"; grep 'SSB Beam=' "$json_out" || true; exit 1
        }
    fi
}
_assert_beam '^NRSSBID: 504990,0000000000001A2B,858,-85,17,-1,6,-86,0,-85,3,-86,7,-85,4,-86,1,-85,2,-86,5,-86,0' 'ID 0 (-85 dBm)'
_assert_beam '^NRSSBID: 504990,0000000000001A2B,858,-85,17,3,6,-86,3,-84,0,-87,0' 'ID 3 (-84 dBm)'
_assert_beam '^NRSSBID: 504990,0000000000001A2B,858,-85,17,3' 'ID 3 (-85 dBm)'
_assert_beam '^NRSSBID: 504990,0000000000001A2B,858,255,17,3,6,-86' 'ID 3'
_assert_beam '^NRSSBID: 504990,0000000000001A2B,858,-85,17,-1,0,-1,1,255,2,-200,0' ''
_assert_beam '^NRSSBID: 504990,0000000000001A2B,858,-85,17,-1,0,-1,1,-88,0' 'ID 1 (-88 dBm)'
_assert_beam '^NRSSBID: 3,-82' 'ID 3 (-82 dBm)'
_assert_beam '^NRSSBID: 3, -105' 'ID 3 (-105 dBm)'
_assert_beam '^NRSSBID: 3,' 'ID 3'
_assert_beam '^NRSSBID: 504990' ''
_assert_beam '^NRSSBID: 0' ''
_assert_beam '^NRSSBID: 504990,1A2B' ''

_assert_mcs() {
    local m0="$1" m1="$2" expected="$3"
    cmd_antrssi_query() { :; }
    cmd_ntxpower_query() { :; }
    cmd_nrssbid_query() { :; }
    cmd_cerssi_query() { :; }
    cmd_mcs_query() { if [ "$2" = "0" ]; then printf '%s\r\nOK\r\n' "$m0"; else printf '%s\r\nOK\r\n' "$m1"; fi; }
    : > "$json_out"
    _huawei_append_hisi_cell_metrics 1
    if [ -z "$expected" ]; then
        if grep -q 'MCS=' "$json_out"; then
            echo "FAIL mcs expected empty, got: $(grep 'MCS=' "$json_out")"
            exit 1
        fi
    else
        grep -q "MCS=${expected}(" "$json_out" || {
            echo "FAIL mcs: expected='$expected' got:"; grep 'MCS=' "$json_out" || true; exit 1
        }
    fi
}
_assert_mcs '^MCS: 0,1,1,22,255' '^MCS: 1,1,1,11,255' 'DL 22 / UL 11'
_assert_mcs '^MCS: 0,1,1,22,19' '^MCS: 1,1,1,255,255' 'DL 22/19'
_assert_mcs '^MCS: 0,1,1,255,255' '^MCS: 1,1,1,14,255' 'UL 14'
_assert_mcs '^MCS: 18' '^MCS: 255' 'DL 18'
_assert_mcs '^MCS: 0,1,1,99,255' '^MCS: 1,1,1,255,255' ''

_assert_lendc() {
    local sample="$1" expected="$2"
    cmd_ndisstatqry_query() { :; }
    cmd_sysinfoex() { printf '^SYSINFOEX: 2,2,0,1,,6,"LTE",101,"LTE"\r\nOK\r\n'; }
    cmd_sysinfoex_query() { printf '^SYSINFOEX: 2,2,0,1,,6,"LTE",101,"LTE"\r\nOK\r\n'; }
    cmd_hfreqinfo_query() { :; }
    cmd_c5gnssairdp_query() { :; }
    cmd_lendc_query() { printf '%s\r\nOK\r\n' "$sample"; }
    cmd_dsambr_query() { :; }
    cmd_cqi_query() { :; }
    cmd_cireg_query() { :; }
    cmd_imsswitch_query() { :; }
    cmd_nrimsswitch_query() { :; }
    cmd_rrcstat_query() { :; }
    cmd_usbmode_query() { :; }
    cmd_c5goption_query() { return 1; }
    : > "$json_out"
    pdp_index="1" srv_status_num="2" platform="hisilicon"
    network_info >/dev/null 2>&1 || true
    grep -q "EN-DC Status=${expected}(" "$json_out" || {
        echo "FAIL lendc '$sample': expected='$expected' got:"; grep 'EN-DC Status=' "$json_out" || true; exit 1
    }
}
_assert_lendc '^LENDC: 1,0,0,0,0' 'Inactive'
_assert_lendc '^LENDC: 1,1,1,0,0' 'Available'
_assert_lendc '^LENDC: 1,1,1,1,0' 'Inactive'
_assert_lendc '^LENDC: 1,1,1,0,1' 'Connected'

# v3 Wave 1 regressions: 2-line/3-line freqlock, mode 2 vs 3 get_neighborcell,
# NR-ARFCN band disambiguation & ambiguity, FDD 15 kHz SCS, Quectel AMBR unit decoding.
_huawei_parse_freqlock "$(printf '^NRFREQLOCK: 2,0,1\r\n"41", "504990", "1", "300"\r\nOK')" 'NRFREQLOCK'
[ "$FREQLOCK_MODE" = "2" ]
[ "$FREQLOCK_NV" = "0" ]
[ "$FREQLOCK_COUNT" = "1" ]
[ "$FREQLOCK_PARAMS" = "41,504990,1,300" ]

_huawei_parse_freqlock "$(printf '^NRFREQLOCK: 2\r\n0,1,"41","504990","1","300"\r\nOK')" 'NRFREQLOCK'
[ "$FREQLOCK_MODE" = "2" ]
[ "$FREQLOCK_NV" = "0" ]
[ "$FREQLOCK_COUNT" = "1" ]
[ "$FREQLOCK_PARAMS" = "41,504990,1,300" ]

_huawei_parse_freqlock "$(printf '^NRFREQLOCK: 3\r\n0,2\r\n"41", "78"\r\nOK')" 'NRFREQLOCK'
[ "$FREQLOCK_MODE" = "3" ]
[ "$FREQLOCK_PARAMS" = "41,78" ]

# Disjoint UCI bands (1/28/41/78/79) disambiguate TS 38.104 overlaps cleanly
uci() {
    case "$*" in
        *sa_band*) echo "1/28/41/78/79" ;;
        *nsa_band*) echo "1/28/41/78/79" ;;
        *) : ;;
    esac
}
[ "$(_huawei_nrarfcn_to_nr_band 428910)" = "1" ]
[ "$(_huawei_nrarfcn_to_nr_band 152650)" = "28" ]
[ "$(_huawei_nrarfcn_to_nr_band 504990)" = "41" ]
[ "$(_huawei_nrarfcn_to_nr_band 630000)" = "78" ]
[ "$(_huawei_nrarfcn_to_nr_band 723360)" = "79" ]
[ "$(_huawei_nr_default_scs 1)" = "0" ]
[ "$(_huawei_nr_default_scs 28)" = "0" ]
[ "$(_huawei_nr_default_scs 41)" = "1" ]
[ "$(_huawei_nr_default_scs 78)" = "1" ]

# Global modem with overlapping n77/n78 returns empty unless serving ARFCN matches
uci() {
    case "$*" in
        *sa_band*) echo "77/78" ;;
        *nsa_band*) echo "" ;;
        *) : ;;
    esac
}
! _huawei_nrarfcn_to_nr_band 630000
[ "$(_huawei_nrarfcn_to_nr_band 630000 630000 78)" = "78" ]

# get_neighborcell: mode=3 band-lock must NOT report NR cell-locked or bogus NR_Freq/NR_PCI;
# mode=2 cell-lock MUST expose NR_Band/NR_Freq/NR_SCS/NR_PCI.
uci() {
    case "$*" in
        *sa_band*) echo "1/28/41/78/79" ;;
        *nsa_band*) echo "1/28/41/78/79" ;;
        *) : ;;
    esac
}
cmd_ltefreqlock_query() { printf '^LTEFREQLOCK: 0\r\nOK\r\n'; }
cmd_hfreqinfo_query() { printf '^HFREQINFO: 0,7,41,504990,2524950,100000,504990,2524950,100000\r\nOK\r\n'; }
cmd_monnc_query() { printf '^MONNC: NR,428910,313,-91,-10,25\r\nOK\r\n'; }
cmd_nrfreqlock_query() { printf '^NRFREQLOCK: 3,0,2,"41","78"\r\nOK\r\n'; }
: > "$json_out"
platform="hisilicon"
get_neighborcell
grep -q 'STR:NR=unlock' "$json_out"
! grep -q 'NR_Freq=' "$json_out"
grep -q 'STR:band=1' "$json_out"
grep -q 'STR:scs=0' "$json_out"

cmd_nrfreqlock_query() { printf '^NRFREQLOCK: 2,0,1,"41","504990","1","300"\r\nOK\r\n'; }
: > "$json_out"
get_neighborcell
grep -q 'STR:NR=locked' "$json_out"
grep -q 'STR:NR_Band=41' "$json_out"
grep -q 'STR:NR_Freq=504990' "$json_out"
grep -q 'STR:NR_SCS=1' "$json_out"
grep -q 'STR:NR_PCI=300' "$json_out"

# Quectel 3GPP TS 24.501 Session-AMBR decoding
eval "$(extract_function _quectel_format_ambr "$QM_HOME/vendor/quectel.sh")"
[ "$(_quectel_format_ambr 6 1000)" = "1000 Mbps" ]
[ "$(_quectel_format_ambr 6 100)" = "100 Mbps" ]
[ "$(_quectel_format_ambr 3 62500)" = "1000 Mbps" ]
[ "$(_quectel_format_ambr 3 6250)" = "100 Mbps" ]
[ "$(_quectel_format_ambr 1 500)" = "500 Kbps" ]
[ "$(_quectel_format_ambr 11 2)" = "2 Gbps" ]

# Unambiguous NR-ARFCN band inference with empty UCI & FDD n7 default SCS
uci() { :; }
_huawei_uci_nr_bands() { :; }
[ "$(_huawei_nrarfcn_to_nr_band 365000)" = "3" ]
[ "$(_huawei_nrarfcn_to_nr_band 700000)" = "79" ]
[ "$(_huawei_nrarfcn_to_nr_band 152650)" = "28" ]
[ "$(_huawei_nrarfcn_to_nr_band 186000)" = "8" ]
[ "$(_huawei_nr_default_scs 7)" = "0" ]

# OpenLuat set_network_prefer error paths must emit success=0
openluat_at_response_ok() { return 1; }
cmd_openluat_ctec_set() { printf 'ERROR\r\n'; }
qmodem_select_result() { :; }
eval "$(extract_function set_network_prefer "$QM_HOME/vendor/openluat.sh")"
: > "$json_out"
! set_network_prefer '["5G"]'
grep -q 'BOOL:success=0' "$json_out"
grep -q 'STR:status=error' "$json_out"
: > "$json_out"
! set_network_prefer '["4G"]'
grep -q 'BOOL:success=0' "$json_out"
grep -q 'STR:status=error' "$json_out"

# MT5700M-CN cold temps: MT5700M-CN 12-sensor cold, boundary, sub-zero, warm-zero, cold-zero, all-zero CHIPTEMP
eval "$(extract_function _band_list_to_mask "$QM_HOME/vendor/huawei.sh")"
[ "$(_band_list_to_mask "1,1")" = "0000000000000001,0000000000000000" ]
_check_chiptemp() {
	local sample="$1" exp_temp="$2" exp_bd="$3"
	cmd_chiptemp_query() { printf '%s\r\nOK\r\n' "$sample"; }
	: > "$json_out"
	platform="hisilicon"
	_get_temperature
	if [ -z "$exp_temp" ]; then
		[ ! -s "$json_out" ] || { echo "FAIL chiptemp expected empty for '$sample', got: $(cat "$json_out")"; exit 1; }
	else
		grep -q "PLAIN:.*:temperature=${exp_temp} " "$json_out" || { echo "FAIL chiptemp temp for '$sample': expected='$exp_temp' got: $(cat "$json_out")"; exit 1; }
		if [ -n "$exp_bd" ]; then
			grep -q "Thermal Sensors=${exp_bd} " "$json_out" || { echo "FAIL chiptemp bd for '$sample': expected='$exp_bd' got: $(cat "$json_out")"; exit 1; }
		fi
	fi
}
_check_chiptemp '^CHIPTEMP: 98,101,102,103,104,105,106,107,108,109,110,120' '12' 'Modem 10.9 / AP 10.7 / BBP 12.0 / RF 10.2'
_check_chiptemp '^CHIPTEMP: 98,101,102,103,104,105,106,107,108,109,110,131' '13.1' 'Modem 10.9 / AP 10.7 / BBP 13.1 / RF 10.2'
_check_chiptemp '^CHIPTEMP: -50,-40,-30,0,0,0,-20,-10,-5,0,-15,-10' '0' 'Modem 0.0 / AP -1.0 / BBP -1.0 / RF -3.0'
_check_chiptemp '^CHIPTEMP: -50,-40,-30,-25,-20,-15,-20,-10,-5,-8,-15,-10' '-0.5' 'Modem -0.5 / AP -1.0 / BBP -1.0 / RF -3.0'
_check_chiptemp '^CHIPTEMP: 350,410,0,380,0,0,420,430,450,460,515,0' '51.5' 'Modem 46.0 / AP 43.0 / BBP 51.5 / RF 41.0'
_check_chiptemp '^CHIPTEMP: -20,-10,0,0,0,0,-5,0,-15,0,0,0' '0' 'Modem 0.0 / AP 0.0 / BBP 0.0 / RF 0.0'
_check_chiptemp '^CHIPTEMP: 0,0,0,0,0,0,0,0,0,0,0,0' '' ''

# IPv6-only PDP managed_ipv4: managed_ipv4 must stay disabled for IPv6-only PDP sessions even with v4_dns_list set
_managed_ipv4_block="$(sed -n '/^    managed_ipv4=0$/,/^    esac$/p' "$QM_HOME/modem_dial.sh" | sed 's|/usr/bin/quectel-CM-M|/bin/sh|g; s|/usr/libexec/qmodem-host-ipv4-owner|/nonexistent-qmodem-owner|g')"
[ -n "$_managed_ipv4_block" ]
_check_managed_ipv4() {
	local test_pdp="$1" exp_val="$2" test_drv="${3:-qmi}" test_v4dns="${4:-192.0.2.1}"
	local got
	got="$(
		uci() { return 0; }
		modem_config=test0
		driver="$test_drv"
		bridge_enabled=0
		pdp_type="$test_pdp"
		v4_dns_list="$test_v4dns"
		eval "$_managed_ipv4_block"
		printf '%s' "$managed_ipv4"
	)"
	[ "$got" = "$exp_val" ] || { echo "FAIL managed_ipv4 pdp=$test_pdp drv=$test_drv: expected=$exp_val got=$got" >&2; exit 1; }
}
_check_managed_ipv4 "ipv6" "0"
_check_managed_ipv4 "IPV6" "0"
_check_managed_ipv4 "ipv4v6" "1"
_check_managed_ipv4 "IPV4V6" "1"
_check_managed_ipv4 "ip" "1"
_check_managed_ipv4 "IP" "1"
_check_managed_ipv4 "" "1"
_check_managed_ipv4 "ipv6" "0" "mbim"
_check_managed_ipv4 "ipv6" "0" "mhi"
_check_managed_ipv4 "ipv4v6" "0" "ncm"

echo "PASS: DNS split, APN resolver, Huawei/MT5700M-CN completion, masks, lockband, cell lock, stats, AT^NDISDUP, CGPADDR, and MT5700M-CN cold temps/IPv6-only PDP regressions"
