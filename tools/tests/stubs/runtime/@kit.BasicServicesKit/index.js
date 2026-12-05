// Minimal pasteboard stand-in: one text slot and the 'update' watcher used for automatic sending.
const clip = { text: '', denyRead: false, denyWrite: false };
const updates = new Set();
function systemPasteboard() {
  return {
    getData() {
      if (clip.denyRead) return Promise.reject({ code: 201, message: 'permission denied' });
      return Promise.resolve({ getPrimaryText: () => clip.text });
    },
    setData(data) {
      if (clip.denyWrite) return Promise.reject({ code: 201, message: 'permission denied' });
      clip.text = data.getPrimaryText();
      return Promise.resolve();
    },
    on(type, callback) {
      if (type === 'update') updates.add(callback);
    },
    off(type, callback) {
      if (type === 'update') callback ? updates.delete(callback) : updates.clear();
    }
  };
}
const pasteboard = {
  MIMETYPE_TEXT_PLAIN: 'text/plain',
  createData(mimeType, value) {
    return { mimeType, text: String(value), getPrimaryText() { return this.text; } };
  },
  getSystemPasteboard: systemPasteboard
};
module.exports = {
  pasteboard,
  __clip: clip,
  __emitUpdate() { for (const cb of [...updates]) cb(); },
  __watching() { return updates.size; }
};
