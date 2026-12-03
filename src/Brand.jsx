import React from 'react';

function TerminalMark() {
  return <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round">
    <path d="m5 7 5 5-5 5" />
    <path d="M13 17h6" />
  </svg>;
}

// Flat monochrome mark and clean type. No artwork, no fog, no glow.
export default function Brand({caption = 'LOCAL. PRIVATE. UNTRACKED.'}) {
  return <div className="brand black-team-brand">
    <div className="brand-lockup">
      <span className="brand-mark"><TerminalMark /></span>
      <span className="brand-wordmark-text">BLACK TEAM</span>
    </div>
    <span className="brand-caption">{caption}</span>
  </div>;
}
