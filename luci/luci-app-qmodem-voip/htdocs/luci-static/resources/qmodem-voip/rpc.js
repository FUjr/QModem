'use strict';
'require baseclass';
'require rpc';
'require qmodem-voip.contract as contract';

const calls = {};
let selectedModem = null;

Object.keys(contract.METHODS).forEach((name) => {
	const paramNames = contract.PARAMS[name];
	const invoke = rpc.declare({
		object: contract.OBJECT,
		method: contract.METHODS[name],
		params: paramNames.concat([ 'modem_id' ]),
		expect: {}
	});
	calls[name] = (...args) => {
		const positional = paramNames.map((_, index) => args[index]);
		return invoke(...positional, selectedModem || undefined);
	};
});

const invokeReprobeAudio = rpc.declare({
	object: 'qmodem_voip',
	method: 'reprobe_audio',
	params: [ 'modem_id' ],
	expect: {}
});

calls.reprobeAudio = () => invokeReprobeAudio(selectedModem || undefined);

const api = Object.freeze(Object.assign({}, calls, {
	eventTopic: contract.EVENT_TOPIC,
	selectModem: (id) => { selectedModem = id; }
}));

if (typeof module !== 'undefined' && module.exports && typeof baseclass === 'undefined')
	module.exports = api;
else
	return baseclass.extend(api);
