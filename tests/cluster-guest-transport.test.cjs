'use strict';

const assert = require('node:assert/strict');
const { createCipheriv, createDecipheriv, createHmac, hkdfSync, randomBytes } = require('node:crypto');
const { once } = require('node:events');
const net = require('node:net');
const test = require('node:test');
const GiB = 1024 ** 3;
const { createGuestTransport } = require('../scripts/cluster-guest-transport.cjs');

const hostNodeId = 'pinned-black-team-host';
const secret = Buffer.alloc(32, 0x53);
const testOptions = { timeout: 5000 };

function readBytes(socket) {
  const iterator = socket[Symbol.asyncIterator]();
  let buffered = Buffer.alloc(0);
  return async (count) => {
    while (buffered.length < count) {
      const next = await iterator.next();
      if (next.done) throw new Error('Connection closed');
      buffered = Buffer.concat([buffered, next.value]);
    }
    const result = buffered.subarray(0, count);
    buffered = buffered.subarray(count);
    return result;
  };
}

function proof(key, first, second, role) {
  return createHmac('sha256', key).update(first).update(second).update(role).digest();
}

async function beginHandshake(port, channel, id = hostNodeId) {
  const socket = net.createConnection({ host: '127.0.0.1', port });
  await once(socket, 'connect');
  socket.on('error', () => {});
  const read = readBytes(socket);
  const nonceA = randomBytes(16);
  const idBytes = Buffer.from(id);
  // A partial header must work the same way as an unfragmented TCP send.
  socket.write(Buffer.from([0xc1, channel]));
  socket.write(Buffer.concat([Buffer.from([idBytes.length]), idBytes, nonceA]));
  return { socket, read, nonceA };
}

async function connect(port, channel) {
  const { socket, read, nonceA } = await beginHandshake(port, channel);
  const challenge = await read(49);
  assert.equal(challenge[0], 1);
  const nonceB = challenge.subarray(1, 17);
  assert.deepEqual(challenge.subarray(17), proof(secret, nonceA, nonceB, 'R'));
  socket.write(proof(secret, nonceB, nonceA, 'I'));
  const key = Buffer.from(hkdfSync('sha256', secret, Buffer.concat([nonceA, nonceB]), 'black-team.cluster-tunnel', 32));
  return {
    socket,
    send(data, alterTag = false) {
      const nonce = randomBytes(12);
      const cipher = createCipheriv('chacha20-poly1305', key, nonce, { authTagLength: 16 });
      const combined = Buffer.concat([nonce, cipher.update(data), cipher.final(), cipher.getAuthTag()]);
      if (alterTag) combined[combined.length - 1] ^= 1;
      const size = Buffer.alloc(4);
      size.writeUInt32BE(combined.length);
      socket.write(Buffer.concat([size, combined]));
    },
    async receive() {
      const size = (await read(4)).readUInt32BE();
      const combined = await read(size);
      const decipher = createDecipheriv('chacha20-poly1305', key, combined.subarray(0, 12), { authTagLength: 16 });
      decipher.setAuthTag(combined.subarray(-16));
      return Buffer.concat([decipher.update(combined.subarray(12, -16)), decipher.final()]);
    },
  };
}

async function fixture(t, overrides = {}) {
  let accepted = 0;
  let receivedBytes = 0;
  const workers = new Set();
  const worker = net.createServer((socket) => {
    accepted++;
    workers.add(socket);
    socket.on('error', () => {});
    socket.on('data', (data) => { receivedBytes += data.length; });
    socket.once('close', () => workers.delete(socket));
    socket.pipe(socket);
  });
  await new Promise((resolve) => worker.listen(0, '127.0.0.1', resolve));
  t.after(async () => {
    for (const socket of workers) socket.destroy();
    await new Promise((resolve) => worker.close(resolve));
  });
  const transport = await createGuestTransport({
    bindHost: '127.0.0.1', workerPort: worker.address().port, hostNodeId, secret,
    heartbeatMs: 20, timeoutMs: 250, ...overrides,
  });
  t.after(() => transport.close());
  return { transport, workers, accepted: () => accepted, receivedBytes: () => receivedBytes };
}

test('rejects an unpinned identity and a wrong proof before opening local RPC', testOptions, async (t) => {
  const { transport, accepted } = await fixture(t);
  const wrongIdentity = await beginHandshake(transport.port, 2, 'x'.repeat(Buffer.byteLength(hostNodeId)));
  await assert.rejects(wrongIdentity.read(1));
  const wrongProof = await beginHandshake(transport.port, 2);
  const challenge = await wrongProof.read(49);
  assert.equal(challenge[0], 1);
  wrongProof.socket.write(proof(Buffer.alloc(32), challenge.subarray(1, 17), wrongProof.nonceA, 'I'));
  await assert.rejects(wrongProof.read(1));
  assert.equal(accepted(), 0);
});

test('authenticates control, forwards multiple encrypted streams, and closes workers on control disconnect', testOptions, async (t) => {
  const { transport, accepted, workers } = await fixture(t, { timeoutMs: 1500 });
  const control = await connect(transport.port, 1);
  assert.equal((await control.receive()).length, 0);
  control.send(Buffer.alloc(0));
  const [first, second] = await Promise.all([connect(transport.port, 2), connect(transport.port, 2)]);
  const payload = randomBytes(600 * 1024);
  first.send(payload);
  second.send(Buffer.from('independent session'));
  assert.equal((await second.receive()).toString(), 'independent session');
  const received = [];
  let length = 0;
  while (length < payload.length) {
    const frame = await first.receive();
    received.push(frame);
    length += frame.length;
  }
  assert.deepEqual(Buffer.concat(received), payload);
  assert.equal(accepted(), 2);

  const workerClosures = [...workers].map((socket) => once(socket, 'close'));
  control.socket.destroy();
  await Promise.all([assert.rejects(first.receive()), assert.rejects(second.receive()), ...workerClosures]);
  assert.equal(workers.size, 0);
});

test('requires a live control connection and expires an idle control lease', testOptions, async (t) => {
  const { transport, accepted } = await fixture(t, { timeoutMs: 100 });
  const unleased = await connect(transport.port, 2);
  await assert.rejects(unleased.receive());
  assert.equal(accepted(), 0);

  const control = await connect(transport.port, 1);
  assert.equal((await control.receive()).length, 0);
  await assert.rejects(async () => {
    while (true) await control.receive();
  });
  const revived = await connect(transport.port, 1);
  assert.equal((await revived.receive()).length, 0);
  revived.socket.destroy();
});

test('rejects tampered frames and oversized lengths without forwarding data', testOptions, async (t) => {
  const { transport, receivedBytes } = await fixture(t, { timeoutMs: 1500 });
  const control = await connect(transport.port, 1);
  assert.equal((await control.receive()).length, 0);
  const tampered = await connect(transport.port, 2);
  tampered.send(Buffer.from('must never reach RPC'), true);
  await assert.rejects(tampered.receive());
  const oversized = await connect(transport.port, 2);
  const size = Buffer.alloc(4);
  size.writeUInt32BE(4 * 1024 * 1024 + 1);
  oversized.socket.write(size);
  await assert.rejects(oversized.receive());
  assert.equal(receivedBytes(), 0);
  await Promise.all([transport.close(), transport.close()]);
});

// MARK: Memory channel: the paired host asks how much memory this computer has free.

const sample = { totalBytes: 16 * GiB, availableBytes: 9 * GiB, rpcServerRSS: 3 * GiB, leasedBytes: 6 * GiB };

async function ask(port, request = { bt: 'mem?', id: 7 }) {
  const host = await connect(port, 3);
  host.send(Buffer.from(typeof request === 'string' ? request : JSON.stringify(request)));
  return host;
}

test('answers a paired host\'s memory request with the four numbers, and nothing else', testOptions, async (t) => {
  let asked = 0;
  const { transport } = await fixture(t, { memoryReport: () => { asked++; return sample; } });
  const host = await ask(transport.port);
  const answer = JSON.parse((await host.receive()).toString());
  assert.deepEqual(answer, { bt: 'mem', id: 7, total: 16 * GiB, available: 9 * GiB, rss: 3 * GiB, leased: 6 * GiB });
  assert.equal(asked, 1);
  // One answer, then the connection is closed by the guest.
  await assert.rejects(host.receive());
});

test('a memory request does not disturb a live control lease or the worker', testOptions, async (t) => {
  const { transport, accepted } = await fixture(t, { memoryReport: () => sample, timeoutMs: 2000 });
  const control = await connect(transport.port, 1);
  const host = await ask(transport.port, { bt: 'mem?', id: 1 });
  assert.equal(JSON.parse((await host.receive()).toString()).id, 1);
  const beat = await control.receive();                 // the control channel is still beating
  assert.equal(beat.length, 0);
  assert.equal(accepted(), 0);                          // the worker never saw the memory connection
  control.socket.destroy();
});

test('refuses the memory channel without the pairing secret and never reads memory for it', testOptions, async (t) => {
  let asked = 0;
  const { transport } = await fixture(t, { memoryReport: () => { asked++; return sample; } });
  const wrongIdentity = await beginHandshake(transport.port, 3, 'x'.repeat(Buffer.byteLength(hostNodeId)));
  await assert.rejects(wrongIdentity.read(1));
  const wrongProof = await beginHandshake(transport.port, 3);
  const challenge = await wrongProof.read(49);
  wrongProof.socket.write(proof(Buffer.alloc(32), challenge.subarray(1, 17), wrongProof.nonceA, 'I'));
  await assert.rejects(wrongProof.read(1));
  assert.equal(asked, 0);
});

test('an older guest without the memory channel rejects it and keeps serving control', testOptions, async (t) => {
  const { transport } = await fixture(t, { timeoutMs: 2000 });      // no memoryReport: the pre-existing behaviour
  const refused = await beginHandshake(transport.port, 3);
  await assert.rejects(refused.read(1));
  const control = await connect(transport.port, 1);                  // the lease was never taken or harmed
  assert.equal((await control.receive()).length, 0);
  control.socket.destroy();
});

test('says nothing when memory cannot be read, or the request is not a memory request', testOptions, async (t) => {
  for (const [report, request] of [
    [() => null, { bt: 'mem?', id: 1 }],
    [() => { throw new Error('no /proc'); }, { bt: 'mem?', id: 1 }],
    [() => ({ ...sample, availableBytes: -1 }), { bt: 'mem?', id: 1 }],
    [() => ({ ...sample, totalBytes: 0 }), { bt: 'mem?', id: 1 }],
    [() => ({ ...sample, rpcServerRSS: 1.5 }), { bt: 'mem?', id: 1 }],
    [() => sample, 'not json'],
    [() => sample, { bt: 'other', id: 1 }],
    [() => sample, { bt: 'mem?', id: 'seven' }],
    [() => sample, { bt: 'mem?', id: 1, pad: 'x'.repeat(5000) }],
  ]) {
    const { transport } = await fixture(t, { memoryReport: report });
    const host = await ask(transport.port, request);
    await assert.rejects(host.receive(), undefined, JSON.stringify(request).slice(0, 40));
  }
});

test('a silent paired host cannot hold the memory channel open', testOptions, async (t) => {
  const { transport } = await fixture(t, { memoryReport: () => sample, timeoutMs: 150 });
  const host = await connect(transport.port, 3);
  await assert.rejects(host.receive());
});

test('rejects an invalid memory reader', testOptions, async () => {
  await assert.rejects(createGuestTransport({ bindHost: '127.0.0.1', workerPort: 9, hostNodeId, secret, memoryReport: 'yes' }), TypeError);
});
