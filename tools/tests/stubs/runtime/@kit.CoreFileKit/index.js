// In-memory stand-in for the HarmonyOS file kit, enough for the file-transfer tests:
// one flat namespace of directories and byte buffers, real per-handle offsets, and the
// same quirks the client relies on (openSync does not create parents; copy() is async
// and takes a file:// URI source).
'use strict';

const state = {
  /** Absolute path -> Buffer of the file's bytes. */
  files: new Map(),
  /** Absolute paths of directories (the root is always there). */
  dirs: new Set(['/']),
  /** fd -> { path, cursor }. */
  handles: new Map(),
  nextFd: 1,
  /** What Environment.getUserDownloadDir() answers; tests may reassign it. */
  downloadDir: '/downloads'
};

const OpenMode = {
  READ_ONLY: 0o0,
  WRITE_ONLY: 0o1,
  READ_WRITE: 0o2,
  CREATE: 0o100,
  TRUNC: 0o1000,
  APPEND: 0o2000,
  DIRECTORY: 0o200000
};

/** The kits take `file://` URIs wherever they take paths; tests use the URI form. */
const toPath = (p) => {
  if (typeof p === 'string' && p.startsWith('file://')) {
    return decodeURIComponent(p.substring('file://'.length));
  }
  return p;
};

const normalize = (p) => {
  if (typeof p !== 'string' || p.length === 0) {
    throw new Error('EINVAL: empty path');
  }
  let out = p.replace(/\/+/g, '/');
  if (out.length > 1 && out.endsWith('/')) {
    out = out.substring(0, out.length - 1);
  }
  return out;
};

const parentOf = (p) => {
  const at = p.lastIndexOf('/');
  return at <= 0 ? '/' : p.substring(0, at);
};

const missing = (p) => {
  const err = new Error('ENOENT: ' + p);
  err.code = 'ENOENT';
  return err;
};

function openSync(path, mode) {
  const p = normalize(toPath(path));
  const m = typeof mode === 'number' ? mode : OpenMode.READ_ONLY;
  if (state.dirs.has(p)) {
    throw new Error('EISDIR: ' + p);
  }
  const create = (m & OpenMode.CREATE) !== 0;
  const trunc = (m & OpenMode.TRUNC) !== 0;
  const exists = state.files.has(p);
  if (!exists && !create) {
    throw missing(p);
  }
  if (!exists) {
    const parent = parentOf(p);
    if (!state.dirs.has(parent)) {
      throw missing(parent);
    }
    state.files.set(p, Buffer.alloc(0));
  } else if (trunc) {
    state.files.set(p, Buffer.alloc(0));
  }
  const fd = state.nextFd++;
  state.handles.set(fd, { path: p, cursor: 0 });
  return { fd };
}

function closeSync(file) {
  const fd = typeof file === 'number' ? file : file && file.fd;
  if (!state.handles.has(fd)) {
    throw new Error('EBADF: ' + fd);
  }
  state.handles.delete(fd);
}

/** The open handle for an fd, or for a path when statSync is given a path. */
function handleFor(pathOrFd) {
  if (typeof pathOrFd === 'number') {
    const h = state.handles.get(pathOrFd);
    if (h === undefined) {
      throw new Error('EBADF: ' + pathOrFd);
    }
    return h;
  }
  const p = normalize(toPath(pathOrFd));
  if (state.dirs.has(p)) {
    return { path: p, dir: true };
  }
  if (!state.files.has(p)) {
    throw missing(p);
  }
  return { path: p };
}

function readSync(fd, buffer) {
  const h = state.handles.get(fd);
  if (h === undefined) {
    throw new Error('EBADF: ' + fd);
  }
  const data = state.files.get(h.path) || Buffer.alloc(0);
  const room = buffer.byteLength;
  const n = Math.max(0, Math.min(room, data.length - h.cursor));
  const view = new Uint8Array(buffer, 0, n);
  if (n > 0) {
    view.set(data.subarray(h.cursor, h.cursor + n));
  }
  h.cursor += n;
  return n;
}

function writeSync(fd, data) {
  const h = state.handles.get(fd);
  if (h === undefined) {
    throw new Error('EBADF: ' + fd);
  }
  let bytes;
  if (data instanceof Uint8Array) {
    bytes = Buffer.from(data.buffer, data.byteOffset, data.byteLength);
  } else if (data instanceof ArrayBuffer) {
    bytes = Buffer.from(data);
  } else {
    bytes = Buffer.from(data);
  }
  const cur = state.files.get(h.path) || Buffer.alloc(0);
  const at = h.cursor;
  const out = Buffer.alloc(Math.max(cur.length, at + bytes.length));
  cur.copy(out, 0, 0, cur.length);
  bytes.copy(out, at);
  state.files.set(h.path, out);
  h.cursor = at + bytes.length;
  return bytes.length;
}

function statSync(pathOrFd) {
  const h = handleFor(pathOrFd);
  if (h.dir) {
    return { size: 0, mtime: Math.floor(Date.now() / 1000), isDirectory: () => true };
  }
  const data = state.files.get(h.path) || Buffer.alloc(0);
  return { size: data.length, mtime: Math.floor(Date.now() / 1000), isDirectory: () => false };
}

function mkdirSync(path, modeOrRecursion) {
  const p = normalize(toPath(path));
  const recursive = modeOrRecursion === true;
  const parts = [];
  let walk = p;
  while (walk !== '/' && !state.dirs.has(walk)) {
    parts.unshift(walk);
    walk = parentOf(walk);
  }
  if (!state.dirs.has(walk) && walk !== '/') {
    if (!recursive) {
      throw missing(walk);
    }
  }
  if (parts.length === 0) {
    if (state.files.has(p)) {
      throw new Error('EEXIST: ' + p);
    }
    return;
  }
  if (!recursive && parts.length > 1) {
    throw missing(parentOf(parts[0]));
  }
  for (const dir of parts) {
    if (state.files.has(dir)) {
      throw new Error('EEXIST: ' + dir);
    }
    state.dirs.add(dir);
  }
}

function unlinkSync(path) {
  const p = normalize(toPath(path));
  if (state.dirs.has(p)) {
    throw new Error('EISDIR: ' + p);
  }
  if (!state.files.has(p)) {
    throw missing(p);
  }
  state.files.delete(p);
  for (const [fd, h] of state.handles) {
    if (h.path === p) {
      state.handles.delete(fd);
    }
  }
}

function listFileSync(dir) {
  const p = normalize(toPath(dir));
  if (!state.dirs.has(p)) {
    throw missing(p);
  }
  const prefix = p === '/' ? '/' : p + '/';
  const out = new Set();
  for (const path of state.files.keys()) {
    if (!path.startsWith(prefix)) {
      continue;
    }
    const rest = path.substring(prefix.length);
    if (rest.length > 0 && rest.indexOf('/') < 0) {
      out.add(rest);
    }
  }
  // The real list includes directories as well as files.
  for (const dir of state.dirs) {
    if (dir !== p && dir.startsWith(prefix)) {
      const rest = dir.substring(prefix.length);
      if (rest.length > 0 && rest.indexOf('/') < 0) {
        out.add(rest);
      }
    }
  }
  return Array.from(out).sort();
}

function copyFileSync(src, dest) {
  const from = normalize(toPath(src));
  const to = normalize(toPath(dest));
  if (!state.files.has(from)) {
    throw missing(from);
  }
  if (!state.dirs.has(parentOf(to))) {
    throw missing(parentOf(to));
  }
  state.files.set(to, Buffer.from(state.files.get(from)));
}

function copy(src, dest) {
  return new Promise((resolve, reject) => {
    try {
      // fs.copy takes a URI as the source and a path or URI as the destination.
      copyFileSync(toPath(src), toPath(dest));
      resolve();
    } catch (err) {
      reject(err);
    }
  });
}

function getUriFromPath(path) {
  return 'file://' + normalize(path).split('/').map(encodeURIComponent).join('/').replace(/%2F/g, '/');
}

const fileIo = {
  OpenMode,
  openSync,
  closeSync,
  readSync,
  writeSync,
  statSync,
  mkdirSync,
  unlinkSync,
  listFileSync,
  copyFileSync,
  copy
};

module.exports = {
  fileIo,
  fileUri: { getUriFromPath },
  Environment: { getUserDownloadDir: () => state.downloadDir },
  /** Test hooks: start from a clean disk, inspect what landed, move the Downloads folder. */
  __fs: {
    state,
    reset() {
      state.files.clear();
      state.dirs.clear();
      state.dirs.add('/');
      state.handles.clear();
      state.nextFd = 1;
      state.downloadDir = '/downloads';
    },
    write(path, data) {
      const p = normalize(path);
      mkdirSync(parentOf(p), true);
      state.files.set(p, Buffer.from(data));
    },
    read(path) {
      const p = normalize(path);
      const data = state.files.get(p);
      return data === undefined ? undefined : Buffer.from(data);
    },
    exists(path) {
      return state.files.has(normalize(path)) || state.dirs.has(normalize(path));
    }
  }
};
