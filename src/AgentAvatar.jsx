import React from 'react';

function TerminalMark() {
  return <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round">
    <path d="m5 7 5 5-5 5" />
    <path d="M13 17h6" />
  </svg>;
}

export default function AgentAvatar({active = false, large = false}) {
  return <span className={`agent-avatar${active ? ' is-active' : ''}${large ? ' is-large' : ''}`} aria-hidden="true">
    <TerminalMark />
  </span>;
}
