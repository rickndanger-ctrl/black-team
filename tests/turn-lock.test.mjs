import {test} from 'node:test';
import assert from 'node:assert/strict';
import {turnLockReason} from '../src/turnLock.mjs';

test('nothing holds the mode buttons when no reply, request or task is going', () => {
  assert.equal(turnLockReason({}), '');
  assert.equal(turnLockReason({job: {state: 'done'}}), '');
});
test('each thing that holds them is named in plain words, and the button comes back when it clears', () => {
  assert.match(turnLockReason({sending: true}), /finishing the last reply/);
  assert.match(turnLockReason({pendingRequest: {id: 1}}), /still being sent/);
  assert.match(turnLockReason({job: {state: 'running'}, sending: true}), /task is still running/);
  assert.equal(turnLockReason({sending: false, pendingRequest: null, job: {state: 'done'}}), '');
});
