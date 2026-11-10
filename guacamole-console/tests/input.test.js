import { test } from 'node:test';
import assert from 'node:assert/strict';
import { textKeysyms, MAX_TYPED_LENGTH } from '../src/lib/input.js';

test('types Unicode code points, including emoji, exactly once', () => {
  assert.deepEqual(textKeysyms('Aя😀'), [65, 0x0100044f, 0x0101f600]);
});

test('normalizes line endings and sends Return and Tab', () => {
  assert.deepEqual(textKeysyms('\r\n\r\n\t'), [0xff0d, 0xff0d, 0xff09]);
});

test('validates the whole text before key events are sent', () => {
  for (const text of ['abc\0', '\x7f', '\ud800', 'x'.repeat(MAX_TYPED_LENGTH + 1)]) {
    assert.throws(() => textKeysyms(text));
  }
});
