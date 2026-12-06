'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {parseBeacons, privateIPv4} = require('../scripts/cluster-guest-pair.cjs');

test('discovers a pairing beacon using its TXT listener and UTF-8 name, ignoring loan offers', () => {
  const id = '347AEDA9-5ECE-4AC1-B10C-9F3E95AABE70';
  const prefix = '=;wlan0;IPv4;BlackTeam;_blackteam-rpc._tcp;local;mac.local;192.168.12.5;4001;';
  const line = prefix + '"v=1" "id=' + id + '" "name=Richard\\226\\128\\153s Mini" "cid=PAIR" "port=4002"';
  assert.deepEqual(parseBeacons(line),[{id,name:'Richard’s Mini',host:'192.168.12.5',port:4002}]);
  for (const bad of [line.replace('cid=PAIR','cid=guest'),line.replace('192.168.12.5','8.8.8.8'),line.replace('4002','0')]) {
    assert.deepEqual(parseBeacons(bad),[]);
  }
  assert.equal(privateIPv4('100.100.1.2'), true);
  assert.equal(privateIPv4('192.168.1.1.bad.test'), false);
});
