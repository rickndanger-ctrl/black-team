'use strict';

const { createCipheriv, createDecipheriv, createHmac, getCiphers, hkdfSync, randomBytes, timingSafeEqual } = require('node:crypto');
const net = require('node:net');

// Wire format shared with macos/Sources/BlackTeamKit/Cluster/ClusterTunnel.swift.
const CONTROL = 1;
const DATA = 2;
// A short-lived channel on which the paired host asks for this computer's memory and gets one answer. It uses the same pairing
// secret and handshake as the other channels and never touches the control lease. A guest without it rejects the channel byte.
const MEMORY = 3;
const MEMORY_REQUEST_MS = 5000;
const MAX_MEMORY_MESSAGE_BYTES = 4096;
const NONCE_BYTES = 12;
const TAG_BYTES = 16;
const SEALED_OVERHEAD = NONCE_BYTES + TAG_BYTES;
const MAX_FRAME_BYTES = 4 * 1024 * 1024;
const RPC_CHUNK_BYTES = 512 * 1024;
const MAX_CONNECTIONS = 48;
const MAX_HANDSHAKES = 12;
const HANDSHAKES_PER_SECOND = 40;
const MAX_HANDSHAKE_MS = 5000;
const SESSION_INFO = Buffer.from('black-team.cluster-tunnel');
const EMPTY_FRAME = Buffer.alloc(0);

class TunnelReader {
  constructor(socket) {
    this.input = socket[Symbol.asyncIterator]();
    this.buffered = EMPTY_FRAME;
  }

  async exact(size) {
    if (this.buffered.length >= size) {
      const result = this.buffered.subarray(0, size);
      this.buffered = this.buffered.subarray(size);
      return result;
    }
    const result = Buffer.allocUnsafe(size);
    let offset = 0;
    while (offset < size) {
      if (this.buffered.length === 0) {
        const next = await this.input.next();
        if (next.done) throw new Error('Cluster connection closed');
        this.buffered = next.value;
      }
      const take = Math.min(this.buffered.length, size - offset);
      this.buffered.copy(result, offset, 0, take);
      this.buffered = this.buffered.subarray(take);
      offset += take;
    }
    return result;
  }
}

function write(socket, data, timeoutMs) {
  if (socket.destroyed) return Promise.reject(new Error('Cluster connection closed'));
  return new Promise((resolve, reject) => {
    let timer;
    const flushed = socket.write(data, (error) => {
      clearTimeout(timer);
      if (error) reject(error);
      else resolve();
    });
    if (!flushed) timer = setTimeout(() => socket.destroy(new Error('Cluster write timed out')), timeoutMs);
  });
}

function handshakeTag(secret, first, second, role) {
  return createHmac('sha256', secret).update(first).update(second).update(role).digest();
}

async function authenticate(socket, reader, hostId, secret, timeoutMs, allowMemory) {
  const timer = setTimeout(() => socket.destroy(), Math.min(MAX_HANDSHAKE_MS, timeoutMs));
  try {
    const [magic, channel, idSize] = await reader.exact(3);
    if (magic !== 0xc1 || (channel !== CONTROL && channel !== DATA && !(allowMemory && channel === MEMORY)) || idSize !== hostId.length) return null;
    if (!(await reader.exact(idSize)).equals(hostId)) return null;
    const nonceA = await reader.exact(16);
    const nonceB = randomBytes(16);
    const response = Buffer.concat([Buffer.from([1]), nonceB, handshakeTag(secret, nonceA, nonceB, 'R')]);
    await write(socket, response, timeoutMs);
    const proof = await reader.exact(32);
    if (!timingSafeEqual(proof, handshakeTag(secret, nonceB, nonceA, 'I'))) return null;
    const salt = Buffer.concat([nonceA, nonceB]);
    return { channel, key: Buffer.from(hkdfSync('sha256', secret, salt, SESSION_INFO, 32)) };
  } finally {
    clearTimeout(timer);
  }
}

async function receiveFrame(reader, key) {
  const size = (await reader.exact(4)).readUInt32BE();
  if (size < SEALED_OVERHEAD || size > MAX_FRAME_BYTES) throw new Error('Invalid cluster frame size');
  const combined = await reader.exact(size);
  const decipher = createDecipheriv('chacha20-poly1305', key, combined.subarray(0, NONCE_BYTES), { authTagLength: TAG_BYTES });
  decipher.setAuthTag(combined.subarray(-TAG_BYTES));
  // Authentication must complete before any bytes from this frame can reach the worker.
  return Buffer.concat([decipher.update(combined.subarray(NONCE_BYTES, -TAG_BYTES)), decipher.final()]);
}

function sendFrame(socket, key, data, timeoutMs) {
  const nonce = randomBytes(NONCE_BYTES);
  const cipher = createCipheriv('chacha20-poly1305', key, nonce, { authTagLength: TAG_BYTES });
  const body = Buffer.concat([nonce, cipher.update(data), cipher.final(), cipher.getAuthTag()]);
  const header = Buffer.alloc(4);
  header.writeUInt32BE(body.length);
  return write(socket, Buffer.concat([header, body]), timeoutMs);
}

async function receiveControl(lease, reader, key, heartbeatMs, timeoutMs) {
  let lastActivity = performance.now();
  let nextHeartbeat = lastActivity + heartbeatMs;
  let sending = false;
  const timer = setInterval(() => {
    const now = performance.now();
    if (now - lastActivity >= timeoutMs) {
      lease.socket.destroy();
      return;
    }
    if (now < nextHeartbeat || sending) return;
    nextHeartbeat = now + heartbeatMs;
    sending = true;
    sendFrame(lease.socket, key, EMPTY_FRAME, timeoutMs)
      .catch(() => lease.socket.destroy())
      .finally(() => { sending = false; });
  }, Math.min(250, heartbeatMs));
  try {
    while (!lease.socket.destroyed) {
      const heartbeat = await receiveFrame(reader, key);
      if (heartbeat.length !== 0) throw new Error('Invalid cluster heartbeat');
      lastActivity = performance.now();
    }
  } finally {
    clearInterval(timer);
  }
}

// One request, one answer. `report` returns {totalBytes, availableBytes, rpcServerRSS, leasedBytes}, or null when this computer's memory
// cannot be read, in which case nothing is answered (the host sees an unreadable guest).
async function answerMemory(socket, reader, key, report, timeoutMs) {
  const timer = setTimeout(() => socket.destroy(), Math.min(MEMORY_REQUEST_MS, timeoutMs));
  try {
    const frame = await receiveFrame(reader, key);
    if (frame.length === 0 || frame.length > MAX_MEMORY_MESSAGE_BYTES) return;
    let request;
    try { request = JSON.parse(frame.toString('utf8')); } catch { return; }
    if (!request || request.bt !== 'mem?' || !Number.isSafeInteger(request.id) || request.id < 0) return;
    let sample;
    try { sample = await report(); } catch { return; }
    const fields = sample && [sample.totalBytes, sample.availableBytes, sample.rpcServerRSS, sample.leasedBytes];
    if (!fields || !fields.every(Number.isSafeInteger) || sample.totalBytes <= 0 || fields.some(value => value < 0)) return;
    const answer = {bt: 'mem', id: request.id, total: sample.totalBytes, available: sample.availableBytes, rss: sample.rpcServerRSS, leased: sample.leasedBytes};
    await sendFrame(socket, key, Buffer.from(JSON.stringify(answer)), timeoutMs);
  } finally {
    clearTimeout(timer);
  }
}

async function forwardData(socket, reader, key, lease, workerPort, timeoutMs) {
  // The listener is on the cluster network; plain llama.cpp RPC is never forwarded there.
  const backend = net.createConnection({ host: '127.0.0.1', port: workerPort });
  backend.on('error', () => {});
  lease.backends.add(backend);
  const connectTimer = setTimeout(() => backend.destroy(), timeoutMs);
  backend.once('connect', () => clearTimeout(connectTimer));
  try {
    const toWorker = async () => {
      while (!socket.destroyed) {
        const frame = await receiveFrame(reader, key);
        if (frame.length) await write(backend, frame, timeoutMs);
      }
    };
    const toHost = async () => {
      for await (const chunk of backend) {
        for (let offset = 0; offset < chunk.length; offset += RPC_CHUNK_BYTES) {
          await sendFrame(socket, key, chunk.subarray(offset, offset + RPC_CHUNK_BYTES), timeoutMs);
        }
      }
    };
    await Promise.race([toWorker(), toHost()]);
  } finally {
    clearTimeout(connectTimer);
    lease.backends.delete(backend);
    socket.destroy();
    backend.destroy();
  }
}

async function createGuestTransport({ bindHost, port = 0, workerPort, hostNodeId, secret, heartbeatMs = 2000, timeoutMs = 15000, memoryReport }) {
  if (!getCiphers().includes('chacha20-poly1305')) throw new Error('The cluster guest needs a Node.js runtime with ChaCha20-Poly1305 support.');
  if (!net.isIPv4(bindHost)) throw new TypeError('Cluster bind host must be an explicit IPv4 address');
  if (!Number.isInteger(port) || port < 0 || port > 65535 || !Number.isInteger(workerPort) || workerPort < 1 || workerPort > 65535) {
    throw new TypeError('Invalid cluster or loopback RPC port');
  }
  if (typeof hostNodeId !== 'string' || !hostNodeId || Buffer.byteLength(hostNodeId) > 255) {
    throw new TypeError('Invalid pinned cluster host identity');
  }
  if (!(secret instanceof Uint8Array) || secret.byteLength !== 32) throw new TypeError('Cluster secret must contain exactly 32 bytes');
  if (!Number.isInteger(heartbeatMs) || !Number.isInteger(timeoutMs) || heartbeatMs < 10 || timeoutMs <= heartbeatMs || timeoutMs > 2147483647) {
    throw new TypeError('Invalid cluster heartbeat or timeout');
  }

  if (memoryReport !== undefined && typeof memoryReport !== 'function') throw new TypeError('Invalid cluster memory reader');
  const hostId = Buffer.from(hostNodeId);
  const pinnedSecret = Buffer.from(secret);
  const sockets = new Set();
  let handshakes = 0;
  let allowance = HANDSHAKES_PER_SECOND;
  let lastRefill = performance.now();
  let control;
  let closing;

  function closeControl(lease) {
    if (control !== lease) return;
    control = undefined;
    // Also discard pending handshakes so an old data socket cannot join the next lease.
    for (const socket of sockets) socket.destroy();
    for (const backend of lease.backends) backend.destroy();
  }

  async function handle(socket) {
    const reader = new TunnelReader(socket);
    try {
      let handshake;
      try {
        handshake = await authenticate(socket, reader, hostId, pinnedSecret, timeoutMs, !!memoryReport);
      } finally {
        handshakes--;
      }
      if (!handshake || socket.destroyed || closing) return;
      if (handshake.channel === MEMORY) {
        await answerMemory(socket, reader, handshake.key, memoryReport, timeoutMs);
        return;
      }
      if (handshake.channel === DATA) {
        if (control && !control.socket.destroyed) await forwardData(socket, reader, handshake.key, control, workerPort, timeoutMs);
        return;
      }
      if (control) return;
      const lease = { socket, backends: new Set() };
      control = lease;
      try {
        await receiveControl(lease, reader, handshake.key, heartbeatMs, timeoutMs);
      } finally {
        closeControl(lease);
      }
    } catch {
      // Fail closed. Malformed traffic and network errors belong to this connection alone.
    } finally {
      socket.destroy();
    }
  }

  const listener = net.createServer({ highWaterMark: 64 * 1024 }, (socket) => {
    const now = performance.now();
    allowance = Math.min(HANDSHAKES_PER_SECOND, allowance + (now - lastRefill) * HANDSHAKES_PER_SECOND / 1000);
    lastRefill = now;
    if (closing || sockets.size >= MAX_CONNECTIONS || handshakes >= MAX_HANDSHAKES || allowance < 1) {
      socket.destroy();
      return;
    }
    allowance--;
    handshakes++;
    sockets.add(socket);
    socket.setNoDelay(true);
    socket.on('error', () => {});
    socket.once('close', () => sockets.delete(socket));
    void handle(socket);
  });

  function close() {
    if (closing) return closing;
    closing = new Promise((resolve) => listener.close(() => resolve()));
    if (control) closeControl(control);
    for (const socket of sockets) socket.destroy();
    pinnedSecret.fill(0);
    return closing;
  }

  await new Promise((resolve, reject) => {
    listener.once('error', reject);
    listener.listen({ host: bindHost, port, backlog: MAX_CONNECTIONS }, () => {
      listener.removeListener('error', reject);
      listener.on('error', close);
      resolve();
    });
  });
  return { port: listener.address().port, close };
}

module.exports = { createGuestTransport };
