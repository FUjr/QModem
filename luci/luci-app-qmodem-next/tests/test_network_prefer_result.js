'use strict';
const fs = require('fs');
const vm = require('vm');
const assert = require('assert');
const path = require('path');
const qmodemSrc = fs.readFileSync(path.join(__dirname, '../htdocs/luci-static/resources/qmodem/qmodem.js'), 'utf8');
const fnStart = qmodemSrc.indexOf('\tisAtResultSuccess: function(resObj, opts) {');
assert(fnStart >= 0);
const fnEnd = qmodemSrc.indexOf('\n\t},\n\n\t// Format pure', fnStart);
assert(fnEnd > fnStart);
const isAtResultSuccess = vm.runInNewContext('({' + qmodemSrc.slice(fnStart, fnEnd) + '\n\t}}).isAtResultSuccess');
const source = fs.readFileSync(path.join(__dirname, '../htdocs/luci-static/resources/view/qmodem/config_advanced.js'), 'utf8');
const marker = 'qmodem.setNetworkPrefer(modem.id, selectedNetworks).then(function(result) {';
const start = source.indexOf(marker);
assert(start >= 0);
const end = source.indexOf('}).catch(function(e)', start);
assert(end > start);
let refreshed = 0;
const context = {
    qmodem: { isAtResultSuccess },
    _: text => text,
    E: () => ({}),
    ui: { addNotification() {} },
    self: { loadNetworkPrefer() { refreshed++; } },
    modem: {}, currentPrefValue: {}, prefSelectionField: {}, submitButton: {}
};
const callback = vm.runInNewContext('(function(result) {' + source.slice(start + marker.length, end) + '})', context);
assert.throws(() => callback({ result: { success: false, status: '+CME ERROR: 3' } }), /CME ERROR/);
assert.strictEqual(refreshed, 0);
assert.throws(() => callback({ result: { status: 'error', set_network_prefer: 'Air724UG supports only 2G, 4G, or automatic 2G+4G selection' } }), /Air724UG/);
assert.strictEqual(refreshed, 0);
callback({ result: { success: true, status: 'OK' } });
assert.strictEqual(refreshed, 1);
// Vendor responses without the new Fibocom flag remain compatible.
callback({ result: { status: 'OK' } });
assert.strictEqual(refreshed, 2);
callback({ result: {} });
assert.strictEqual(refreshed, 3);
console.log('PASS: failed Fibocom preference writes do not show success or refresh; legacy vendors remain compatible');
