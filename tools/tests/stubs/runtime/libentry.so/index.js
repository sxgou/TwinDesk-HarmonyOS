// Stand-in for entry/src/main/cpp/napi_init.cpp: records what was injected.
const calls = [];
const state = { x: 960, y: 540, screen: [1920, 1080], auth: 2, caps: false };
const api = {
  __calls: calls,
  __state: state,
  setScreen(w, h) { state.screen = [w, h]; return true; },
  moveTo(x, y) { calls.push(['move', x, y]); state.x = x; state.y = y; return { x, y, ok: true }; },
  button(b, down) { calls.push(['button', b, down]); return true; },
  wheel(dx, dy) { calls.push(['wheel', dx, dy]); return true; },
  key(code, down) { calls.push(['key', code, down]); return true; },
  requestAuthorization() { return 0; },
  queryAuthorization() { return state.auth; },
  releaseAll() { calls.push(['releaseAll']); return true; },
  capsLock() { return state.caps === true; }
};
module.exports = api;
module.exports.default = api;
