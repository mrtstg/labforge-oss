import { test } from 'node:test';
import assert from 'node:assert/strict';
import { getConsoleLocation } from '../src/lib/console-location.js';

test('extracts ID and preserves origin and port without forwarding page parameters', () => {
  assert.deepEqual(getConsoleLocation('https://labforge.example:8443/connection/43/console?hostname=other#fragment'), {
    connectionId: '43', url: 'wss://labforge.example:8443/api/guacamole',
  });
  assert.deepEqual(getConsoleLocation('http://localhost:5173/connection/00043/console/'), {
    connectionId: '43', url: 'ws://localhost:5173/api/guacamole',
  });
  assert.equal(getConsoleLocation('https://labforge.example/connection/9223372036854775807/console')?.connectionId, '9223372036854775807');
});

test('rejects invalid paths and IDs', () => {
  for (const path of ['/connection/0/console', '/connection/-1/console', '/connection/1.5/console', '/connection/c-101/console', '/connection/9223372036854775808/console', '/connection/1/console/more', '/vnc/1', '/api/connection/43/console', '/connection/%31/console']) {
    assert.equal(getConsoleLocation(`https://labforge.example${path}`), null, path);
  }
  assert.equal(getConsoleLocation('file:///connection/1/console'), null);
  assert.equal(getConsoleLocation('invalid'), null);
});
