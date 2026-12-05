// Node-backed stand-in for the HarmonyOS crypto framework, used by the tests only.
const crypto = require('crypto');
module.exports = {
  cryptoFramework: {
    createMd(alg) {
      let chunks = [];
      return {
        update(input) {
          chunks.push(Buffer.from(input.data));
          return Promise.resolve();
        },
        digest() {
          const h = crypto.createHash(alg === 'SHA1' ? 'sha1' : 'sha256');
          for (const c of chunks) h.update(c);
          return Promise.resolve({ data: new Uint8Array(h.digest()) });
        }
      };
    },
    createRandom() {
      return { generateRandomSync(len) { return { data: new Uint8Array(crypto.randomBytes(len)) }; } };
    }
  }
};
