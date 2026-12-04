'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const net = require('node:net');
const { randomUUID } = require('node:crypto');
const { execFile, spawn } = require('node:child_process');
const { promisify } = require('node:util');
const exec = promisify(execFile);
const serviceType = '_blackteam-rpc._tcp';
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const configDir = path.join(process.env.XDG_CONFIG_HOME || path.join(os.homedir(), '.config'), 'black-team-cluster');
const trustPath = path.join(configDir, 'guest.json');

function privateIPv4(address) {
  if (net.isIPv4(address) === false) return false;
  const [a, b] = address.split('.').map(Number);
  return a === 10 || (a === 192 && b === 168) || (a === 172 && b >= 16 && b <= 31) ||
    (a === 169 && b === 254) || (a === 100 && b >= 64 && b <= 127);
}

function guestName() {
  try {
    const text = ['sys_vendor', 'product_name'].map(file =>
      fs.readFileSync(path.join('/sys/class/dmi/id', file), 'utf8').trim()).join(' ');
    return text.replace(/ Inc\./g, '').replace(/[^A-Za-z0-9 -]/g, '').trim().slice(0, 48) || 'Linux guest';
  } catch { return os.hostname().replace(/[^A-Za-z0-9.-]/g, '').slice(0, 48) || 'Linux guest'; }
}

function readTrust() {
  try {
    const fd = fs.openSync(trustPath, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW);
    try {
      const stat = fs.fstatSync(fd);
      if (!stat.isFile() || stat.uid !== process.getuid() || (stat.mode & 0o077) || stat.size > 4096) {
        throw new Error('The cluster trust file must be private to this user.');
      }
      const value = JSON.parse(fs.readFileSync(fd, 'utf8'));
      if (!uuid.test(value.id) || !uuid.test(value.hostId) || typeof value.hostName !== 'string' ||
          typeof value.secret !== 'string' || !/^[A-Za-z0-9+/]{43}=$/.test(value.secret)) {
        throw new Error('The cluster trust file has invalid pairing data.');
      }
      return value;
    } finally { fs.closeSync(fd); }
  } catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
}

// Avahi escapes UTF-8 bytes as backslash + three decimal digits. The service's
// SRV port is only its discovery listener. Black Team pairs on the TXT port.
function avahiText(s) {
  const bytes = [];
  for (const piece of s.matchAll(/\\([0-9]{3})|\\(.)|([^\\]+)/gu)) {
    if (piece[1]) bytes.push(Number(piece[1]));
    else bytes.push(...Buffer.from(piece[2] || piece[3]));
  }
  return Buffer.from(bytes).toString('utf8');
}

function parseBeacons(output) {
  const hosts = new Map();
  for (const line of output.split('\n')) {
    const row = line.split(';');
    if (row[0] !== '=' || row[2] !== 'IPv4' || row[4] !== serviceType || !privateIPv4(row[7])) continue;
    const fields = {};
    for (const part of row.slice(9).join(';').matchAll(/"([a-z]+)=((?:\\.|[^"\\])*)"/g)) {
      fields[part[1]] = avahiText(part[2]);
    }
    const port = Number(fields.port);
    if (fields.v !== '1' || fields.cid !== 'PAIR' || !uuid.test(fields.id) ||
        !Number.isInteger(port) || port < 1 || port > 65535) continue;
    hosts.set(fields.id, {id:fields.id, name:(fields.name || row[6]).slice(0, 100), host:row[7], port});
  }
  return [...hosts.values()];
}

async function discoverHosts() {
  const {stdout} = await exec('avahi-browse', ['-krpt', serviceType], {timeout:6500, maxBuffer:256 * 1024});
  return parseBeacons(stdout);
}

async function sendPairRequest({host, port, sshTarget}, request) {
  let input, output, cleanup;
  if (sshTarget) {
    if (typeof sshTarget !== 'string' || !/^[A-Za-z0-9][A-Za-z0-9.@_-]{0,126}$/.test(sshTarget)) {
      throw new Error('Enter the saved SSH host name for this Mac.');
    }
    const ssh = spawn('ssh', ['-o','BatchMode=yes','-o','StrictHostKeyChecking=yes','-o','ConnectTimeout=5',
      '-W', '127.0.0.1:' + port, '--', sshTarget], {stdio:['pipe','pipe','ignore']});
    input = ssh.stdout; output = ssh.stdin;
    ssh.on('error', () => input.destroy(new Error('Could not start SSH to the Mac.')));
    cleanup = () => { output.destroy(); input.destroy(); ssh.kill(); };
  } else {
    const socket = net.createConnection({host, port});
    input = output = socket;
    cleanup = () => socket.destroy();
  }
  const deadline = setTimeout(() => input.destroy(new Error('Pairing timed out. Open Introduce Device again.')), 9000);
  const bytes = Buffer.from(JSON.stringify(request));
  const size = Buffer.alloc(4); size.writeUInt32BE(bytes.length);
  output.on('error', () => input.destroy(new Error('Could not reach the pairing listener.')));
  try {
    output.write(Buffer.concat([size, bytes]));
    let data = Buffer.alloc(0);
    for await (const chunk of input) {
      data = Buffer.concat([data, chunk]);
      if (data.length > 8196) throw new Error('Invalid pairing reply.');
      if (data.length < 4) continue;
      const n = data.readUInt32BE(0);
      if (!n || n > 8192) throw new Error('Invalid pairing reply.');
      if (data.length >= n + 4) return JSON.parse(data.subarray(4, 4+n).toString());
    }
    throw new Error('The pairing listener closed. Check the host, its SSH access, and the pairing code.');
  } finally { clearTimeout(deadline); cleanup(); }
}

async function enrollmentRoute(sshTarget) {
  if (!sshTarget) return 'lan';
  // Only prefer the overlay when the selected, already working SSH alias uses it.
  const {stdout} = await exec('ssh',['-G','--',sshTarget],{timeout:4000});
  const target = /^hostname ([^\s]+)$/m.exec(stdout)?.[1];
  if (!target) return 'lan';
  const {lookup} = require('node:dns/promises');
  const addresses = net.isIPv4(target) ? [{address:target}] : await lookup(target,{all:true,family:4});
  return addresses.some(({address}) => address.startsWith('100.') && privateIPv4(address)) ? 'tailnet' : 'lan';
}

async function pairGuest({id,host,port,code,sshTarget=''}) {
  if (!uuid.test(id) || !privateIPv4(host) || !Number.isInteger(port) || port < 1 || port > 65535 ||
      typeof code !== 'string' || !/^[0-9]{6}$/.test(code)) {
    throw new Error('Select the pairing host and enter its six-digit code.');
  }
  const {stdout} = await exec('avahi-browse', ['-krpt', serviceType], {timeout:6500, maxBuffer:256 * 1024});
  if (!parseBeacons(stdout).some(x => x.id === id && x.host === host && x.port === port)) {
    throw new Error('This host is no longer offering pairing. Open Introduce Device again.');
  }
  fs.mkdirSync(configDir, {recursive:true, mode:0o700});
  const dirStat = fs.lstatSync(configDir);
  if (!dirStat.isDirectory() || dirStat.uid !== process.getuid() || (dirStat.mode & 0o077)) {
    throw new Error('The cluster configuration directory must be private to this user.');
  }
  // A Linux abstract socket is released by the kernel even after a crash.
  const lock = net.createServer(socket => socket.destroy());
  await new Promise((resolve, reject) => {
    lock.once('error', error => reject(error.code === 'EADDRINUSE' ? new Error('Another enrollment is in progress.') : error));
    lock.listen('\0black-team-cluster-enroll-' + process.getuid(), resolve);
  });
  try {
    const previous = readTrust();
    if (previous && previous.hostId !== id) throw new Error('This guest is already paired with a different Mac.');
    const nodeId = previous?.id || randomUUID().toUpperCase();
    const response = await sendPairRequest({host,port,sshTarget}, {
      code, guestNodeId:nodeId, guestName:guestName(), guestFingerprint:nodeId,
    });
    if (!response.ok) throw new Error('Pairing was rejected. Check the code on the host.');
    if (response.hostNodeId !== id || response.hostFingerprint !== id || response.clusterId !== id ||
        typeof response.sharedSecretBase64 !== 'string' || !/^[A-Za-z0-9+/]{43}=$/.test(response.sharedSecretBase64)) {
      throw new Error('The pairing reply did not match the selected Mac.');
    }
    const route = await enrollmentRoute(sshTarget).catch(() => 'lan');
    const next = {id:nodeId, hostId:id, route, hostName:String(response.hostName || host).slice(0,100), secret:response.sharedSecretBase64};
    const tmp = trustPath + '.' + randomUUID();
    try {
      fs.writeFileSync(tmp, JSON.stringify(next) + '\n', {mode:0o600, flag:'wx'});
      fs.renameSync(tmp, trustPath);
    } finally { fs.rmSync(tmp, {force:true}); }
    return {paired:true,hostName:next.hostName};
  } finally { lock.close(); }
}

module.exports = {privateIPv4, guestName, readTrust, serviceType, parseBeacons, discoverHosts, pairGuest};
