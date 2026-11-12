import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createCredentialPrompt } from '../src/lib/credentials.js';

function prompt() {
  const sent = [];
  const requested = [];
  const form = createCredentialPrompt(
    (name, value) => sent.push([name, value]),
    fields => requested.push(fields));
  return { form, sent, requested };
}

test('requests missing credentials and sends them only for this session', () => {
  const { form, sent, requested } = prompt();
  form.request(['username', 'password']);
  assert.deepEqual(requested.at(-1), ['username', 'password']);
  assert.deepEqual(sent, []);
  form.submit(' alice ', 'пароль;😀');
  assert.deepEqual(sent, [['username', 'alice'], ['password', 'пароль;😀']]);
  assert.deepEqual(requested.at(-1), []);
  assert.throws(() => form.submit('alice', 'another'), /закрыт/);
});

test('does not overwrite a username or domain already configured on the server', () => {
  const { form, sent, requested } = prompt();
  form.request(['password']);
  assert.deepEqual(requested.at(-1), ['password']);
  form.submit('', 'secret');
  assert.deepEqual(sent, [['password', 'secret']]);
});

test('answers an unspecified local-account domain without prompting for it', () => {
  const { form, sent, requested } = prompt();
  form.request(['username', 'domain', 'password']);
  assert.deepEqual(sent, [['domain', '']]);
  assert.deepEqual(requested.at(-1), ['username', 'password']);
  form.submit('alice', 'secret');
  assert.deepEqual(sent, [['domain', ''], ['username', 'alice'], ['password', 'secret']]);
});

test('validates all requested fields before sending any credential values', () => {
  const { form, sent } = prompt();
  form.request(['username', 'password']);
  assert.throws(() => form.submit('   ', 'secret'), /Заполните/);
  assert.throws(() => form.submit('alice', ''), /Заполните/);
  assert.deepEqual(sent, []);
});

test('rejects unsupported parameters without sending anything', () => {
  const { form, sent, requested } = prompt();
  assert.throws(() => form.request(['domain', 'hostname']), /неподдерживаемые/);
  assert.deepEqual(sent, []);
  assert.deepEqual(requested, []);
});

test('clearing cancels submission and a later request starts fresh', () => {
  const { form, sent, requested } = prompt();
  form.request(['username', 'username']);
  assert.deepEqual(requested.at(-1), ['username']);
  form.clear();
  assert.deepEqual(requested.at(-1), []);
  assert.throws(() => form.submit('alice', 'secret'), /закрыт/);
  form.request(['password']);
  form.submit('', 'new-secret');
  assert.deepEqual(sent, [['password', 'new-secret']]);
});
