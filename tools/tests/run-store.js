// Checks the saved-computer list: legacy migration, multiple hosts, switching the active host,
// forgetting one host without disturbing the others, and damaged storage.
'use strict';
const { preferences } = require('@kit.ArkData');
const { Store } = require('./Store.js');

let failures = 0;
const check = (name, ok, extra) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || extra === undefined ? '' : '  ' + JSON.stringify(extra)));
  if (!ok) failures++;
};
const flat = (id, name, address, token, port) => {
  preferences.__store.set('hostId', id);
  preferences.__store.set('hostName', name);
  preferences.__store.set('hostAddress', address);
  preferences.__store.set('hostPort', port || 47800);
  preferences.__store.set('hostFp', 'a1'.repeat(32));
  preferences.__store.set('hostToken', token);
};
const host = (id, name, address, token) => ({
  id, name, address, port: 47800, fp: 'a1'.repeat(32), token
});

preferences.__store.clear();
Store.init({});

const studio = host('studio1', 'Studio Mac', '10.0.0.9', 'aa'.repeat(32));
const office = host('office2', 'Office PC', '10.0.0.20', 'bb'.repeat(32));

// Older versions kept only the flat keys; the first read folds that host into the list.
preferences.__store.set('hostId', studio.id);
preferences.__store.set('hostName', studio.name);
preferences.__store.set('hostAddress', studio.address);
preferences.__store.set('hostPort', studio.port);
preferences.__store.set('hostFp', studio.fp);
preferences.__store.set('hostToken', studio.token);
const legacy = Store.hosts();
check('the old flat host migrates into the list', legacy.length === 1 && legacy[0].id === studio.id && legacy[0].name === 'Studio Mac', legacy);
check('the migrated list is written back', JSON.parse(preferences.__store.get('hosts'))[0].id === studio.id);

// Saving a new host keeps the old one and makes the new one active.
Store.saveHost(office);
const both = Store.hosts();
check('two hosts are kept', both.length === 2, both);
check('the newest host is first', both[0].id === office.id && both[1].id === studio.id);
check('the new host becomes active', Store.host() !== null && Store.host().id === office.id &&
  preferences.__store.get('hostToken') === office.token);

// Re-saving an existing host updates it in place instead of duplicating it.
Store.saveHost(host(office.id, 'Office Desktop', office.address, office.token));
const updated = Store.hosts();
check('saving an existing host does not duplicate it', updated.length === 2 && updated[0].id === office.id, updated);
check('its changed fields are stored', updated[0].name === 'Office Desktop' && preferences.__store.get('hostName') === 'Office Desktop');

// Switching back to a saved host updates the active flat keys.
const picked = Store.activateHost(studio.id);
check('a saved host can be activated', picked !== null && picked.id === studio.id);
check('activation updates the active keys', preferences.__store.get('hostId') === studio.id &&
  preferences.__store.get('hostName') === 'Studio Mac' && Store.host().id === studio.id);
check('activation keeps the other hosts', Store.hosts().length === 2);

// Forgetting a host other than the active one leaves the active session data alone.
Store.forgetHost(office.id);
const afterOther = Store.hosts();
check('forgetting an inactive host removes only it', afterOther.length === 1 && afterOther[0].id === studio.id, afterOther);
check('the active host is untouched', Store.host() !== null && Store.host().id === studio.id &&
  preferences.__store.get('hostToken') === studio.token);

// Forgetting the active host clears the active keys but leaves the other saved hosts.
Store.saveHost(office);
Store.forgetHost();
check('forgetting the active host clears hostToken', preferences.__store.get('hostToken') === undefined);
check('Store.host() is empty afterwards', Store.host() === null);
const left = Store.hosts();
check('the other saved host is still there', left.length === 1 && left[0].id === studio.id, left);
const revived = Store.activateHost(studio.id);
check('the remaining saved host can be made active', revived !== null && Store.host() !== null &&
  Store.host().name === 'Studio Mac' && Store.host().token === studio.token);

// A damaged list falls back to empty (with the active host recovered from the flat keys).
preferences.__store.set('hosts', '{not json');
const recovered = Store.hosts();
check('damaged list data still recovers the active host', recovered.length === 1 && recovered[0].id === studio.id, recovered);

// Reset everything, then verify bad entries are ignored.
preferences.__store.clear();
preferences.__store.set('hosts', JSON.stringify([
  { id: '', address: '10.0.0.1', token: 'cc' },
  { id: 'ok1', name: '', address: '10.0.0.2', port: -3, fp: 5, token: 'dd' },
  null
]));
const cleaned = Store.hosts();
check('invalid entries are dropped', cleaned.length === 1 && cleaned[0].id === 'ok1', cleaned);
check('missing name and port get defaults', cleaned[0].name === 'Other computer' && cleaned[0].port === 47800);

console.log(failures === 0 ? '\nall checks passed' : `\n${failures} FAILED`);
process.exit(failures === 0 ? 0 : 1);
