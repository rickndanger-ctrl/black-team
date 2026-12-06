import React, {useEffect, useId, useState, useSyncExternalStore} from 'react';

const sources = new WeakMap();
const emptySource = {get: () => null, subscribe: () => () => {}};

function statusSource(guest) {
  if (!guest) return emptySource;
  if (sources.has(guest)) return sources.get(guest);

  let status = null;
  let request = null;
  const listeners = new Set();
  const source = {
    get: () => status,
    subscribe(listener) {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    publish(next) {
      status = next;
      listeners.forEach(listener => listener());
    },
    refresh() {
      if (!request) {
        const before = status;
        request = guest.status().then(next => {
          if (status === before) source.publish(next);
        }).finally(() => {request = null;});
      }
      return request;
    },
  };
  sources.set(guest, source);
  return source;
}

function budgetGiB(mib) {
  return (mib / 1024).toLocaleString(undefined, {minimumFractionDigits: 1});
}

export function ClusterLendingIndicator({guest, onOpen}) {
  const source = statusSource(guest);
  const status = useSyncExternalStore(source.subscribe, source.get, source.get);

  useEffect(() => {
    if (!guest) return;
    const refresh = () => {source.refresh().catch(() => {});};
    refresh();
    window.addEventListener('focus', refresh);
    return () => window.removeEventListener('focus', refresh);
  }, [guest, source]);

  if (!status?.active) return null;
  const label = status.ready ? `Lending ${budgetGiB(status.budgetMiB)} GiB` : 'Starting lending';
  return <button type="button" className="cluster-lending-indicator" onClick={onOpen}
    aria-label={`${label}. Manage Instant Cluster`}>
    <i aria-hidden="true"/>{label}
  </button>;
}

// The same three zones as the Mac guest's lend slider (InstantClusterPanel.swift): how far up this
// computer's safe range the chosen amount sits.
export function lendZone(budgetMiB, maximumMiB) {
  const fraction = maximumMiB > 0 ? Math.min(1, budgetMiB / maximumMiB) : 0;
  if (fraction <= 0.45) return {key: 'safe', badge: 'Safe & Smooth', hint: 'Plenty of breathing room. This computer stays completely smooth.'};
  if (fraction <= 0.75) return {key: 'optimal', badge: 'Optimal Sweet Spot', hint: 'Best balance of model speed and everyday stability.'};
  return {key: 'pushing', badge: 'Pushing It \u2014 Faster, Might Slow Apps', hint: 'Gives the Host more memory, but heavy browser tabs or apps may stutter.'};
}

function guestError(cause) {
  return String(cause?.message || 'Black Team could not complete the cluster action.')
    .replace(/^Error invoking remote method '[^']+':\s*(?:Error:\s*)?/, '');
}

function lendingState(status) {
  if (!status) return ['Status unavailable', 'Refresh to check the cluster helper.'];
  if (status.active && status.ready) return ['Available to the host', 'The host can select this computer when it starts its cluster.'];
  if (status.active) return ['Starting lending', 'The helper is preparing its network advertisement.'];
  if (status.paired) return ['Disconnected · Standalone Mode', `Paired with ${status.hostName || 'your Mac'}. Start lending when you want to join its cluster.`];
  return ['Disconnected · Standalone Mode', 'Pair with a Mac to lend CPU memory.'];
}

export default function ClusterGuest({guest, memoryBytes}) {
  const heading = useId();
  const source = statusSource(guest);
  const status = useSyncExternalStore(source.subscribe, source.get, source.get);
  const [pending, setPending] = useState('Checking lending status…');
  const [error, setError] = useState('');
  const [hosts, setHosts] = useState(null);
  const [selected, setSelected] = useState('');
  const [code, setCode] = useState('');
  const [sshTarget, setSshTarget] = useState('');
  const [draftMiB, setDraftMiB] = useState(null);

  useEffect(() => {
    let current = true;
    source.refresh().catch(cause => {
      if (current) setError(guestError(cause));
    }).finally(() => {
      if (current) setPending('');
    });
    return () => { current = false; };
  }, [source]);

  async function run(progress, work) {
    if (pending) return;
    setPending(progress);
    setError('');
    try { await work(); }
    catch (cause) { setError(guestError(cause)); }
    finally { setPending(''); }
  }

  function discover() {
    return run('Looking for Macs…', async () => {
      setCode('');
      const found = await guest.discover();
      setHosts(found);
      setSelected(found.some(host => host.id === selected) ? selected : found[0]?.id || '');
    });
  }

  function pair(event) {
    event.preventDefault();
    if (!selected || !/^[0-9]{6}$/.test(code)) return;
    return run('Pairing…', async () => {
      setCode('');
      const next = await guest.pair(selected, code, sshTarget.trim());
      source.publish({...source.get(), ...next});
      setHosts(null);
      setSelected('');
      setSshTarget('');
      await source.refresh();
    });
  }

  const busy = Boolean(pending);
  const savedMiB = status?.budgetMiB || 0;
  const limits = status?.limits;
  const maximumMiB = limits?.maximumMiB || 0;
  // The amount is fixed while lending; the slider is a draft until Lock In & Lend saves it.
  const adjustable = Boolean(status && !status.active && maximumMiB >= 512);
  const budgetMiB = adjustable && draftMiB != null ? Math.min(draftMiB, maximumMiB) : savedMiB;
  const budget = budgetGiB(budgetMiB);
  const contribution = memoryBytes > 0 ? Math.min(100, budgetMiB * 1024 ** 2 / memoryBytes * 100) : 0;
  const zone = lendZone(budgetMiB, maximumMiB);

  function lockInAndLend() {
    return run('Starting lending…', async () => {
      if (budgetMiB !== savedMiB) source.publish(await guest.setBudget(budgetMiB));
      source.publish(await guest.setLending(true));
      setDraftMiB(null);
    });
  }
  const [state, description] = lendingState(status);

  return <section className="mac-cluster" aria-labelledby={heading}>
    <div className="mac-cluster-heading">
      <div><span className="eyebrow">Instant Cluster</span><h2 id={heading}>How Instant Cluster works</h2></div>
      <button type="button" className="secondary" disabled={busy}
        onClick={() => run('Checking lending status…', source.refresh)}>Refresh status</button>
    </div>
    <p className="mac-cluster-intro">Lend unused CPU memory to a paired Black Team Mac, so its cluster can run a model too big for one device.</p>
    <div className="mac-cluster-status" data-ready={Boolean(status?.active && status.ready)}>
      <i aria-hidden="true"/>
      <div role="status">
        <strong>{pending || state}</strong>
        {!pending && <p>{description}</p>}
      </div>
      {status?.active && <button type="button" className="danger" disabled={busy}
        onClick={() => run('Stopping lending…', async () => source.publish(await guest.setLending(false)))}>
        Stop Lending &amp; Reclaim RAM
      </button>}
    </div>
    {budgetMiB > 0 && <div className="mac-cluster-budget">
      <span className="eyebrow">Lend memory</span>
      <div className="mac-cluster-budget-card">
        <div className="mac-cluster-lend-row"><span>{status?.active ? 'Lending' : 'Lend up to'}</span><strong>{budget} GiB</strong></div>
        {maximumMiB >= 512 ? <>
          <input type="range" className="mac-cluster-slider" min={512} max={maximumMiB} step={512} value={budgetMiB}
            disabled={busy || !adjustable} aria-label="CPU memory to lend, in MiB"
            aria-valuetext={`${budget} GiB, ${zone.badge}`}
            onChange={event => setDraftMiB(Number(event.target.value))}/>
          <div className="mac-cluster-ticks" aria-hidden="true"><span>Safe</span><span>Optimal</span><span>Pushing it</span></div>
          <div className="mac-cluster-zone" data-zone={zone.key}><b>{zone.badge}</b><span>{zone.hint}</span></div>
          <span>{budgetGiB(limits.reserveMiB)} GiB strictly reserved for this computer.
            {status?.active ? ' Stop lending to change the amount.' : ''}</span>
        </> : <>
          {contribution > 0 && <div className="mac-cluster-meter" aria-hidden="true"><span style={{width: `${contribution}%`}}/></div>}
          <span>CPU memory this computer can lend</span>
        </>}
      </div>
    </div>}
    {error && <p className="notice error" role="alert">{error}</p>}
    {status?.detail && <p className="mac-cluster-detail">{status.detail}</p>}
    {status && <div className="mac-cluster-guest">
      <h3>Lend RAM (Guest)</h3>
      {status.paired ? <>
        {!status.runtimeInstalled && !status.active && <p className="mac-cluster-intro">Install the matching llama.cpp worker to start lending.</p>}
        {!status.active && <div className="mac-cluster-actions"><button type="button" className="primary"
          disabled={busy || !status.runtimeInstalled}
          onClick={lockInAndLend}>
          Lock In &amp; Lend
        </button></div>}
      </> : <>
        <p className="mac-cluster-intro">On the host Mac, open <strong>Models → Instant Cluster → Introduce Device</strong>.</p>
        <button type="button" className="secondary" disabled={busy} onClick={discover}>Find hosts</button>
        {hosts?.length === 0 && <p className="mac-cluster-detail">No Macs are currently waiting to pair.</p>}
        {hosts?.length > 0 && <form onSubmit={pair}>
          <div className="mac-cluster-fields">
            <label className="form-field">Host Mac
              <select value={selected} disabled={busy} onChange={event => { setSelected(event.target.value); setCode(''); }}>
                {hosts.map(host => <option key={host.id} value={host.id}>{host.name} · {host.host}</option>)}
              </select>
            </label>
            <label className="form-field">Pairing code
              <input type="password" inputMode="numeric" autoComplete="off" required pattern="[0-9]{6}"
                maxLength={6} value={code} disabled={busy}
                onChange={event => setCode(event.target.value.replace(/[^0-9]/g, ''))}/>
            </label>
            <label className="form-field">SSH alias (optional)
              <input type="text" autoComplete="off" spellCheck={false} maxLength={64} value={sshTarget} disabled={busy}
                onChange={event => setSshTarget(event.target.value)}/>
              <small>Use an alias already configured on this computer for SSH pairing.</small>
            </label>
          </div>
          <div className="mac-cluster-actions">
            <button type="submit" className="primary" disabled={busy || !selected || !/^[0-9]{6}$/.test(code)}>Pair with Mac</button>
          </div>
        </form>}
      </>}
    </div>}
  </section>;
}
