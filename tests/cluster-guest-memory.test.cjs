'use strict';

const test = require('node:test');
const GiB = 1024 ** 3;
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { readMemoryReport } = require('../scripts/cluster-guest-memory.cjs');

// Fixture /proc trees, so the reader runs on any computer.
function proc(t, { meminfo, status, pid = 4242 } = {}) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'black-team-proc-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  if (meminfo !== undefined) fs.writeFileSync(path.join(root, 'meminfo'), meminfo);
  if (status !== undefined) {
    fs.mkdirSync(path.join(root, String(pid)));
    fs.writeFileSync(path.join(root, String(pid), 'status'), status);
  }
  return root;
}

const MEMINFO = 'MemTotal:       16384000 kB\nMemFree:         1000000 kB\nMemAvailable:    9216000 kB\nBuffers:          100000 kB\n';
const STATUS = 'Name:\tggml-rpc-server\nVmPeak:\t 5000000 kB\nVmRSS:\t 3145728 kB\nThreads:\t5\n';

test('reads installed and available memory and the worker size from /proc, in bytes', (t) => {
  const procRoot = proc(t, { meminfo: MEMINFO, status: STATUS });
  assert.deepEqual(readMemoryReport({ procRoot, workerPid: 4242, leasedBytes: 6 * GiB }),
    { totalBytes: 16384000 * 1024, availableBytes: 9216000 * 1024, rpcServerRSS: 3145728 * 1024, leasedBytes: 6 * GiB });
});

test('is null, never a guess, when /proc data is missing or unreadable', (t) => {
  const ok = { workerPid: 4242, leasedBytes: 1 * GiB };
  assert.equal(readMemoryReport({ procRoot: proc(t, { status: STATUS }), ...ok }), null, 'no meminfo');
  assert.equal(readMemoryReport({ procRoot: proc(t, { meminfo: MEMINFO }), ...ok }), null, 'no worker status');
  assert.equal(readMemoryReport({ procRoot: proc(t, { meminfo: MEMINFO, status: STATUS, pid: 1 }), ...ok }), null, 'a different pid');
  assert.equal(readMemoryReport({ procRoot: proc(t, { meminfo: 'MemTotal: 16384000 kB\n', status: STATUS }), ...ok }), null, 'no MemAvailable');
  assert.equal(readMemoryReport({ procRoot: proc(t, { meminfo: 'garbage', status: STATUS }), ...ok }), null, 'garbage meminfo');
  assert.equal(readMemoryReport({ procRoot: proc(t, { meminfo: MEMINFO, status: 'Name:\tx\n' }), ...ok }), null, 'a worker with no VmRSS (a kernel thread)');
  assert.equal(readMemoryReport({ procRoot: proc(t, { meminfo: 'MemTotal: 0 kB\nMemAvailable: 0 kB\n', status: STATUS }), ...ok }), null, 'zero total');
  assert.equal(readMemoryReport({ procRoot: path.join(os.tmpdir(), 'no-such-proc-root'), ...ok }), null, 'no /proc at all');
});

test('refuses bad inputs', (t) => {
  const procRoot = proc(t, { meminfo: MEMINFO, status: STATUS });
  assert.equal(readMemoryReport({ procRoot, workerPid: undefined, leasedBytes: 1 }), null);
  assert.equal(readMemoryReport({ procRoot, workerPid: 0, leasedBytes: 1 }), null);
  assert.equal(readMemoryReport({ procRoot, workerPid: 4242, leasedBytes: -1 }), null);
  assert.equal(readMemoryReport({ procRoot, workerPid: 4242, leasedBytes: 1.5 }), null);
});

test('reads this computer\'s real /proc when there is one', (t) => {
  if (!fs.existsSync('/proc/meminfo')) return t.skip('no /proc here');
  const report = readMemoryReport({ workerPid: process.pid, leasedBytes: 0 });
  assert.ok(report && report.totalBytes > 0 && report.rpcServerRSS > 0);
});
