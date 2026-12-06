#!/usr/bin/env node
'use strict';

const fs = require('node:fs');
const os = require('node:os');
const net = require('node:net');
const path = require('node:path');
const {spawn, execFile} = require('node:child_process');
const {promisify} = require('node:util');
const {setTimeout: delay} = require('node:timers/promises');
const {randomUUID} = require('node:crypto');
const {privateIPv4, guestName, readTrust, serviceType, discoverHosts, pairGuest} = require('./cluster-guest-pair.cjs');
const {createGuestTransport} = require('./cluster-guest-transport.cjs');
const {readMemoryReport} = require('./cluster-guest-memory.cjs');
const exec = promisify(execFile);
const unit = 'black-team-cluster-guest.service';
const defaultBudgetMiB = 4096;
const budgetStepMiB = 512;
const budgetFile = path.join(process.env.XDG_CONFIG_HOME || path.join(os.homedir(), '.config'), 'black-team-cluster', 'lend.json');
const bundledWorker = path.resolve(__dirname,'../bin/cluster-b12977/ggml-rpc-server');
const worker = fs.existsSync(bundledWorker) ? bundledWorker : path.join(process.env.XDG_DATA_HOME || path.join(os.homedir(), '.local/share'),
  'black-team-cluster/runtimes/b12977/ggml-rpc-server');
const unitDir = path.join(process.env.XDG_CONFIG_HOME || path.join(os.homedir(), '.config'), 'systemd/user');
const unitFile = path.join(unitDir, unit);
const marker = '# black-team-linux-cluster-v1\n';

function canRunWorker() {
  try { fs.accessSync(worker, fs.constants.X_OK); return fs.statSync(worker).isFile(); }
  catch { return false; }
}

const nodeRequired = 'Cluster lending requires an installed Node.js runtime with ChaCha20-Poly1305 support.';

async function clusterNode() {
  try {
    const probe = 'require("node:crypto").createCipheriv("chacha20-poly1305", Buffer.alloc(32), Buffer.alloc(12), {authTagLength: 16}); console.log(process.execPath);';
    const {stdout} = await exec('node', ['-e', probe], {timeout:2000});
    const executable = stdout.trim();
    return path.isAbsolute(executable) ? fs.realpathSync(executable) : null;
  } catch { return null; }
}

async function guestStatus() {
  const trust = readTrust();
  const limits = lendLimits(readMem().totalMiB);
  const {stdout} = await exec('systemctl', ['--user','show',unit,'-p','ActiveState','-p','StatusText'], {timeout:4000});
  const properties = Object.fromEntries(stdout.trim().split('\n').map(line => {
    const equal = line.indexOf('='); return [line.slice(0,equal),line.slice(equal+1)];
  }));
  const active = properties.ActiveState === 'active' || properties.ActiveState === 'activating';
  const detail = !active && !(await clusterNode()) ? nodeRequired : properties.StatusText || '';
  return {paired:!!trust, hostName:trust?.hostName || '', guestName:guestName(), active,
    ready:properties.ActiveState === 'active', detail,
    budgetMiB:readBudget(limits), limits, runtimeInstalled:canRunWorker()};
}

function unitQuote(value) {
  if (/[\r\n\x00]/.test(value)) throw new Error('Unsupported installation path.');
  return '"' + value.replaceAll('\\','\\\\').replaceAll('"','\\"').replaceAll('%','%%') + '"';
}

function installUnit(node, budgetMiB) {
  // The installer's current link follows both normal upgrades and rollbacks.
  const root = path.resolve(__dirname, '../../../../..');
  const current = path.join(root, 'current');
  const guest = path.join(current, 'resources/app/scripts/cluster-guest.cjs');
  if (!fs.existsSync(guest) || fs.realpathSync(guest) !== fs.realpathSync(__filename)) {
    throw new Error('Open the installed version of Black Team to start lending.');
  }
  fs.mkdirSync(unitDir, {recursive:true, mode:0o700});
  const template = fs.readFileSync(path.join(__dirname, 'cluster-guest-unit.service'),'utf8');
  // The service may use what it lends plus 512 MiB for the helper itself, and nothing from swap.
  const body = template.replace('@RUNTIME@', () => unitQuote(node))
                       .replace('@GUEST@', () => unitQuote(guest))
                       .replace('@MEMORY_MAX@', () => String(budgetMiB + 512));
  if (fs.existsSync(unitFile)) {
    if (!fs.lstatSync(unitFile).isFile() || !fs.readFileSync(unitFile,'utf8').startsWith(marker)) {
      throw new Error('A different service already uses the Black Team guest unit name.');
    }
    if (fs.readFileSync(unitFile,'utf8') === body) return;
  }
  const temp = unitFile + '.' + randomUUID();
  try {
    fs.writeFileSync(temp,body,{mode:0o600,flag:'wx'});
    fs.renameSync(temp,unitFile);
  } finally { fs.rmSync(temp,{force:true}); }
}

async function setLending(on) {
  if (on) {
    if (!readTrust()) throw new Error('Pair with your Black Team host first.');
    if (!canRunWorker()) throw new Error('Install the matching Linux RPC runtime first.');
    const node = await clusterNode();
    if (!node) throw new Error(nodeRequired);
    const budgetMiB = readBudget();
    if (!(await lendingActive())) verifyCapacity(budgetMiB);
    installUnit(node, budgetMiB);
    await exec('systemctl',['--user','daemon-reload'],{timeout:8000});
    await exec('systemctl',['--user','enable','--now',unit],{timeout:30000});
  } else {
    if (!fs.existsSync(unitFile)) return guestStatus();
    if (!fs.lstatSync(unitFile).isFile() || !fs.readFileSync(unitFile,'utf8').startsWith(marker)) {
      throw new Error('The existing guest service is not managed by Black Team.');
    }
    await exec('systemctl',['--user','disable','--now',unit],{timeout:25000});
  }
  return guestStatus();
}

function physicalLan() {
  const candidates = [];
  for (const [name, addresses] of Object.entries(os.networkInterfaces())) {
    const device = path.join('/sys/class/net', name);
    if (!fs.existsSync(path.join(device,'device'))) continue;
    const addr = addresses.find(x => x.family === 'IPv4' && !x.internal && privateIPv4(x.address));
    if (addr) candidates.push({name, address:addr.address, wifi:fs.existsSync(path.join(device,'wireless'))});
  }
  return candidates.sort((a,b) => Number(a.wifi) - Number(b.wifi))[0];
}

function readMem() {
  let src;
  try { src = fs.readFileSync('/proc/meminfo','utf8'); }
  catch { return {totalMiB: Math.floor(os.totalmem() / 1048576), availableMiB: Math.floor(os.freemem() / 1048576)}; }
  const kib = key => Number(new RegExp('^'+key+':\\s+(\\d+) kB$', 'm').exec(src)?.[1] || 0);
  return {totalMiB: Math.floor(kib('MemTotal') / 1024), availableMiB: Math.floor(kib('MemAvailable') / 1024)};
}

// The same reserve, default and ceiling the Mac guest uses (SafeLendCalculator.swift), in MiB,
// worked out from installed memory so the slider's range does not move with what is open right now.
function lendLimits(totalMiB) {
  const total = Math.max(0, Math.floor(totalMiB) || 0);
  let reserve, preferred, cap;
  if (total <= 8192) { reserve = 4608; preferred = 2560; cap = 3276; }
  else if (total <= 16384) { reserve = 5632; preferred = 7168; cap = 10752; }
  else { reserve = 6144; preferred = Math.floor(Math.max(0, total - reserve) * 0.65); cap = Math.floor(total * 0.75); }
  const round = value => Math.floor(value / budgetStepMiB) * budgetStepMiB;
  const maximumMiB = round(Math.min(cap, Math.max(0, total - reserve)));
  return {totalMiB: total, reserveMiB: reserve, defaultMiB: Math.min(round(preferred), maximumMiB), maximumMiB};
}

function validBudget(value, limits) {
  return Number.isInteger(value) && value >= budgetStepMiB && value % budgetStepMiB === 0 && value <= limits.maximumMiB;
}

// The amount the owner chose; the first-release 4 GiB until they choose, and never above this computer's ceiling.
function readBudget(limits = lendLimits(readMem().totalMiB)) {
  let saved;
  try {
    const fd = fs.openSync(budgetFile, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
    try { saved = JSON.parse(fs.readFileSync(fd, 'utf8')).budgetMiB; } finally { fs.closeSync(fd); }
  } catch { saved = undefined; }
  if (validBudget(saved, limits)) return saved;
  return Math.max(0, Math.min(defaultBudgetMiB, limits.maximumMiB));
}

async function lendingActive() {
  const {stdout} = await exec('systemctl', ['--user','show',unit,'-p','ActiveState'], {timeout:4000});
  return /^ActiveState=(active|activating|reloading)$/m.test(stdout);
}

async function setBudget(value) {
  const limits = lendLimits(readMem().totalMiB);
  if (!validBudget(value, limits)) throw new Error('Choose an amount this computer can lend.');
  // A running worker keeps the size it started with, so the amount only changes between lending sessions.
  if (await lendingActive()) throw new Error('Stop lending before changing the amount.');
  fs.mkdirSync(path.dirname(budgetFile), {recursive:true, mode:0o700});
  const temp = budgetFile + '.' + randomUUID();
  try {
    fs.writeFileSync(temp, JSON.stringify({budgetMiB:value}) + '\n', {mode:0o600, flag:'wx'});
    fs.renameSync(temp, budgetFile);
  } finally { fs.rmSync(temp,{force:true}); }
  return guestStatus();
}

function verifyCapacity(budgetMiB) {
  const info = readMem();
  if (budgetMiB < budgetStepMiB) throw new Error('This computer has too little memory to lend.');
  if (info.availableMiB < budgetMiB + 2048 || info.totalMiB < budgetMiB + 2048) {
    throw new Error('Lending ' + gib(budgetMiB) + ' GiB needs that much free plus 2 GiB for this computer. Close some apps or lend less.');
  }
  return info;
}

function gib(mib) { return (mib / 1024).toFixed(mib % 1024 ? 1 : 0); }

async function reservePort() {
  const server = net.createServer();
  await new Promise((resolve,reject) => { server.once('error', reject); server.listen(0, '127.0.0.1', resolve); });
  const port = server.address().port;
  await new Promise(resolve => server.close(resolve));
  return port;
}

function probeWorker(port) {
  return new Promise(resolve => {
    const socket = net.createConnection({host:'127.0.0.1', port});
    const finish = ok => { socket.destroy(); resolve(ok); };
    socket.once('connect',() => finish(true)).once('error',() => finish(false)).setTimeout(350,() => finish(false));
  });
}

async function runGuest() {
  if (!process.env.INVOCATION_ID || !process.env.NOTIFY_SOCKET) throw new Error('Start the guest through the supervised lending service.');
  const trust = readTrust();
  if (!trust) throw new Error('Pair with the Mac before lending.');
  const lan = physicalLan();
  if (!lan) throw new Error('No private LAN address on a physical network interface.');
  const budgetMiB = readBudget();
  const info = verifyCapacity(budgetMiB);
  const port = await reservePort();
  const children = [];
  let finish, ended = false, problem, transport, watch;
  const finished = new Promise(resolve => { finish = resolve; });
  function stop(reason) {
    if (!ended) { ended = true; problem = reason; finish(); }
  }
  function launch(command, args, opts={}) {
    const child = spawn(command,args,{stdio:['ignore','ignore','inherit'],...opts});
    children.push(child);
    child.once('error', error => stop(error));
    child.once('exit', code => stop(new Error(path.basename(command) + ' exited (' + code + ').')));
    return child;
  }
  async function publish(command,args) {
    const publisher = launch(command,args,{stdio:['ignore','ignore','pipe'],env:{...process.env,LC_ALL:'C'}});
    await new Promise((resolve,reject) => {
      const timer = setTimeout(() => reject(new Error('Avahi did not confirm the guest advertisement.')), 7000);
      let reply = '';
      publisher.stderr.on('data', piece => {
        reply = (reply + piece).slice(-2048);
        if (reply.includes('Established under name')) { clearTimeout(timer); resolve(); }
      });
      finished.then(() => { clearTimeout(timer); reject(problem || new Error('Guest stopped.')); });
    });
  }
  const onSignal = () => stop(null);
  process.once('SIGTERM',onSignal); process.once('SIGINT',onSignal);
  try {
    const workerChild = launch(worker,['--host','127.0.0.1','--port',String(port),'--device','CPU','--threads','4'],
      {env:{...process.env,GGML_RPC_NO_RDMA:'1'}});
    let reachable = false;
    for (let i=0; !ended && i<40; i++) {
      if (await probeWorker(port)) {reachable = true; break;}
      await delay(100);
    }
    if (!reachable || ended) throw problem || new Error('The loopback RPC worker did not start.');
    const tailnet = trust.route === 'tailnet';
    const overlayIP = os.networkInterfaces().tailscale0?.find(x => x.family === 'IPv4'
      && x.address.startsWith('100.') && privateIPv4(x.address))?.address;
    if (tailnet && !overlayIP) throw new Error('The Tailscale connection used for enrollment is offline.');
    const bindHost = tailnet ? overlayIP : lan.address;
    // The paired host may ask how much memory is free here and how large the worker is (authenticated, one short connection).
    transport = await createGuestTransport({bindHost, workerPort:port, hostNodeId:trust.hostId,
      secret:Buffer.from(trust.secret,'base64'),
      memoryReport:() => readMemoryReport({workerPid:workerChild.pid, leasedBytes:budgetMiB * 1048576})});
    const name = guestName();
    const txt = ['v=1','id='+trust.id,'name='+name,'chip=Linux x86-64 CPU','tot='+info.totalMiB,
      'lend='+budgetMiB,'link='+(lan.wifi?'wifi':'eth'),'cid='+trust.id,'st=ready','port='+transport.port];
    if (txt.reduce((sum,s) => sum + Buffer.byteLength(s) + 1, 0) > 255) throw new Error('Device name is too long for discovery.');
    // Keep discovery on the LAN. Point its SRV record at a dedicated name so
    // a Tailscale peer is reached through the same private route used to enroll.
    const destination = [];
    if (tailnet) {
      const dnsName = 'blackteam-' + trust.id.toLowerCase() + '.local';
      await publish('avahi-publish-address',['-R','--',dnsName,bindHost]);
      destination.push('-H',dnsName);
    }
    await publish('avahi-publish-service',[...destination,'--',name,serviceType,String(transport.port),...txt]);
    const routeName = tailnet ? 'Tailscale' : lan.name;
    await exec('systemd-notify',['--ready','--status=Advertising '+name+' via '+routeName+' with ' + gib(budgetMiB) + ' GiB CPU RAM.'],{timeout:4000});
    let pressure = 0;
    watch = setInterval(() => {
      try {
        const memory = readMem();
        pressure = memory.availableMiB < 2048 ? pressure+1 : 0;
        if (pressure >= 3) stop(new Error('Returning memory to the Dell under pressure.'));
        if (!os.networkInterfaces()[lan.name]?.some(x => x.address === lan.address) ||
            (tailnet && !os.networkInterfaces().tailscale0?.some(x => x.address === bindHost))) stop(new Error('LAN interface changed.'));
      } catch (error) { stop(error); }
    },2000);
    await finished;
    if (problem) throw problem;
  } finally {
    clearInterval(watch);
    ended = true;
    for (const child of children) child.kill();
    if (transport) await transport.close();
    process.removeListener('SIGINT',onSignal); process.removeListener('SIGTERM',onSignal);
  }
}

async function main(args) {
  const [command, ...rest] = args;
  if (command === 'run') return runGuest();
  if (command === 'status') return guestStatus();
  if (command === 'discover') return discoverHosts();
  if (command === 'start' || command === 'stop') return setLending(command === 'start');
  if (command === 'budget') {
    if (!/^[0-9]{1,6}$/.test(rest[0] || '')) throw new Error('Give the amount to lend in MiB, for example: budget 20480.');
    return setBudget(Number(rest[0]));
  }
  if (command === 'pair') {
    const [hostId,sshTarget] = rest;
    const target = (await discoverHosts()).find(x => x.id === hostId);
    if (!target) throw new Error('Open Introduce Device on the Mac, then discover its host ID.');
    const code = fs.readFileSync(0, 'utf8').trim();
    return pairGuest({...target, code, sshTarget});
  }
  throw new Error('Use status, discover, pair HOST-ID [SSH-ALIAS] (code on stdin), budget MiB, start, or stop.');
}

module.exports = {guestStatus, discoverHosts, pairGuest, setLending, setBudget, lendLimits, validBudget};
if (require.main === module) main(process.argv.slice(2)).then(result => {
  if (result !== undefined) console.log(JSON.stringify(result));
}).catch(error => { console.error(error.message); process.exitCode = 1; });
