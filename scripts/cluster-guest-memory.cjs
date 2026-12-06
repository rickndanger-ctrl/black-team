'use strict';

const fs = require('node:fs');
const path = require('node:path');

// What this computer tells its paired host about its memory: the numbers the guest's own pressure watch uses
// (MemTotal and MemAvailable from /proc/meminfo) plus the RPC worker's resident size (VmRSS from /proc/<pid>/status) and what
// it agreed to lend. `procRoot` is injectable so tests read fixture files. Returns null when any of it cannot be read; the guest
// then answers nothing, and the host treats it as an unreadable guest rather than trusting a guess.

const KIB = 1024;

function kibibytes(text, key) {
  const match = new RegExp('^' + key + ':\\s+(\\d+) kB\\s*$', 'm').exec(text);
  if (!match) return null;
  const value = Number(match[1]);
  return Number.isSafeInteger(value) ? value : null;
}

function readFile(file) {
  try { return fs.readFileSync(file, 'utf8'); } catch { return null; }
}

function readMemoryReport({ procRoot = '/proc', workerPid, leasedBytes }) {
  if (!Number.isInteger(workerPid) || workerPid < 1 || !Number.isSafeInteger(leasedBytes) || leasedBytes < 0) return null;
  const meminfo = readFile(path.join(procRoot, 'meminfo'));
  const status = readFile(path.join(procRoot, String(workerPid), 'status'));
  if (meminfo === null || status === null) return null;
  const total = kibibytes(meminfo, 'MemTotal'), available = kibibytes(meminfo, 'MemAvailable'), rss = kibibytes(status, 'VmRSS');
  if (total === null || available === null || rss === null || total <= 0) return null;
  return { totalBytes: total * KIB, availableBytes: available * KIB, rpcServerRSS: rss * KIB, leasedBytes };
}

module.exports = { readMemoryReport };
