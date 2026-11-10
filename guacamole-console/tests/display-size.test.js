import { test } from 'node:test';
import assert from 'node:assert/strict';
import { getDisplaySize } from '../src/lib/display-size.js';

test('uses available area and adjusts pixels and DPI for device density', () => {
  assert.deepEqual(getDisplaySize(1200, 700), { width: 1200, height: 700, dpi: 96 });
  assert.deepEqual(getDisplaySize(1200, 700, 2), { width: 2400, height: 1400, dpi: 192 });
  assert.deepEqual(getDisplaySize(801, 601, 1.25), { width: 1001, height: 751, dpi: 120 });
});

test('keeps screen dimensions within limits and handles hidden containers', () => {
  assert.deepEqual(getDisplaySize(0, 0), { width: 1024, height: 768, dpi: 96 });
  assert.deepEqual(getDisplaySize(10, 20), { width: 200, height: 200, dpi: 96 });
  assert.deepEqual(getDisplaySize(10000, 10000, 5), { width: 8192, height: 8192, dpi: 384 });
  assert.deepEqual(getDisplaySize(NaN, -1, NaN), { width: 1024, height: 768, dpi: 96 });
});
