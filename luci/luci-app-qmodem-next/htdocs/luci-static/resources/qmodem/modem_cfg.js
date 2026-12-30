'use strict';
'require baseclass';

return baseclass.extend({
	manufacturers: {
		gosuncn: 'GosunCN',
		foxconn: 'Foxconn',
		quectel: 'Quectel',
		simcom: 'Simcom',
		sierra: 'Sierra Wireless',
		fibocom: 'Fibocom',
		meig: 'Meig',
		huawei: 'Huawei',
		neoway: 'Neoway',
		telit: 'Telit',
		thales: 'Thales',
		openluat: 'OpenLuat',
		nk: "Tom's Love"
	},
	platforms: {
		lte: 'LTE',
		lte12: 'LTE12',
		qualcomm: 'Qualcomm',
		mediatek: 'MediaTek',
		hisilicon: 'HiSilicon',
		unisoc: 'Unisoc',
		asrmicro: 'ASR Micro',
		intel: 'Intel'
	},
	modes: {
		ecm: 'ECM',
		mbim: 'MBIM',
		qmi: 'QMI',
		ncm: 'NCM',
		rndis: 'RNDIS',
		eth: 'ETH',
		ppp: 'PPP'
	},
	disabled_features: {
		DialMode: function() { return _('Dial Mode'); },
		RatPrefer: function() { return _('Rat Prefer'); },
		IMEI: function() { return _('Set IMEI'); },
		NeighborCell: function() { return _('Neighbor Cell'); },
		LockBand: function() { return _('Lock Band'); },
		RebootModem: function() { return _('Reboot Modem'); },
		AtDebug: function() { return _('AT Debug'); },
		'5GLAN': function() { return _('5G LAN'); }
	}
});
