import React, {useEffect, useId, useRef, useState} from 'react';
import ClusterGuest from './ClusterGuest.jsx';
import FindModels from './FindModels.jsx';
import GetModel from './GetModel.jsx';
import Icon from './Icons.jsx';
import ModelSetup from './ModelSetup.jsx';
import {ModelList} from './Models.jsx';
import './mac-models.css';

function runtimeState(model, runtime) {
  if (!model.active) return 'Off';
  if (runtime.ready) return 'Ready';
  if (runtime.state === 'starting') return 'Starting';
  return runtime.state === 'error' ? 'Error' : 'Off';
}

function ModelCard({model, runtime, disabled, onSwitch}) {
  const state = runtimeState(model, runtime);
  const type = model.source === 'server' ? 'Local server' : 'Model file';
  const context = Number(model.context);
  const detail = context > 0 ? `${type} · ${context.toLocaleString()} tokens` : type;

  return <button type="button" className="mac-model-choice" aria-pressed={Boolean(model.active)}
    disabled={disabled} onClick={() => {if (!model.active) onSwitch(model.key);}}>
    <span className="mac-model-initial" aria-hidden="true">{Array.from(model.name || '?')[0].toUpperCase()}</span>
    <span className="mac-model-copy">
      <strong>{model.name}</strong>
      <small>{detail}</small>
    </span>
    <span className="mac-model-state" data-state={state.toLowerCase()}>{state}</span>
    <span className="mac-model-selected" aria-hidden="true">{model.active && <Icon name="check" size={11}/>}</span>
  </button>;
}

function ModelServer({model, runtime, busy, onAction}) {
  const state = runtimeState(model, runtime);
  const running = state === 'Ready' || state === 'Starting';
  const detail = state === 'Starting' ? 'Loading the model into memory…'
    : running ? (runtime.busy ? 'Working on a request' : 'Online and ready for requests')
      : 'Start it here, or launch a harness to start automatically.';

  return <div className="mac-model-server">
    <Icon name="power" size={17}/>
    <div className="mac-model-copy"><strong>{model.name} server</strong><small>{detail}</small></div>
    <button type="button" role="switch" className="mac-model-switch" aria-checked={running}
      aria-label={`${model.name} server`} title={running ? 'Stop model server' : 'Start model server'}
      disabled={busy || Boolean(runtime.busy)} onClick={() => onAction(running ? 'runtime-stop' : 'runtime-start', {})}>
      <span aria-hidden="true"/>
    </button>
  </div>;
}

function Configurations({children, onClose}) {
  const dialog = useRef(null);
  const heading = useId();
  useEffect(() => {
    const element = dialog.current;
    if (!element.open) element.showModal();
  }, []);

  return <dialog ref={dialog} className="mac-model-config" aria-labelledby={heading} onClose={onClose}>
    <div className="mac-model-config-heading">
      <h2 id={heading}>Available configurations</h2>
      <button type="button" className="secondary" onClick={() => dialog.current.close()}>Done</button>
    </div>
    <div className="mac-model-config-body">{children}</div>
  </dialog>;
}

export default function ModelsPage({status, busy, onAction, onChat, onSwitch, onForget, onSave, guest}) {
  const [configuring, setConfiguring] = useState(false);
  const heading = useId();
  const models = (status.models || []).filter(model => model.kind !== 'cloud');
  const active = models.find(model => model.active);
  const runtime = status.runtime || {};
  const working = Boolean(runtime.busy);
  const disabled = busy || working || status.optimize?.running;

  const openConfigurations = () => setConfiguring(true);
  const saved = <ModelList key="saved" models={models} busy={busy} working={working}
    onSwitch={onSwitch} onForget={onForget} optimize={status.optimize}
    onOptimize={key => onAction('optimize-start', {key})} onCancelOptimize={() => onAction('optimize-cancel')}/>;
  const found = <FindModels key="found" busy={busy} onAction={onAction}/>;
  const downloads = <GetModel key="downloads" status={status} onChat={onChat}/>;
  const setup = <ModelSetup key="setup" status={status} settings busy={busy} onAction={onAction} onSave={onSave}/>;
  const cluster = guest && <ClusterGuest key="cluster" guest={guest} memoryBytes={status.hardware?.memory?.total}/>;

  return <div className="mac-models-page">
    <section className="mac-model-selection" aria-labelledby={heading}>
      <div className="mac-model-selection-heading">
        <h2 id={heading}>Select your model</h2>
        <button type="button" className="secondary" onClick={openConfigurations}>Available configurations</button>
      </div>
      {models.length > 0 && <div className="mac-model-choices">
        {models.map(model => <ModelCard key={model.key} model={model} runtime={runtime} disabled={disabled} onSwitch={onSwitch}/>)}
      </div>}
      {active && <ModelServer model={active} runtime={runtime} busy={busy || status.optimize?.running} onAction={onAction}/>}
    </section>
    {models.length > 0 ? [cluster, saved, found, downloads, setup] : [downloads, found, cluster, setup]}
    {configuring && <Configurations onClose={() => setConfiguring(false)}>{saved}{found}{setup}</Configurations>}
  </div>;
}
