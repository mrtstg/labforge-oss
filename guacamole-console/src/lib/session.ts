import Guacamole from 'guacamole-common-js';
import { MAX_CLIPBOARD_LENGTH, textKeysyms } from './input.js';
import { getDisplaySize } from './display-size.js';
import { createCredentialPrompt } from './credentials.js';
import type { CredentialField } from './credentials.js';

export type Connection = { connectionId: string; url: string };
type Callbacks = {
  onState: (connected: boolean, label: string) => void;
  onError: (message: string) => void;
  onName: (name: string) => void;
  onClipboard: (text: string) => void;
  onCredentialsRequired: (fields: CredentialField[]) => void;
};

export function createSession(host: HTMLElement, connection: Connection, callbacks: Callbacks) {
  const tunnel = new Guacamole.WebSocketTunnel(connection.url);
  const client = new Guacamole.Client(tunnel);
  const display = client.getDisplay();
  // Each session gets its own input element. Removing it on reconnect also
  // removes the keyboard/mouse listeners installed by the Guacamole library.
  const screen = document.createElement('div');
  screen.tabIndex = 0;
  screen.className = 'remote-screen';
  screen.setAttribute('role', 'application');
  screen.setAttribute('aria-label', 'Удалённый рабочий стол. Нажмите для ввода с клавиатуры.');
  screen.appendChild(display.getElement());
  host.appendChild(screen);
  const keyboard = new Guacamole.Keyboard(screen);
  const mouse = new Guacamole.Mouse(display.getElement());
  const touch = new Guacamole.Mouse.Touchscreen(display.getElement());
  let active = true;
  let connected = false;
  let typing = false;
  let awaitingCredentials = false;
  const measure = () => getDisplaySize(host.clientWidth, host.clientHeight, window.devicePixelRatio);
  let requestedSize = measure();
  let resizeTimer: ReturnType<typeof setTimeout> | undefined;

  const focus = () => screen.focus({ preventScroll: true });
  const release = () => {
    keyboard.reset();
    mouse.reset();
    touch.reset();
  };
  screen.addEventListener('pointerdown', focus);
  screen.addEventListener('blur', release);
  window.addEventListener('blur', release);

  keyboard.onkeydown = keysym => {
    if (active && connected && !typing && !awaitingCredentials) client.sendKeyEvent(1, keysym);
    return false;
  };
  keyboard.onkeyup = keysym => {
    if (active && connected && !awaitingCredentials) client.sendKeyEvent(0, keysym);
  };
  for (const source of [mouse, touch]) {
    source.onEach(['mousedown', 'mousemove', 'mouseup'], event => {
      if (active && connected && !awaitingCredentials) client.sendMouseState((event as Guacamole.Mouse.Event).state, true);
    });
  }

  const scale = () => {
    if (!active || !display.getWidth() || !display.getHeight()) return;
    display.scale(Math.min(1,
      host.clientWidth / display.getWidth(),
      host.clientHeight / display.getHeight()));
  };
  const updateSize = () => {
    scale();
    clearTimeout(resizeTimer);
    if (!active || !connected) return;
    resizeTimer = setTimeout(() => {
      if (!active || !connected) return;
      const next = measure();
      if (next.width !== requestedSize.width || next.height !== requestedSize.height) {
        client.sendSize(next.width, next.height);
        requestedSize = next;
      }
    }, 200);
  };
  const observer = new ResizeObserver(updateSize);
  observer.observe(host);
  window.addEventListener('resize', updateSize);
  display.onresize = scale;
  const report = (status: Guacamole.Status) => {
    if (active) callbacks.onError(status.message || 'Не удалось установить соединение.');
  };
  const credentials = createCredentialPrompt((name, value) => {
    const writer = new Guacamole.StringWriter(client.createArgumentValueStream('text/plain', name));
    writer.onack = status => { if (status.isError()) report(status); };
    writer.sendText(value);
    writer.sendEnd();
  }, fields => {
    awaitingCredentials = fields.length > 0;
    callbacks.onCredentialsRequired(fields);
  });
  client.onrequired = parameters => {
    if (!active) return;
    release();
    try {
      credentials.request(parameters);
    } catch (error) {
      callbacks.onError(error instanceof Error ? error.message : 'Не удалось запросить учётные данные.');
      client.disconnect();
    }
  };
  client.onerror = report;
  tunnel.onerror = report;
  client.onname = name => { if (active) callbacks.onName(name); };
  client.onstatechange = state => {
    if (!active) return;
    const wasConnected = connected;
    connected = state === Guacamole.Client.State.CONNECTED;
    if (state === Guacamole.Client.State.DISCONNECTED) credentials.clear();
    if (wasConnected && !connected) {
      clearTimeout(resizeTimer);
      release();
    }
    const label = connected ? 'Подключено'
      : state === Guacamole.Client.State.DISCONNECTED ? 'Отключено'
      : state === Guacamole.Client.State.DISCONNECTING ? 'Отключение…' : 'Подключение…';
    callbacks.onState(connected, label);
    if (connected && !wasConnected) {
      updateSize();
      if (!awaitingCredentials) focus();
    }
  };
  client.onclipboard = (stream, mimetype) => {
    if (!mimetype.toLowerCase().startsWith('text/plain')) {
      stream.sendAck('Only text clipboard is supported', Guacamole.Status.Code.UNSUPPORTED);
      return;
    }
    let text = '';
    let rejected = false;
    const reader = new Guacamole.StringReader(stream);
    reader.ontext = chunk => {
      if (rejected || !active) return;
      if (text.length + chunk.length > MAX_CLIPBOARD_LENGTH) {
        rejected = true;
        text = '';
        stream.sendAck('Clipboard is too large', Guacamole.Status.Code.CLIENT_OVERRUN);
        callbacks.onError('Удалённый буфер превышает 64 КБ текста.');
        return;
      }
      text += chunk;
      stream.sendAck('OK', Guacamole.Status.Code.SUCCESS);
    };
    reader.onend = () => { if (active && !rejected) callbacks.onClipboard(text); };
  };

  try {
    // Authentication uses the same-origin cookie; only ID and screen metadata
    // are sent by the browser. The server still resolves target credentials.
    client.connect(new URLSearchParams({
      connectionId: connection.connectionId,
      width: String(requestedSize.width),
      height: String(requestedSize.height),
      dpi: String(requestedSize.dpi),
    }).toString());
  } catch (error) {
    callbacks.onError(error instanceof Error ? error.message : 'Не удалось подключиться.');
    client.disconnect();
  }

  return {
    provideCredentials(username: string, password: string) {
      if (!active) throw new Error('Подключение закрыто.');
      credentials.submit(username, password);
      focus();
    },
    chord(keys: number[]) {
      if (!active || !connected || typing || awaitingCredentials) return;
      release();
      for (const key of keys) client.sendKeyEvent(1, key);
      for (const key of [...keys].reverse()) client.sendKeyEvent(0, key);
      focus();
    },
    setClipboard(text: string) {
      if (!active || !connected || awaitingCredentials) throw new Error('Подключение не готово.');
      if (text.length > MAX_CLIPBOARD_LENGTH) throw new Error('Буфер ограничен 64 КБ текста.');
      const writer = new Guacamole.StringWriter(client.createClipboardStream('text/plain'));
      writer.onack = status => { if (status.isError()) report(status); };
      writer.sendText(text);
      writer.sendEnd();
    },
    async typeText(text: string) {
      const keys = textKeysyms(text);
      if (!active || !connected || typing || awaitingCredentials) return;
      release();
      typing = true;
      try {
        for (let index = 0; index < keys.length; index++) {
          if (!active || !connected) break;
          client.sendKeyEvent(1, keys[index]);
          client.sendKeyEvent(0, keys[index]);
          if (index % 16 === 15) await new Promise(resolve => setTimeout(resolve, 16));
        }
      } finally {
        typing = false;
      }
    },
    dispose() {
      release();
      active = false;
      connected = false;
      client.onrequired = null;
      credentials.clear();
      clearTimeout(resizeTimer);
      observer.disconnect();
      window.removeEventListener('resize', updateSize);
      screen.removeEventListener('pointerdown', focus);
      screen.removeEventListener('blur', release);
      window.removeEventListener('blur', release);
      keyboard.onkeydown = null;
      keyboard.onkeyup = null;
      client.disconnect();
      screen.remove();
    },
  };
}
