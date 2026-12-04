import React, {useEffect, useId, useState} from 'react';

function guestError(cause) {
  return String(cause?.message || 'Black Team could not complete the cluster action.')
    .replace(/^Error invoking remote method '[^']+':\s*(?:Error:\s*)?/, '');
}

function lendingState(status) {
  if (!status) return 'Lending status is unavailable.';
  if (!status.paired) return 'Pair with a Mac to lend CPU memory.';
  if (status.active && status.ready) return 'Available for the host to select.';
  if (status.active) return 'Lending is enabled. The helper is preparing its advertisement.';
  return 'Lending is off.';
}

export default function ClusterGuest({guest}) {
  const heading = useId();
  const [status, setStatus] = useState(null);
  const [pending, setPending] = useState('Checking lending status…');
  const [error, setError] = useState('');
  const [hosts, setHosts] = useState(null);
  const [selected, setSelected] = useState('');
  const [code, setCode] = useState('');
  const [sshTarget, setSshTarget] = useState('');

  useEffect(() => {
    let current = true;
    guest.status().then(next => {
      if (current) setStatus(next);
    }).catch(cause => {
      if (current) setError(guestError(cause));
    }).finally(() => {
      if (current) setPending('');
    });
    return () => { current = false; };
  }, [guest]);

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
      setStatus(previous => ({...previous, ...next}));
      setHosts(null);
      setSelected('');
      setSshTarget('');
      setStatus(await guest.status());
    });
  }

  const busy = Boolean(pending);
  const budget = status?.budgetMiB > 0 ? `${(status.budgetMiB / 1024).toLocaleString()} GiB CPU memory` : '';
  return <section className="model-list" aria-labelledby={heading}>
    <div className="panel-heading">
      <h2 id={heading}>Instant Cluster</h2>
      <button type="button" className="secondary" disabled={busy}
        onClick={() => run('Checking lending status…', async () => setStatus(await guest.status()))}>Refresh status</button>
    </div>
    <p className="section-intro" role="status">{pending || lendingState(status)}</p>
    {error && <p className="notice error" role="alert">{error}</p>}
    {status?.detail && <p className="inline-note">{status.detail}</p>}
    {status?.paired ? <>
      <p className="section-intro">
        Paired with <strong>{status.hostName || 'your Mac'}</strong>{budget && <> · {budget}</>}.
        {!status.runtimeInstalled && !status.active && <> The matching llama.cpp worker is required to start lending.</>}
      </p>
      <button type="button" className={status.active ? 'secondary' : 'primary'}
        disabled={busy || (!status.active && !status.runtimeInstalled)}
        onClick={() => run(status.active ? 'Stopping lending…' : 'Starting lending…',
          async () => setStatus(await guest.setLending(!status.active)))}>
        {status.active ? 'Stop lending' : 'Lend CPU memory'}
      </button>
    </> : status && <>
      <p className="section-intro">Open <strong>Models → Instant Cluster → Introduce Device</strong> on the host Mac, then find it here.</p>
      <button type="button" className="secondary" disabled={busy} onClick={discover}>Find hosts</button>
      {hosts?.length === 0 && <p className="inline-note">No Macs are currently waiting to pair.</p>}
      {hosts?.length > 0 && <form onSubmit={pair}>
        <div className="form-grid">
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
        <div className="button-row">
          <button type="submit" className="primary" disabled={busy || !selected || !/^[0-9]{6}$/.test(code)}>Pair with Mac</button>
        </div>
      </form>}
    </>}
  </section>;
}
