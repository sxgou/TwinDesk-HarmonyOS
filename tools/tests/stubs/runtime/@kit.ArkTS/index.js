// Minimal util used by the client: text encoding and base64.
module.exports = {
  util: {
    TextEncoder: { create: () => ({ encodeInto: (s) => new Uint8Array(Buffer.from(s, 'utf8')) }) },
    TextDecoder: { create: () => ({ decodeToString: (b) => Buffer.from(b).toString('utf8') }) },
    Base64Helper: class {
      encodeToStringSync(b) { return Buffer.from(b).toString('base64'); }
      decodeSync(s) { return new Uint8Array(Buffer.from(s, 'base64')); }
    }
  }
};
