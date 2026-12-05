// A stand-in for WsTransport that lets the test script speak the Mac's side.
'use strict';

class FakeWs {
  static instances = [];
  static fingerprint = 'a1'.repeat(32);

  constructor(events) {
    this.events = events;
    this.fingerprint = '';
    this.sent = [];
    this.closed = false;
    this.onSend = null;
    FakeWs.instances.push(this);
  }

  async connect(host, port, timeoutMs) {
    this.host = host;
    this.port = port;
    this.fingerprint = FakeWs.fingerprint;
    // Real transport: the peer certificate and the 101 arrive during connect().
    this.events.onOpen();
  }

  sendText(text) {
    const msg = JSON.parse(text);
    this.sent.push(msg);
    if (this.onSend) this.onSend(msg);
  }

  close() {
    if (this.closed) return;
    this.closed = true;
  }

  // The Mac sending something.
  deliver(msg) {
    this.events.onText(JSON.stringify(msg));
  }

  // The socket dropping.
  drop(why) {
    if (this.closed) return;
    this.closed = true;
    this.events.onClose(why || 'closed');
  }

  find(type) {
    return this.sent.filter((m) => m.t === type);
  }
}

exports.WsTransport = FakeWs;
