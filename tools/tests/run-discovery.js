// TwinDesk discovery beacons: parsing, de-duplication, staleness.
'use strict';
const { DiscoveryBook, normalizeFingerprint } = require('./Discovery.js');

let failures = 0;
const check = (name, ok, extra) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || extra === undefined ? '' : '  ' + JSON.stringify(extra)));
  if (!ok) failures++;
};

const beacon = (over) => JSON.stringify(Object.assign({
  t: 'beacon', v: 1, id: 'mac-1', name: 'Studio Mac', port: 47800,
  fp: 'AA:BB:CC', os: 'mac', role: 'host'
}, over || {}));

const book = new DiscoveryBook('this-pc');
check('a beacon is accepted', book.accept(beacon(), '192.168.1.20', 1000) === true);
const first = book.list();
check('one host is listed', first.length === 1);
check('the address is the UDP sender', first[0].address === '192.168.1.20');
check('the name comes from the beacon', first[0].name === 'Studio Mac');
check('the port comes from the beacon', first[0].port === 47800);
check('the fingerprint is normalised', first[0].fp === 'aabbcc', first[0].fp);
check('the OS is kept', first[0].os === 'mac');

check('the same beacon again is not a change', book.accept(beacon(), '192.168.1.20', 2000) === false);
check('a renamed host is a change', book.accept(beacon({ name: 'Other Mac' }), '192.168.1.20', 3000) === true);
check('and the list follows', book.list()[0].name === 'Other Mac');
check('a moved host is a change', book.accept(beacon({ name: 'Other Mac' }), '192.168.1.21', 4000) === true);
check('an IPv4-mapped sender is unwrapped', book.accept(beacon({ name: 'Other Mac' }), '::ffff:192.168.1.21', 4100) === false && book.list()[0].address === '192.168.1.21', book.list()[0]);
check('and the address follows', book.list()[0].address === '192.168.1.21');

check('our own id is ignored', book.accept(beacon({ id: 'this-pc' }), '10.0.0.2', 5000) === false);
check('another protocol version is ignored', book.accept(beacon({ v: 2 }), '10.0.0.2', 5000) === false);
check('a probe is not a device', book.accept(JSON.stringify({ t: 'probe', v: 1, id: 'x' }), '10.0.0.2', 5000) === false);
check('broken JSON is ignored', book.accept('{', '10.0.0.2', 5000) === false);
check('a missing id is ignored', book.accept(beacon({ id: '' }), '10.0.0.2', 5000) === false);

check('a beacon without a name gets a default', book.accept(beacon({ id: 'mac-2', name: '' }), '192.168.1.22', 6000) === true);
check('and without a port gets 47800', book.list().find((d) => d.id === 'mac-2').port === 47800);
check('an invite is listed first', book.accept(beacon({ t: 'invite', id: 'mac-3', name: 'Zebra Mac' }), '192.168.1.23', 7000) === true);
check('the invited host sorts ahead of the rest', book.list()[0].id === 'mac-3');
check('the invited flag is set', book.list()[0].invited === true);
check('an ordinary beacon clears nothing', book.accept(beacon({ name: 'Other Mac' }), '192.168.1.21', 7500) === false);

check('nothing is stale after a few seconds', book.prune(9000) === false);
check('everyone is stale after 10 s of silence', book.prune(20000) === true);
check('and the list is empty', book.list().length === 0);
check('pruning an empty list is not a change', book.prune(30000) === false);

book.accept(beacon(), '192.168.1.20', 40000);
const copy = book.list()[0];
copy.name = 'mutated';
check('list() returns copies', book.list()[0].name === 'Studio Mac');
check('fingerprint normalisation drops colons', normalizeFingerprint('AB:cd:EF') === 'abcdef');

console.log(failures === 0 ? '\nall checks passed' : '\n' + failures + ' checks failed');
process.exit(failures === 0 ? 0 : 1);
