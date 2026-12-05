// Clipboard text: policy, incoming copies, the automatic watcher, echo prevention, the history.
'use strict';
const { ClipboardSync, CLIP_MAX_BYTES } = require('./Clipboard.js');
const { __clip, __emitUpdate, __watching } = require('@kit.BasicServicesKit');

let failures = 0;
const check = (name, ok, extra) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || extra === undefined ? '' : '  ' + JSON.stringify(extra)));
  if (!ok) failures++;
};
const settle = () => new Promise((resolve) => setImmediate(resolve));
const clipMessages = (sent) => sent.filter((m) => m.t === 'clip');

(async () => {
  const sent = [];
  const events = [];
  const clip = new ClipboardSync((m) => sent.push(m));
  clip.onEvent = (kind, detail) => events.push([kind, detail]);

  clip.onWelcome();
  check('welcome sends a policy', sent[sent.length - 1].t === 'clip.policy');
  check('and it is off by default', sent[sent.length - 1].accept === false);
  check('text only, no queue', sent[sent.length - 1].images === false && sent[sent.length - 1].queue === false);

  check('a clip message is ours', clip.handle({ t: 'clip', text: 'from the Mac' }) === true);
  await settle();
  check('while disabled, an incoming copy is not applied', __clip.text === '', __clip.text);

  clip.setEnabled(true);
  check('enabling sends an accepting policy', sent[sent.length - 1].accept === true);
  await settle();
  check('the watcher is armed', __watching() === 1, __watching());
  check('and arming is reported', events.some((e) => e[0] === 'armed'), events);

  clip.handle({ t: 'clip', text: 'from the Mac' });
  await settle();
  check('an incoming copy is written to the pasteboard', __clip.text === 'from the Mac', __clip.text);
  check('and the UI is told', events.some((e) => e[0] === 'received' && e[1] === '12'), events);

  const beforeEcho = clipMessages(sent).length;
  __emitUpdate();
  await settle();
  check('the applied copy is not echoed back', clipMessages(sent).length === beforeEcho, clipMessages(sent));

  __clip.text = 'from this PC';
  __emitUpdate();
  await settle();
  check('a local copy is sent automatically', clipMessages(sent).some((m) => m.text === 'from this PC'), clipMessages(sent));
  check('and the UI is told about the send', events.some((e) => e[0] === 'sent'), events);

  clip.handle({ t: 'clip', text: 'from the Mac 2' });
  await settle();
  check('a different copy is applied again', __clip.text === 'from the Mac 2', __clip.text);
  clip.handle({ t: 'clip', text: 'from this PC' });
  await settle();
  check('our own copy coming back is not applied', __clip.text === 'from the Mac 2', __clip.text);

  const beforeRequest = sent.length;
  check('a clip.request is ours but sends nothing', clip.handle({ t: 'clip.request' }) === true);
  check('no message went out for it', sent.length === beforeRequest);
  check('pulling asks the Mac for its clipboard', clip.requestFromPeer() === true);
  check('the request is on the wire', sent[sent.length - 1].t === 'clip.request');

  clip.handle({ t: 'clip.policy', accept: false });
  check('the peer can refuse our copies', clip.peerAccepts === false);
  check('and the UI is told the Mac is off', events.some((e) => e[0] === 'policy' && e[1] === 'off'), events);
  __clip.text = 'while refused';
  __emitUpdate();
  await settle();
  check('nothing is sent while the Mac refuses', !clipMessages(sent).some((m) => m.text === 'while refused'), clipMessages(sent));
  clip.handle({ t: 'clip.policy', accept: true });

  const tooBig = 'x'.repeat(CLIP_MAX_BYTES + 1);
  __clip.text = tooBig;
  __emitUpdate();
  await settle();
  check('an over-limit local copy is not sent', !clipMessages(sent).some((m) => m.text === tooBig));
  __clip.text = 'small again';
  clip.handle({ t: 'clip', text: tooBig });
  await settle();
  check('an over-limit incoming copy is not applied', __clip.text === 'small again', __clip.text.length);

  __clip.denyRead = true;
  __clip.text = 'unreadable';
  __emitUpdate();
  await settle();
  check('a refused read stops the watcher', __watching() === 0, __watching());
  check('and the page is told to go manual', events.some((e) => e[0] === 'manual'), events);
  __clip.denyRead = false;
  check('arming again works', (await clip.arm()) === true);
  check('the watcher is back', __watching() === 1, __watching());

  clip.handle({ t: 'clip.image', png: 'ignored' });
  clip.handle({ t: 'clip.image.part', data: 'ignored' });
  check('pictures are ignored but owned', clip.handle({ t: 'clip.image' }) === true);
  check('unrelated messages are not ours', clip.handle({ t: 'k.mm' }) === false);

  clip.setEnabled(false);
  check('turning it off sends a refusing policy', sent[sent.length - 1].accept === false);
  check('and stops the watcher', __watching() === 0, __watching());
  __clip.text = 'after off';
  __emitUpdate();
  await settle();
  check('no local copy is sent while off', !clipMessages(sent).some((m) => m.text === 'after off'), clipMessages(sent));

  clip.setEnabled(true);
  await settle();
  clip.onClosed();
  __clip.text = 'while disconnected';
  __emitUpdate();
  await settle();
  check('nothing is sent while the session is closed',
    !clipMessages(sent).some((m) => m.text === 'while disconnected'), clipMessages(sent));
  clip.onWelcome();
  await settle();
  check('welcome re-arms the watcher', __watching() === 1, __watching());

  const rec = clip.records.find((r) => r.text === 'from this PC');
  check('the send is kept in the history', !!rec && rec.dir === 'out', clip.records);
  clip.setPinned(rec, true);
  check('pinning floats the record', clip.records[0].pinned === true, clip.records.map((r) => r.text));
  clip.clearRecords();
  check('a pinned record survives the clear', clip.records.some((r) => r.pinned), clip.records.map((r) => r.text));
  const beforeHistoryCopy = clipMessages(sent).length;
  check('a record can be copied back', clip.copyRecord(rec.text) === true);
  await settle();
  check('the history text is on the pasteboard', __clip.text === rec.text, __clip.text);
  __emitUpdate();
  await settle();
  check('and it is not echoed to the Mac', clipMessages(sent).length === beforeHistoryCopy, clipMessages(sent));
  clip.deleteRecord(rec);
  check('a record can be deleted', !clip.records.some((r) => r.text === rec.text), clip.records.map((r) => r.text));

  console.log(failures === 0 ? '\nall checks passed' : '\n' + failures + ' checks failed');
  process.exit(failures === 0 ? 0 : 1);
})();
