// File transfers: the outgoing stream, incoming assembly, destinations, history and cleanup.
//
// The file kit is an in-memory disk (stubs/runtime/@kit.CoreFileKit), so these checks run the
// real open/read/write/stat/copy path FileTransfer uses, not a mock of it.
'use strict';
const crypto = require('crypto');
const { FileTransfer } = require('./Files.js');
const { Store } = require('./Store.js');
const { fileIo: fs, __fs } = require('@kit.CoreFileKit');
const prefsStore = require('@kit.ArkData').preferences.__store;

let failures = 0;
const check = (name, ok, extra) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || extra === undefined ? '' : '  ' + JSON.stringify(extra)));
  if (!ok) failures++;
};
const settle = () => new Promise((resolve) => setImmediate(resolve));
/** Waits for an asynchronous step (the end-of-file hash and placement) to finish. */
const waitFor = async (pred, ms = 3000) => {
  const until = Date.now() + ms;
  while (Date.now() < until) {
    if (pred()) {
      return true;
    }
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
  return pred();
};
const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
const b64 = (buf) => Buffer.from(buf).toString('base64');
const bytes = (length, seed) =>
  Buffer.from(Array.from({ length }, (_, i) => (i * seed + 7) % 256));

(async () => {
  __fs.reset();
  fs.mkdirSync('/cache', true);
  prefsStore.clear();
  // The page hands the ability context to Store before any transfer starts.
  Store.init({ filesDir: '/files', cacheDir: '/cache' });

  const sent = [];
  const events = [];
  const ft = new FileTransfer((m) => sent.push(m), () => 0);
  ft.onEvent = (kind, name, size, detail) => events.push([kind, name, size, detail]);

  const find = (t, id) => sent.filter((m) => m.t === t && (id === undefined || m.id === id));
  const lastOffer = () => sent.filter((m) => m.t === 'file.offer').pop();
  const chunksFor = (id) => find('file.chunk', id).sort((a, b) => a.seq - b.seq);
  const reassemble = (id) => Buffer.concat(chunksFor(id).map((m) => Buffer.from(m.data, 'base64')));
  const historyFor = (name, dir) => ft.history.find((r) => r.name === name && (dir === undefined || r.dir === dir));

  // ---- Sending: offer, accept, chunks, checksum, confirmation -------------------------------
  const contentA = bytes(150000, 31);
  __fs.write('/pick/a.txt', contentA);
  await ft.sendUris(['file:///pick/a.txt']);
  const offerA = lastOffer();
  check('the offer names the file and its size',
    offerA.t === 'file.offer' && offerA.name === 'a.txt' && offerA.size === contentA.length, offerA);
  check('the offer is a one-file batch', offerA.index === 1 && offerA.count === 1);
  check('nothing streams before the Mac accepts', chunksFor(offerA.id).length === 0);

  ft.handle({ t: 'file.accept', id: offerA.id });
  const endedA = await waitFor(() => find('file.end', offerA.id).length > 0);
  check('accepting starts the stream and ends it with a checksum', endedA);
  check('every chunk is at most 64 KiB',
    chunksFor(offerA.id).every((m) => Buffer.from(m.data, 'base64').length <= 64 * 1024));
  check('the chunks reassemble to the file', Buffer.compare(reassemble(offerA.id), contentA) === 0);
  const endA = find('file.end', offerA.id).pop();
  check('the end carries the right SHA-256', endA.sha256 === sha256(contentA));
  check('the job waits for the Mac to confirm', ft.jobs.find((j) => j.id === offerA.id).state === 'ending');
  check('the byte counter follows the stream', ft.sessionSent === contentA.length, ft.sessionSent);

  const chunkCountA = chunksFor(offerA.id).length;
  ft.handle({ t: 'file.accept', id: offerA.id });
  await settle();
  check('a repeated accept does not stream twice', chunksFor(offerA.id).length === chunkCountA);

  ft.handle({ t: 'file.done', id: offerA.id, ok: true, path: '/Users/me/Desktop/a.txt' });
  check('a confirmed send leaves the live list', !ft.jobs.some((j) => j.id === offerA.id));
  const recA = historyFor('a.txt', 'out');
  check('and becomes a history row', !!recA && recA.state === 'done', recA);
  check('showing where the Mac saved it', !!recA && recA.note === '/Users/me/Desktop/a.txt');
  check('the page is told the send finished', events.some((e) => e[0] === 'sent' && e[1] === 'a.txt'));

  // ---- Sending: refusal, cancellation, unreadable file --------------------------------------
  __fs.write('/pick/b.txt', 'hello');
  await ft.sendUris(['file:///pick/b.txt']);
  const idB = lastOffer().id;
  ft.handle({ t: 'file.refuse', id: idB, why: 'declined' });
  check('a refused send is retired', !ft.jobs.some((j) => j.id === idB));
  check('and recorded as refused', (historyFor('b.txt', 'out') || {}).state === 'refused');
  check('no chunks went out for it', chunksFor(idB).length === 0);

  __fs.write('/pick/c.txt', 'still here');
  await ft.sendUris(['file:///pick/c.txt']);
  const idC = lastOffer().id;
  ft.cancelJob(idC);
  check('cancelling a send tells the Mac', find('file.cancel', idC).length === 1);
  check('the job is recorded as cancelled', (historyFor('c.txt', 'out') || {}).state === 'cancelled');
  check('and leaves the live list', !ft.jobs.some((j) => j.id === idC));

  await ft.sendUris(['file:///pick/missing.txt']);
  check('a missing file becomes an error row', (historyFor('missing.txt', 'out') || {}).state === 'error');
  check('and is never offered', !sent.some((m) => m.t === 'file.offer' && m.name === 'missing.txt'));

  // ---- Receiving: default Downloads/TwinDesk ------------------------------------------------
  const contentIn = bytes(130000, 7);
  const idIn = 'in-1';
  ft.handle({ t: 'file.offer', id: idIn, name: 'pic.png', size: contentIn.length });
  check('an offer is accepted by default', find('file.accept', idIn).length === 1);
  const jobIn = ft.jobs.find((j) => j.id === idIn);
  check('an incoming job joins the live list', !!jobIn && jobIn.dir === 'in' && jobIn.size === contentIn.length);
  ft.handle({ t: 'file.chunk', id: idIn, data: b64(contentIn.subarray(0, 65536)) });
  check('a partial is on disk while it streams', (__fs.read('/downloads/TwinDesk/pic.png') || Buffer.alloc(0)).length === 65536);
  ft.handle({ t: 'file.chunk', id: idIn, data: b64(contentIn.subarray(65536)) });
  ft.handle({ t: 'file.end', id: idIn, sha256: sha256(contentIn) });
  await waitFor(() => find('file.done', idIn).length > 0);
  const doneIn = find('file.done', idIn).pop();
  check('a verified file is confirmed to the Mac', !!doneIn && doneIn.ok === true);
  const landed = __fs.read('/downloads/TwinDesk/pic.png');
  check('the bytes landed in Downloads/TwinDesk', !!landed && Buffer.compare(landed, contentIn) === 0);
  check('the live row is retired', !ft.jobs.some((j) => j.id === idIn));
  const recIn = historyFor('pic.png', 'in');
  check('the file is in the history', !!recIn && recIn.size === contentIn.length);
  check('with the path it landed at', !!recIn && recIn.path === '/downloads/TwinDesk/pic.png');
  check('the page is told it arrived', events.some((e) => e[0] === 'received' && e[1] === 'pic.png'));
  check('received bytes count toward the session', ft.sessionGot === contentIn.length, ft.sessionGot);

  // ---- Receiving: a hostile name, a collision, a bad checksum -------------------------------
  ft.handle({ t: 'file.offer', id: 'in-2', name: '../evil.txt', size: 3 });
  ft.handle({ t: 'file.chunk', id: 'in-2', data: b64(Buffer.from('abc')) });
  ft.handle({ t: 'file.end', id: 'in-2', sha256: sha256(Buffer.from('abc')) });
  await waitFor(() => find('file.done', 'in-2').length > 0);
  check('a traversal name is flattened', ft.received.some((r) => r.name === '.._evil.txt'));
  check('nothing escaped the receive folder', !__fs.exists('/downloads/evil.txt') && !__fs.exists('/evil.txt'));

  __fs.write('/downloads/TwinDesk/dup.txt', 'old');
  ft.handle({ t: 'file.offer', id: 'in-3', name: 'dup.txt', size: 3 });
  ft.handle({ t: 'file.chunk', id: 'in-3', data: b64(Buffer.from('new')) });
  ft.handle({ t: 'file.end', id: 'in-3', sha256: sha256(Buffer.from('new')) });
  await waitFor(() => find('file.done', 'in-3').length > 0);
  const recDup = ft.received.find((r) => r.name === 'dup.txt' && r.path !== '/downloads/TwinDesk/dup.txt');
  check('a name collision gets a timestamped name', !!recDup && recDup.path.endsWith('-dup.txt'), recDup);
  check('the earlier file is untouched', (__fs.read('/downloads/TwinDesk/dup.txt') || '').toString() === 'old');

  ft.handle({ t: 'file.offer', id: 'in-4', name: 'bad.bin', size: 3 });
  ft.handle({ t: 'file.chunk', id: 'in-4', data: b64(Buffer.from('abc')) });
  ft.handle({ t: 'file.end', id: 'in-4', sha256: sha256(Buffer.from('xyz')) });
  await waitFor(() => find('file.done', 'in-4').length > 0);
  check('a checksum mismatch is reported to the Mac', (find('file.done', 'in-4').pop() || {}).ok === false);
  check('the file is kept anyway', (__fs.read('/downloads/TwinDesk/bad.bin') || '').toString() === 'abc');
  check('and is still recorded', ft.received.some((r) => r.name === 'bad.bin'));

  // ---- Receiving: ask before receiving ------------------------------------------------------
  Store.setBool('askBeforeReceive', true);
  ft.handle({ t: 'file.offer', id: 'ask-1', name: 'later.txt', size: 5 });
  check('asking holds the offer', events.some((e) => e[0] === 'ask' && e[3] === 'ask-1'));
  check('nothing is accepted before the answer', find('file.accept', 'ask-1').length === 0);
  ft.answerIncoming('ask-1', false);
  const refAsk = find('file.refuse', 'ask-1').pop();
  check('declining refuses the offer', !!refAsk && refAsk.why === 'declined');
  check('and leaves no live row', !ft.jobs.some((j) => j.id === 'ask-1'));

  ft.handle({ t: 'file.offer', id: 'ask-2', name: 'yes.txt', size: 2 });
  ft.answerIncoming('ask-2', true);
  check('accepting opens the transfer', find('file.accept', 'ask-2').length === 1);
  ft.cancelJob('ask-2');
  check('an accepted transfer can still be cancelled', !ft.jobs.some((j) => j.id === 'ask-2'));
  Store.setBool('askBeforeReceive', false);

  // ---- Receiving: the sender cancels --------------------------------------------------------
  ft.handle({ t: 'file.offer', id: 'c-1', name: 'gone.bin', size: 10 });
  ft.handle({ t: 'file.chunk', id: 'c-1', data: b64(Buffer.from('partial')) });
  check('the partial exists while streaming', __fs.exists('/downloads/TwinDesk/gone.bin'));
  ft.handle({ t: 'file.cancel', id: 'c-1' });
  check('the sender cancelling removes the partial', !__fs.exists('/downloads/TwinDesk/gone.bin'));
  check('and the live row', !ft.jobs.some((j) => j.id === 'c-1'));

  // ---- Sending: the files-at-once limit -----------------------------------------------------
  Store.setNumber('maxParallelSends', 1);
  __fs.write('/pick/one.txt', 'one');
  __fs.write('/pick/two.txt', 'two');
  await ft.sendUris(['file:///pick/one.txt', 'file:///pick/two.txt']);
  const limitOffers = sent.filter((m) => m.t === 'file.offer' && (m.name === 'one.txt' || m.name === 'two.txt'));
  check('under a one-file limit only one is offered', limitOffers.length === 1, limitOffers.map((m) => m.name));
  check('the second waits in the queue', ft.jobs.some((j) => j.name === 'two.txt' && j.state === 'queued'));
  ft.handle({ t: 'file.refuse', id: limitOffers[0].id });
  const secondOffer = sent.find((m) => m.t === 'file.offer' && m.name === 'two.txt');
  check('a freed slot starts the queued file', !!secondOffer);
  ft.handle({ t: 'file.refuse', id: secondOffer.id });
  Store.setNumber('maxParallelSends', 2);

  // ---- Receiving: a picked folder (staged through the cache) --------------------------------
  Store.setText('receiveDirUri', '/recv');
  fs.mkdirSync('/recv', true);
  check('a picked folder is the receive location', ft.locationMode() === 'custom');
  const contentS = Buffer.from('custom folder payload');
  ft.handle({ t: 'file.offer', id: 's-1', name: 'picked.txt', size: contentS.length });
  ft.handle({ t: 'file.chunk', id: 's-1', data: b64(contentS) });
  check('the bytes stage in the app cache first', (__fs.read('/cache/s-1.part') || Buffer.alloc(0)).length === contentS.length);
  ft.handle({ t: 'file.end', id: 's-1', sha256: sha256(contentS) });
  await waitFor(() => find('file.done', 's-1').length > 0);
  const placed = __fs.read('/recv/picked.txt');
  check('the finished file is copied into the picked folder', !!placed && placed.equals(contentS));
  check('the staging temp is gone', !__fs.exists('/cache/s-1.part'));
  const recS = ft.received.find((r) => r.name === 'picked.txt');
  check('its history row points at the picked folder', !!recS && recS.path === '/recv/picked.txt');
  check('and the record is persisted for the next run',
    JSON.parse(prefsStore.get('receivedList')).some((i) => i.path === '/recv/picked.txt'));
  Store.setText('receiveDirUri', '');

  // ---- A dropped session --------------------------------------------------------------------
  __fs.write('/pick/dangling.txt', 'x');
  await ft.sendUris(['file:///pick/dangling.txt']);
  check('the dangling send was offered', lastOffer().name === 'dangling.txt');
  ft.handle({ t: 'file.offer', id: 'oc-in', name: 'half.bin', size: 10 });
  ft.handle({ t: 'file.chunk', id: 'oc-in', data: b64(Buffer.from('half')) });
  Store.setBool('askBeforeReceive', true);
  ft.handle({ t: 'file.offer', id: 'oc-ask', name: 'asked.txt', size: 1 });
  ft.onClosed();
  check('an in-flight send ends on a dropped session',
    (historyFor('dangling.txt', 'out') || {}).state === 'error');
  check('an incoming partial is removed', !__fs.exists('/downloads/TwinDesk/half.bin'));
  check('an unanswered offer times out', events.some((e) => e[0] === 'askTimeout' && e[3] === 'oc-ask'));
  check('nothing remains live', ft.jobs.length === 0, ft.jobs.map((j) => j.name));
  Store.setBool('askBeforeReceive', false);

  // ---- Sending: the Mac stops receiving -----------------------------------------------------
  __fs.write('/pick/remote.txt', 'remote');
  await ft.sendUris(['file:///pick/remote.txt']);
  const idRemote = lastOffer().id;
  ft.handle({ t: 'file.cancel', id: idRemote });
  check('the Mac cancelling an offer is honoured', !ft.jobs.some((j) => j.id === idRemote));
  check('and recorded as cancelled by the Mac',
    (historyFor('remote.txt', 'out') || {}).note === 'cancelled by the other computer', historyFor('remote.txt', 'out'));

  __fs.write('/pick/pausedout.txt', 'paused');
  await ft.sendUris(['file:///pick/pausedout.txt']);
  const idPausedOut = lastOffer().id;
  ft.handle({ t: 'file.cancel', id: idPausedOut, pause: true });
  check('a paused send leaves the live list', !ft.jobs.some((j) => j.id === idPausedOut));
  check('and says the Mac paused it',
    (historyFor('pausedout.txt', 'out') || {}).note === 'paused by the other computer', historyFor('pausedout.txt', 'out'));

  // ---- Receiving: offers the protocol does not allow ----------------------------------------
  const overCap = 16 * 1024 * 1024 * 1024 * 1024 + 1;
  ft.handle({ t: 'file.offer', id: 'huge-1', name: 'huge.iso', size: overCap });
  const refuseHuge = find('file.refuse', 'huge-1').pop();
  check('a file above the 16 TiB cap is refused', !!refuseHuge && refuseHuge.why === 'too_big', refuseHuge);
  check('and never accepted', find('file.accept', 'huge-1').length === 0);

  // ---- Receiving: a stream that does not match its declared size ---------------------------
  ft.handle({ t: 'file.offer', id: 'over-1', name: 'over.bin', size: 4 });
  ft.handle({ t: 'file.chunk', id: 'over-1', data: b64(Buffer.from('toolong')) });
  await waitFor(() => find('file.done', 'over-1').length > 0);
  const doneOver = find('file.done', 'over-1').pop();
  check('data beyond the declared size is refused', !!doneOver && doneOver.ok === false, doneOver);
  check('with a size-mismatch error', !!doneOver && doneOver.error === 'size mismatch', doneOver);
  check('the oversized partial is removed', !__fs.exists('/downloads/TwinDesk/over.bin'));

  ft.handle({ t: 'file.offer', id: 'short-1', name: 'short.bin', size: 10 });
  ft.handle({ t: 'file.chunk', id: 'short-1', data: b64(Buffer.from('tiny')) });
  ft.handle({ t: 'file.end', id: 'short-1', sha256: sha256(Buffer.from('tiny')) });
  await waitFor(() => find('file.done', 'short-1').length > 0);
  const doneShort = find('file.done', 'short-1').pop();
  check('a stream that ends early is refused', !!doneShort && doneShort.ok === false, doneShort);
  check('with a size-mismatch error', !!doneShort && doneShort.error === 'size mismatch', doneShort);
  check('and its partial is removed', !__fs.exists('/downloads/TwinDesk/short.bin'));

  // ---- Receiving: a batch keeps the Mac's folders and answers files.done --------------------
  const filesDoneFor = (batch) => sent.filter((m) => m.t === 'files.done' && m.batch === batch).pop();
  ft.handle({ t: 'file.offer', id: 'bt1-a', name: 'a.txt', size: 5, batch: 'bt-1', count: 2, index: 1, rel: 'proj/a.txt' });
  ft.handle({ t: 'file.offer', id: 'bt1-b', name: 'b.txt', size: 4, batch: 'bt-1', count: 2, index: 2, rel: 'proj/sub/b.txt' });
  check('both files of a batch are accepted',
    find('file.accept', 'bt1-a').length === 1 && find('file.accept', 'bt1-b').length === 1);
  ft.handle({ t: 'file.chunk', id: 'bt1-a', data: b64(Buffer.from('alpha')) });
  ft.handle({ t: 'file.end', id: 'bt1-a', sha256: sha256(Buffer.from('alpha')) });
  ft.handle({ t: 'file.chunk', id: 'bt1-b', data: b64(Buffer.from('beta')) });
  ft.handle({ t: 'file.end', id: 'bt1-b', sha256: sha256(Buffer.from('beta')) });
  await waitFor(() => filesDoneFor('bt-1') !== undefined);
  check('a batch recreates the Mac\'s folders',
    (__fs.read('/downloads/TwinDesk/proj/a.txt') || Buffer.alloc(0)).toString() === 'alpha' &&
    (__fs.read('/downloads/TwinDesk/proj/sub/b.txt') || Buffer.alloc(0)).toString() === 'beta');
  const doneBt1 = filesDoneFor('bt-1');
  check('and answers files.done once the last file lands', !!doneBt1, doneBt1);
  check('reporting every file ok', !!doneBt1 && doneBt1.ok === true && doneBt1.files === 2, doneBt1);
  check('and where they landed', !!doneBt1 && doneBt1.where === '/downloads/TwinDesk', doneBt1);

  ft.handle({ t: 'file.offer', id: 'bt2-a', name: 'ok.txt', size: 2, batch: 'bt-2', count: 2, index: 1 });
  ft.handle({ t: 'file.chunk', id: 'bt2-a', data: b64(Buffer.from('ok')) });
  ft.handle({ t: 'file.end', id: 'bt2-a', sha256: sha256(Buffer.from('ok')) });
  ft.handle({ t: 'file.offer', id: 'bt2-b', name: 'huge2.iso', size: overCap, batch: 'bt-2', count: 2, index: 2 });
  await waitFor(() => filesDoneFor('bt-2') !== undefined);
  const doneBt2 = filesDoneFor('bt-2');
  check('a refused file still finishes its batch', !!doneBt2, doneBt2);
  check('with the batch reported incomplete', !!doneBt2 && doneBt2.ok === false && doneBt2.files === 1, doneBt2);

  ft.handle({ t: 'file.offer', id: 'bt3-a', name: 'p1.bin', size: 10, batch: 'bt-3', count: 2, index: 1 });
  ft.handle({ t: 'file.chunk', id: 'bt3-a', data: b64(Buffer.from('paused')) });
  const doneBeforePause = sent.filter((m) => m.t === 'files.done').length;
  ft.handle({ t: 'file.cancel', id: 'bt3-a', pause: true });
  await settle();
  check('a paused batch ends quietly', sent.filter((m) => m.t === 'files.done').length === doneBeforePause);
  check('its partial is removed', !__fs.exists('/downloads/TwinDesk/p1.bin'));
  check('and its count is dropped', !ft.batches.has('bt-3'));

  // ---- Receiving: rel paths that try to climb out of the folder ----------------------------
  ft.handle({ t: 'file.offer', id: 'rel-evil', name: 'passwd', size: 1, rel: '../../etc/passwd' });
  ft.handle({ t: 'file.chunk', id: 'rel-evil', data: b64(Buffer.from('x')) });
  ft.handle({ t: 'file.end', id: 'rel-evil', sha256: sha256(Buffer.from('x')) });
  await waitFor(() => find('file.done', 'rel-evil').length > 0);
  check('a traversing rel stays inside the receive folder',
    (__fs.read('/downloads/TwinDesk/etc/passwd') || Buffer.alloc(0)).toString() === 'x');
  check('and cannot climb to the root', !__fs.exists('/etc/passwd') && !__fs.exists('/downloads/etc/passwd'));

  // ---- Receiving: a picked folder keeps rel folders too ------------------------------------
  Store.setText('receiveDirUri', '/recv');
  const contentRel = Buffer.from('picked payload');
  ft.handle({ t: 'file.offer', id: 'rel-pick', name: 'data.bin', size: contentRel.length, rel: 'pkg/data.bin' });
  ft.handle({ t: 'file.chunk', id: 'rel-pick', data: b64(contentRel) });
  check('the rel file stages in the cache first',
    (__fs.read('/cache/rel-pick.part') || Buffer.alloc(0)).length === contentRel.length);
  ft.handle({ t: 'file.end', id: 'rel-pick', sha256: sha256(contentRel) });
  await waitFor(() => find('file.done', 'rel-pick').length > 0);
  check('the picked folder gets the rel folders',
    (__fs.read('/recv/pkg/data.bin') || Buffer.alloc(0)).equals(contentRel));
  const recRel = ft.received.find((r) => r.name === 'data.bin');
  check('and the history row points inside them', !!recRel && recRel.path === '/recv/pkg/data.bin', recRel);
  Store.setText('receiveDirUri', '');

  // ---- Wiring and housekeeping --------------------------------------------------------------
  check('file messages are ours', ft.handle({ t: 'file.accept', id: 'unknown' }) === true);
  check('files.done is owned but inert', ft.handle({ t: 'files.done' }) === true);
  check('other messages pass through', ft.handle({ t: 'k.mm' }) === false);
  ft.cancelJob('nobody');
  ft.answerIncoming('nobody', true);
  check('unknown ids are harmless', true);

  ft.scan();
  check('a scan re-lists what is in Downloads', ft.received.some((r) => r.name === 'pic.png'));
  ft.clearHistory();
  check('clearing the history empties the cards', ft.history.length === 0);
  check('but leaves the files on disk', __fs.exists('/downloads/TwinDesk/pic.png'));

  console.log(failures === 0 ? '\nall checks passed' : '\n' + failures + ' checks failed');
  process.exit(failures === 0 ? 0 : 1);
})();
