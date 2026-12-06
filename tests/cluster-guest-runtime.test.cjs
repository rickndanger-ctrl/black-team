'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const {spawnSync} = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

function fixture(t, compatibleNode) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'black-team-cluster-runtime-'));
  t.after(() => fs.rmSync(root, {recursive:true, force:true}));
  const prefix = path.join(root, 'installation');
  const release = path.join(prefix, 'releases', 'guest');
  const app = path.join(release, 'resources', 'app');
  const scripts = path.join(app, 'scripts');
  const runtimes = path.join(root, 'commands');
  const config = path.join(root, 'config');
  const trustDir = path.join(config, 'black-team-cluster');
  const worker = path.join(app, 'bin', 'cluster-b12977', 'ggml-rpc-server');
  for (const dir of [scripts, runtimes, trustDir, path.dirname(worker)]) fs.mkdirSync(dir, {recursive:true});
  fs.symlinkSync(release, path.join(prefix, 'current'));
  for (const name of ['cluster-guest.cjs', 'cluster-guest-pair.cjs', 'cluster-guest-transport.cjs', 'cluster-guest-memory.cjs', 'cluster-guest-unit.service']) {
    fs.copyFileSync(path.join(__dirname, '../scripts', name), path.join(scripts, name));
  }
  fs.writeFileSync(worker, '', {mode:0o700});
  fs.writeFileSync(path.join(trustDir, 'guest.json'), JSON.stringify({
    id:'57AFB609-942D-494D-B397-D8555C1037FF',
    hostId:'ADB931BD-027A-4A13-86FE-F6A9FCF8E6DC',
    hostName:'Fixture Mac',
    secret:Buffer.alloc(32, 1).toString('base64'),
  }), {mode:0o600});
  fs.writeFileSync(path.join(runtimes, 'systemctl'), '#!/bin/sh\nif [ "$2" = show ]; then printf "ActiveState=active\\nStatusText=\\n"; fi\n', {mode:0o700});
  if (compatibleNode) fs.symlinkSync(process.execPath, path.join(runtimes, 'node'));
  else fs.writeFileSync(path.join(runtimes, 'node'), '#!/bin/sh\nexit 1\n', {mode:0o700});
  return {
    result: spawnSync(process.execPath, [path.join(scripts, 'cluster-guest.cjs'), 'start'], {
      encoding:'utf8',
      env:{...process.env, XDG_CONFIG_HOME:config, PATH:runtimes + path.delimiter + process.env.PATH},
    }),
    unit: path.join(config, 'systemd', 'user', 'black-team-cluster-guest.service'),
  };
}

test('supervises the encrypted cluster guest with a ChaCha-capable standalone Node runtime', t => {
  const {result, unit} = fixture(t, true);
  assert.equal(result.status, 0, result.stderr);
  const body = fs.readFileSync(unit, 'utf8');
  assert.ok(body.includes('ExecStart=:"' + fs.realpathSync(process.execPath) + '"'));
  assert.doesNotMatch(body, /ELECTRON_RUN_AS_NODE/);
  // With no amount chosen yet the service keeps the first release's 4 GiB, plus 512 MiB for the helper.
  assert.match(body, /^MemoryMax=4608M$/m);
  assert.doesNotMatch(body, /@[A-Z_]+@/);
});

test('refuses to write a lending service when compatible Node is unavailable', t => {
  const {result, unit} = fixture(t, false);
  assert.equal(result.status, 1);
  assert.match(result.stderr, /Node\.js.*ChaCha20-Poly1305/);
  assert.equal(fs.existsSync(unit), false);
});
