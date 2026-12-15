// Builds the ArkTS core to CommonJS with stand-in kits, then runs every suite in this directory.
//
//   npm install     (once, for typescript)
//   npm test
//
// Set TWINDESK_SRC to an InukaAsith/TwinDesk checkout to also cross-check the wire constants and
// the pairing hashes against its own implementation.
'use strict';
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const HERE = __dirname;
const ROOT = path.resolve(HERE, '../..');
const CORE = path.join(ROOT, 'entry/src/main/ets/core');
const WORK = path.join(HERE, '.work');
const JS = path.join(WORK, 'js');
const MODULES = path.join(WORK, 'node_modules');
const MODULE_NAMES = [
  'Protocol', 'WsTransport', 'Store', 'Log', 'Inject', 'KvmDriven', 'TwinDeskClient',
  'KeyLayout', 'Discovery', 'Clipboard', 'Strings', 'Appearance', 'Files'
];

const rmrf = (dir) => fs.rmSync(dir, { recursive: true, force: true });
const mkdir = (dir) => fs.mkdirSync(dir, { recursive: true });

function copyTree(from, to) {
  for (const entry of fs.readdirSync(from, { withFileTypes: true })) {
    const src = path.join(from, entry.name);
    const dst = path.join(to, entry.name);
    if (entry.isDirectory()) {
      mkdir(dst);
      copyTree(src, dst);
    } else {
      fs.copyFileSync(src, dst);
    }
  }
}

function prepare() {
  rmrf(WORK);
  mkdir(JS);
  mkdir(MODULES);

  for (const name of MODULE_NAMES) {
    fs.copyFileSync(path.join(CORE, name + '.ets'), path.join(WORK, name + '.ts'));
  }

  // Runtime stand-ins for the HarmonyOS kits, laid out as node_modules packages.
  for (const entry of fs.readdirSync(path.join(HERE, 'stubs/runtime'), { withFileTypes: true })) {
    if (entry.name === 'fake-WsTransport.js') {
      continue;
    }
    const src = path.join(HERE, 'stubs/runtime', entry.name);
    const dst = path.join(MODULES, entry.name);
    if (entry.isDirectory()) {
      mkdir(dst);
      copyTree(src, dst);
    } else {
      fs.copyFileSync(src, dst);
    }
  }
}

function compile() {
  let tsc;
  try {
    tsc = require.resolve('typescript/bin/tsc');
  } catch (err) {
    console.error('typescript is not installed: run `npm install` in tools/tests first.');
    process.exit(1);
  }
  const inputs = MODULE_NAMES.map((n) => path.join(WORK, n + '.ts'));
  inputs.push(path.join(HERE, 'stubs/kits.d.ts'));
  const result = spawnSync(process.execPath, [
    tsc,
    '--target', 'ES2020',
    '--module', 'CommonJS',
    '--moduleResolution', 'node',
    '--lib', 'ES2020,DOM',
    '--experimentalDecorators',
    '--skipLibCheck',
    '--outDir', JS,
    ...inputs
  ], { stdio: 'inherit' });
  if (result.status !== 0) {
    process.exit(result.status === null ? 1 : result.status);
  }

  // The client test speaks to a fake Mac through this transport.
  fs.copyFileSync(path.join(HERE, 'stubs/runtime/fake-WsTransport.js'), path.join(JS, 'WsTransport.js'));
  // The ArkUI @Observed decorator compiles to a bare call; outside the UI it is the identity.
  const filesJs = path.join(JS, 'Files.js');
  fs.writeFileSync(filesJs,
    'globalThis.Observed = globalThis.Observed || ((cls) => cls);\n' +
    fs.readFileSync(filesJs, 'utf8'));
  for (const name of ['run-kvm.js', 'run-client.js', 'run-layout.js', 'run-discovery.js', 'run-clip.js',
    'run-strings.js', 'run-appearance.js', 'run-files.js', 'run-store.js']) {
    fs.copyFileSync(path.join(HERE, name), path.join(JS, name));
  }
}

function run(file, cwd) {
  console.log('\n== ' + path.basename(file));
  const result = spawnSync(process.execPath, [file], { cwd: cwd || JS, stdio: 'inherit' });
  if (result.status !== 0) {
    console.error(path.basename(file) + ' failed');
    process.exit(result.status === null ? 1 : result.status);
  }
}

prepare();
compile();
run(path.join(JS, 'run-kvm.js'));
run(path.join(JS, 'run-client.js'));
run(path.join(JS, 'run-layout.js'));
run(path.join(JS, 'run-discovery.js'));
run(path.join(JS, 'run-clip.js'));
run(path.join(JS, 'run-strings.js'));
run(path.join(JS, 'run-appearance.js'));
run(path.join(JS, 'run-files.js'));
run(path.join(JS, 'run-store.js'));
run(path.join(HERE, 'verify-protocol.js'), HERE);
console.log('\nAll test suites passed.');
