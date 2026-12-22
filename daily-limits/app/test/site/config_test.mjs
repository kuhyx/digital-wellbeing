// node --test test/site/config_test.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

await import('../../web/builder/config.js');
const { config } = globalThis;

test('names from links and hosts lines; nothing else reaches a script', () => {
  const { domains, rejected } = config.parseDomains(
    'https://Example.com/a?b\n0.0.0.0 ads.example.org\n127.0.0.1 localhost\n$(reboot)\n# note',
  );
  assert.deepEqual(domains, ['ads.example.org', 'example.com']);
  assert.equal(rejected, 1);
});

test('the generated files are valid shell and the window is right', () => {
  const dir = mkdtempSync(join(tmpdir(), 'dw-'));
  const block = join(dir, 'b.sh');
  writeFileSync(block, config.blockScript(['example.com'], true));
  execFileSync('sh', ['-n', block]);
  const timer = join(dir, 't.sh');
  // Monday 23:00, Tuesday free, Saturday 01:00 (after midnight).
  writeFileSync(timer, config.timerScript({ MON: '23:00', SAT: '01:00' }, '06:00'));
  execFileSync('bash', ['-n', timer]);
  const off = (day, clock) => execFileSync('bash', [timer, 'preview'], {
    env: { ...process.env, DAY: String(day), NOW: String(config.minutes(clock)) },
    encoding: 'utf8',
  }).includes('power off');
  assert.equal(off(1, '22:59'), false);
  assert.equal(off(1, '23:00'), true);
  assert.equal(off(2, '05:59'), true);
  assert.equal(off(2, '06:00'), false);
  assert.equal(off(2, '23:30'), false);
  assert.equal(off(6, '00:59'), false);
  assert.equal(off(6, '01:00'), true);
  assert.equal(off(6, '23:00'), false);
});
