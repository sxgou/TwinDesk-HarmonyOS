// In-memory preferences, with __store so tests can inspect what was saved.
const store = new Map();
const prefs = {
  getSync(k, d) { return store.has(k) ? store.get(k) : d; },
  putSync(k, v) { store.set(k, v); },
  deleteSync(k) { store.delete(k); },
  flush() { return Promise.resolve(); }
};
module.exports = { preferences: { getPreferencesSync: () => prefs, __store: store } };
