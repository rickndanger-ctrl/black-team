import React, {useEffect, useState} from 'react';
import {native} from './desktop.mjs';
import Icon from './Icons.jsx';

// The agents found on this computer, each one step from opening with the model in use.
export default function Harnesses({status, busy, onAction, onChat, onSettings}) {
  const [found, setFound] = useState(null);
  useEffect(() => {
    let active = true;
    native('installed-discover').then(value => {if (active) setFound(value);}).catch(() => {if (active) setFound({apps: [], terminals: []});});
    return () => {active = false;};
  }, []);
  const saved = status.integrations?.harnesses || [];
  const model = status.config?.model?.name || 'your model';
  const ready = status.setupComplete;
  const working = busy || status.runtime?.busy;
  const presets = [['claude', 'Claude Code (Local)'], ['codex', 'Codex (Local)'], ['dsh', 'DeepSeek (Local)']];
  const apps = (found?.apps || []).filter(app => app.preset && presets.some(([id]) => id === app.id));
  const savedFor = app => saved.find(item => item.id === app.id && item.preset === app.id);
  const own = saved.filter(item => !apps.some(app => savedFor(app) === item));
  const open = item => onAction('harness-launch', {id: item.id}, `${item.name} opened with ${model}.`);
  return <section className="local-model-panel harnesses">
    <span className="eyebrow">AGENTS & APPS</span><h2>Choose how you work</h2>
    <p>Black Team Chat and Code are built in. The agents found on this computer are listed here: connect one once, then open it any time with the model you are using.</p>
    <ul>
      <li><div><strong>Black Team</strong><span>Built in. Edits files, runs commands, shows every change.</span></div><button className="primary" disabled={busy || !ready} onClick={() => onChat('agent')}><Icon name="terminal" size={16}/>Open Code</button></li>
      {presets.map(([id, name]) => {const app = apps.find(entry => entry.id === id); const item = app && savedFor(app); return <li key={id}>
        <div><strong>{name}</strong><span>{!app ? 'Not installed.' : item ? (item.preset ? `Connected. Opens in a terminal using ${model}.` : 'Connected. Opens in a terminal with its own settings.') : app.preset ? 'Found on this computer. Connect it to use your local model.' : 'Found on this computer. Uses its own model settings.'}</span></div>
        {!app ? null : item ? <button className="secondary" disabled={working || !ready} onClick={() => open(item)}>Open</button> : <button className="secondary" disabled={working} onClick={() => onAction('harness-connect', {id: app.id}, `${app.name} connected. Open it from here any time.`)}>Connect</button>}
      </li>;})}

    </ul>
    {!ready && <p className="inline-note">Set up a local model to open these.</p>}
    <small>Each agent opens in its own terminal and keeps its own history; its work is not mirrored to your phone. Keep Black Team open while one uses a model Black Team started.</small>
  </section>;
}
