import React, {useEffect, useRef} from 'react';
import Icon from './Icons.jsx';

const pages = [
  ['conversations', 'chat', 'Chat'],
  ['models', 'chip', 'Models'],
  ['harnesses', 'terminal', 'Harnesses'],
  ['schedules', 'calendar', 'Schedules'],
  ['phone', 'qr', 'Phone QR'],
  ['settings', 'gear', 'Settings']
];

export function CampBrand() {
  return <span className="camp-brand" aria-label="/blackteam"><b>/</b>blackteam</span>;
}

export function CampNavigation({page, navigate, onNew, locked, why}) {
  return <>
    <CampBrand/>
    <div className="nav-label">WORKSPACE</div>
    <nav aria-label="Main navigation">
      {pages.map(([id, icon, label]) => <button key={id}
        className={`nav${page === id ? ' selected' : ''}`} aria-current={page === id ? 'page' : undefined}
        onClick={() => navigate(id)}><Icon name={icon} size={16}/>{label}</button>)}
    </nav>
    <button type="button" className="camp-new" onClick={onNew} disabled={locked} title={locked ? why : undefined}>＋ New conversation</button>
  </>;
}

export function CampToolbar({kind, onMode, locked, why, sidebar, onSidebar, inspector, onInspector, onPhone, onHelp}) {
  return <div className="camp-toolbar" role="toolbar" aria-label="Camp">
    <div className="camp-toolbar-start">
      <button aria-label="Toggle sidebar" title="Toggle sidebar" aria-expanded={sidebar} aria-controls="app-navigation" onClick={onSidebar}><Icon name="sidebar" size={17}/></button>
      {!sidebar && <CampBrand/>}
    </div>
    <div className="camp-modes" role="group" aria-label="Mode">
      {[['chat','Chat'],['agent','Code'],['personal','Agent']].map(([id, label]) =>
        <button key={id} aria-pressed={kind === id} disabled={locked && kind !== id} title={locked && kind !== id ? why : undefined} onClick={() => onMode(id)}>{label}</button>)}
    </div>
    <div className="camp-toolbar-end">
      <button aria-label="Phone QR" title="Phone QR" onClick={onPhone}><Icon name="qr" size={16}/></button>
      <button aria-label="Toggle inspector" title="Toggle inspector" aria-expanded={inspector} onClick={onInspector}><Icon name="inspector" size={17}/></button>
      <button className="camp-help-link" onClick={onHelp}>? Help</button>
    </div>
  </div>;
}

export function CampHelpButton({onClick}) {
  return <button className="camp-help-button" onClick={onClick}><span aria-hidden="true">ⓘ</span> Help me</button>;
}

export function CampHelp({onClose, navigate}) {
  const dialog = useRef(null);
  useEffect(() => {
    const element = dialog.current;
    element.showModal();
    return () => element.close();
  }, []);
  return <dialog className="camp-dialog" ref={dialog} aria-labelledby="camp-help-title" onCancel={onClose}>
    <div className="camp-dialog-title"><h2 id="camp-help-title">Black Team help</h2>
      <button aria-label="Close help" onClick={onClose}><Icon name="close" size={16}/></button></div>
    <p>Use Chat for a conversation, Code for work in a project, or Agent for personal tasks.</p>
    <div className="camp-help-pages">{pages.slice(1).map(([id, icon, label]) =>
      <button key={id} onClick={() => {onClose(); navigate(id);}}><Icon name={icon} size={16}/>{label}<Icon name="arrow" size={14}/></button>)}</div>
  </dialog>;
}

export function CampInspector({status, project, thread, navigate}) {
  const model = status.config?.model;
  return <aside className="camp-inspector" aria-label="Conversation inspector">
    <h2>Inspector</h2>
    <dl>
      <dt>Conversation</dt><dd>{thread?.title || 'New conversation'}</dd>
      <dt>Model</dt><dd>{model?.name || model?.id || 'No model selected'}</dd>
      <dt>Project</dt><dd>{project?.name || 'No project selected'}</dd>
      {model?.context > 0 && <><dt>Context window</dt><dd>{Number(model.context).toLocaleString()} tokens</dd></>}
    </dl>
    <button className="secondary" onClick={() => navigate('models')}>Open Models</button>
  </aside>;
}
