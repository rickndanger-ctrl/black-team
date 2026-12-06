// Why the mode buttons (Chat / Code / Agent) and "New conversation" are switched off, in plain words.
// Returns '' when nothing holds them. The buttons read this, so they come back by themselves when it clears.
export function turnLockReason({sending = false, pendingRequest = null, job = null} = {}) {
  if (job?.state === 'running') return 'A task is still running. This comes back when it finishes or you stop it.';
  if (pendingRequest) return 'Your last message is still being sent. This comes back when it arrives.';
  if (sending) return 'Black Team is finishing the last reply. This comes back in a moment.';
  return '';
}
