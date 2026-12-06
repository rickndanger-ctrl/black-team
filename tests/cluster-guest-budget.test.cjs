'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {lendLimits, validBudget} = require('../scripts/cluster-guest.cjs');

test('a Linux guest gets the same reserve, default and ceiling as a Mac guest of that size', () => {
  // The figures SafeLendCalculator.swift is tested against (ClusterTests.testSafeLend), in MiB.
  assert.deepEqual(lendLimits(8192), {totalMiB: 8192, reserveMiB: 4608, defaultMiB: 2560, maximumMiB: 3072});
  assert.deepEqual(lendLimits(16384), {totalMiB: 16384, reserveMiB: 5632, defaultMiB: 7168, maximumMiB: 10752});
  for (const size of [32768, 49152]) {
    const limits = lendLimits(size);
    assert.equal(limits.reserveMiB, 6144);
    assert.equal(limits.maximumMiB, size * 3 / 4);
    assert.equal(limits.maximumMiB % 512, 0);
  }
  // The 48 GB Dell: 20 GiB is inside its range, and the ceiling leaves the reserve free.
  const dell = lendLimits(47763);
  assert.equal(dell.maximumMiB, 35328);
  assert.ok(dell.totalMiB - dell.maximumMiB >= dell.reserveMiB);
  assert.equal(validBudget(20480, dell), true);
  assert.equal(lendLimits(4096).maximumMiB, 0);
  assert.equal(lendLimits(Number.NaN).maximumMiB, 0);
});

test('only whole half-GiB steps inside the ceiling can be chosen', () => {
  const limits = lendLimits(47763);
  for (const good of [512, 4096, 20480, limits.maximumMiB]) assert.equal(validBudget(good, limits), true, String(good));
  for (const bad of [0, -512, 256, 20481, 20480.5, limits.maximumMiB + 512, '20480', null, undefined, Number.NaN, Infinity]) {
    assert.equal(validBudget(bad, limits), false, String(bad));
  }
  assert.equal(validBudget(512, lendLimits(4096)), false);
});

test('the service ceiling follows the chosen amount and never uses swap', () => {
  const unit = fs.readFileSync(path.join(__dirname, '../scripts/cluster-guest-unit.service'), 'utf8');
  assert.match(unit, /^MemoryMax=@MEMORY_MAX@M$/m);
  assert.match(unit, /^MemorySwapMax=0$/m);
  const guest = fs.readFileSync(path.join(__dirname, '../scripts/cluster-guest.cjs'), 'utf8');
  assert.match(guest, /\.replace\('@MEMORY_MAX@', \(\) => String\(budgetMiB \+ 512\)\)/);
  assert.match(guest, /'lend='\+budgetMiB/);
});
