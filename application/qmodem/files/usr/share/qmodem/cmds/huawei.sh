#!/bin/sh
# Huawei AT command wrappers.
# Vendor scripts must send AT commands only through these cmd_* interfaces.
# Convention: $1 is the AT port, remaining args are command parameters.

#query IMEI
cmd_cgsn()
{
    at "$1" "AT+CGSN"
}

#set IMEI
#$2: imei
cmd_phynum_set_imei()
{
    at "$1" "at^phynum=IMEI,$2"
}

#query network mode
cmd_setmode_query()
{
    at "$1" "AT^SETMODE?"
}

#set network mode
#$2: mode number
cmd_setmode_set()
{
    at "$1" "AT^SETMODE=$2"
}

#query network preference config
cmd_syscfgex_query()
{
    at "$1" "AT^SYSCFGEX?"
}

#set network preference config
#$2: rat preference code
cmd_syscfgex_set()
{
    at "$1" "AT^SYSCFGEX=\"$2\",40000000,1,2,40000000,,"
}

#query SIM status
cmd_cpin_query()
{
    at "$1" "AT+CPIN?"
}

#query subscriber number
cmd_cnum()
{
    at "$1" "AT+CNUM"
}

#query IMSI
cmd_cimi()
{
    at "$1" "AT+CIMI"
}

#query model name
cmd_cgmm()
{
    at "$1" "AT+CGMM"
}

#query manufacturer
cmd_cgmi()
{
    at "$1" "AT+CGMI"
}

#query product info (revision etc.)
cmd_ati()
{
    at "$1" "ATI"
}

#query serving cell monitor
cmd_monsc()
{
    at "$1" "AT^MONSC"
}

#query cell RSSI
cmd_cserssi_query()
{
    at "$1" "AT^CSERSSI?"
}

#query frequency info
cmd_hfreqinfo_query()
{
    at "$1" "AT^HFREQINFO?"
}

#query current band config
cmd_band_query()
{
    at "$1" "AT!BAND?"
}

#query supported band templates
cmd_band_list_query()
{
    at "$1" "AT!BAND=?"
}

#set a custom band template
#$2: band class  $3: band list mask
cmd_band_set_custom()
{
    at "$1" "AT!BAND=0F,1,\"Custom\",$2,$3"
}

#reset band template
#$2: template index (0F on success, 00 on failure)
cmd_band_reset()
{
    at "$1" "AT!BAND=$2"
}

#query chip temperature
cmd_chiptemp_query()
{
    at "$1" "AT^CHIPTEMP?"
}

#switch SIM slot (unisoc)
#$2: sim slot
cmd_simswitch_set()
{
    at "$1" "AT^SIMSWITCH=$2"
}

#switch SIM slot (hisilicon)
#$2: first arg  $3: second arg
cmd_scichg()
{
    at "$1" "AT^SCICHG=$2,$3"
}

#query IPv4 DHCP parameters and operator DNS (HiSilicon/TDTECH)
cmd_dhcp_query()
{
    at "$1" 'AT^DHCP?'
}

#query IPv6 DHCP parameters and operator DNS (HiSilicon/TDTECH)
cmd_dhcpv6_query()
{
    at "$1" 'AT^DHCPV6?'
}

#query ICCID (HiSilicon/TDTECH)
cmd_iccid_huawei()
{
    at "$1" 'AT^ICCID?'
}

#query extended system/RAT info (HiSilicon/TDTECH)
cmd_sysinfoex()
{
    at "$1" 'AT^SYSINFOEX'
}

#query operator name without mutating COPS format
cmd_cops_query()
{
    at "$1" 'AT+COPS?'
}

#query active SIM slot (HiSilicon/TDTECH)
cmd_scichg_query()
{
    at "$1" 'AT^SCICHG?'
}

#query USB link speed (HiSilicon/TDTECH)
cmd_usbmode_query()
{
    at "$1" 'AT^USBMODE?'
}

#query IMS registration status (3GPP TS 27.007)
cmd_cireg_query()
{
    at "$1" 'AT+CIREG?'
}

#query VoLTE/IMS switch state (HiSilicon/TDTECH)
cmd_imsswitch_query()
{
    at "$1" 'AT^IMSSWITCH?'
}

#query VoNR switch state (HiSilicon/TDTECH)
cmd_nrimsswitch_query()
{
    at "$1" 'AT^NRIMSSWITCH?'
}

#query RRC connection state (HiSilicon/TDTECH)
cmd_rrcstat_query()
{
    at "$1" 'AT^RRCSTAT?'
}

#query 5G QoS parameters (3GPP TS 27.007, no '?' suffix on MT5700M-CN)
cmd_c5gqosrdp_query()
{
    at "$1" 'AT+C5GQOSRDP'
}

#query CA secondary serving cell (HiSilicon/TDTECH)
cmd_monssc_query()
{
    at "$1" 'AT^MONSSC'
}

#query neighbor cells read-only (HiSilicon/TDTECH)
cmd_monnc_query()
{
    at "$1" 'AT^MONNC'
}

#query NR frequency lock status (HiSilicon/TDTECH)
cmd_nrfreqlock_query()
{
    at "$1" 'AT^NRFREQLOCK?'
}

#query LTE frequency lock status (HiSilicon/TDTECH)
cmd_ltefreqlock_query()
{
    at "$1" 'AT^LTEFREQLOCK?'
}

#test supported SYSCFGEX modes and LTE band mask (HiSilicon/TDTECH)
cmd_syscfgex_test()
{
    at "$1" 'AT^SYSCFGEX=?'
}

#set full SYSCFGEX preserving unchanged fields (HiSilicon/TDTECH)
#$2: acqorder  $3: gwband  $4: roam  $5: srvdomain  $6: lteband
cmd_syscfgex_set_full()
{
    at "$1" "AT^SYSCFGEX=\"$2\",$3,$4,$5,$6,,"
}

#query 5G SA/NSA option (HiSilicon/TDTECH)
cmd_c5goption_query()
{
    at "$1" 'AT^C5GOPTION?'
}

#set 5G SA/NSA option (HiSilicon/TDTECH)
#$2: sa  $3: nsa  $4: sa_prefer/nr_mode
cmd_c5goption_set()
{
    at "$1" "AT^C5GOPTION=$2,$3,$4"
}

#set NR frequency/band/cell lock (HiSilicon/TDTECH)
#$2: exact AT^NRFREQLOCK arguments (e.g. 0, 3,0,1,"41", 2,0,1,"41","504990","1","858")
cmd_nrfreqlock_set()
{
    at "$1" "AT^NRFREQLOCK=$2"
}

#set LTE frequency/band/cell lock (HiSilicon/TDTECH)
#$2: exact AT^LTEFREQLOCK arguments (e.g. 0, 3,0,1,"3", 2,0,1,"3","1300","300")
cmd_ltefreqlock_set()
{
    at "$1" "AT^LTEFREQLOCK=$2"
}

#query per-antenna RSSI (HiSilicon/TDTECH)
cmd_antrssi_query()
{
    at "$1" 'AT^ANTRSSI?'
}

#query NR TX power (HiSilicon/TDTECH)
cmd_ntxpower_query()
{
    at "$1" 'AT^NTXPOWER?'
}

#query DL/UL MCS (HiSilicon/TDTECH)
#$2: 0=DL, 1=UL
cmd_mcs_query()
{
    at "$1" "AT^MCS=$2"
}

#query CQI/RI extended RSSI (HiSilicon/TDTECH)
cmd_cerssi_query()
{
    at "$1" 'AT^CERSSI?'
}

#query primary NR SSB beam ID (HiSilicon/TDTECH)
cmd_nrssbid_query()
{
    at "$1" 'AT^NRSSBID?'
}

#query EN-DC status (HiSilicon/TDTECH)
cmd_lendc_query()
{
    at "$1" 'AT^LENDC?'
}

#query allowed 5G S-NSSAI slices (3GPP TS 27.007)
#$2: type (3=allowed NSSAI)
cmd_c5gnssairdp_query()
{
    at "$1" "AT+C5GNSSAIRDP=$2"
}

#query NDIS PDN bearer status (HiSilicon/TDTECH)
cmd_ndisstatqry_query()
{
    at "$1" 'AT^NDISSTATQRY?'
}

#query PDP AMBR (HiSilicon/TDTECH)
#$2: cid
cmd_dsambr_query()
{
    at "$1" "AT^DSAMBR=$2"
}

#query cumulative traffic flow counters (HiSilicon/TDTECH)
cmd_dsflowqry()
{
    at "$1" 'AT^DSFLOWQRY'
}

#clear traffic flow counters (HiSilicon/TDTECH)
cmd_dsflowclr()
{
    at "$1" 'AT^DSFLOWCLR'
}

#query thermal auto-throttling status (HiSilicon/TDTECH)
cmd_thermldautostatus_query()
{
    at "$1" 'AT^THERMLDAUTOSTATUS?'
}

#query hardware version (HiSilicon/TDTECH)
cmd_mbbhwversion_query()
{
    at "$1" 'AT^MBBHWVERSION?'
}

#query SIM card mode (HiSilicon/TDTECH)
cmd_cardmode_query()
{
    at "$1" 'AT^CARDMODE'
}

#query SIM hot-plug status (HiSilicon/TDTECH)
cmd_tdsimhp_query()
{
    at "$1" 'AT^TDSIMHP?'
}

#set phone functionality level (3GPP TS 27.007)
#$2: fun
cmd_cfun_set()
{
    at "$1" "AT+CFUN=$2"
}
