import Keysyms from '@novnc/novnc/lib/input/keysymdef.js';

export const MAX_PASTE_LENGTH = 1000;
const SHIFT = 0xffe1;
const RETURN = 0xff0d;
const TAB = 0xff09;
// noVNC ships a CommonJS default export; support both Node and Vite interop.
const keysyms = Keysyms.default ?? Keysyms;

/**
 * One controller belongs to one RFB connection for its entire lifetime.
 * @param {{ sendKey: (keysym: number, code: string | null, down?: boolean) => void }} connection
 * @param {{ onBusy?: (busy: boolean) => void, onError?: (error: unknown) => void,
 *   setTimer?: typeof setTimeout, clearTimer?: typeof clearTimeout }} [options]
 */
export function createPasteController(connection, options = {}) {
  const { onBusy = () => {}, onError = () => {},
    setTimer = setTimeout, clearTimer = clearTimeout } = options;
  let connected = false;
  let active = true;
  /** @type {{ cancelled: boolean, shift: boolean, timer: ReturnType<typeof setTimeout> | null, wake: (() => void) | null } | null} */
  let current = null;

  /** @param {NonNullable<typeof current>} operation */
  function releaseShift(operation) {
    if (operation.shift) {
      operation.shift = false;
      try {
        connection.sendKey(SHIFT, null, false);
      } catch (error) {
        if (!operation.cancelled) onError(error);
      }
    }
  }

  function cancel() {
    if (current == null) return;
    const operation = current;
    operation.cancelled = true;
    if (operation.timer != null) clearTimer(operation.timer);
    operation.wake?.();
    releaseShift(operation);
    current = null;
    onBusy(false);
  }

  /** @param {NonNullable<typeof current>} operation */
  function isCurrent(operation) {
    return active && connected && !operation.cancelled && current === operation;
  }

  /** @param {NonNullable<typeof current>} operation */
  function wait(operation) {
    return new Promise(resolve => {
      operation.wake = () => {
        operation.timer = null;
        operation.wake = null;
        resolve(undefined);
      };
      operation.timer = setTimer(operation.wake, 200);
    });
  }

  /** @param {() => string | Promise<string>} readText */
  async function run(readText) {
    if (!active || !connected || current != null) return false;
    const operation = { cancelled: false, shift: false, timer: null, wake: null };
    current = operation;
    onBusy(true);
    try {
      const text = await readText();
      if (!isCurrent(operation)) return false;
      if (text.length > MAX_PASTE_LENGTH) {
        throw new Error(`Максимальная длина текста — ${MAX_PASTE_LENGTH} символов.`);
      }
      const characters = Array.from(text.replace(/\r\n?/g, '\n'));
      // Validate the complete input before sending the first key.
      const keys = characters.map(character => {
        const point = /** @type {number} */ (character.codePointAt(0));
        if ((point < 0x20 && character !== '\n' && character !== '\t') ||
            point === 0x7f || (point >= 0xd800 && point <= 0xdfff)) {
          throw new Error('Текст содержит неподдерживаемые управляющие символы.');
        }
        return {
          keysym: character === '\n' ? RETURN : character === '\t' ? TAB : keysyms.lookup(point),
          shift: /^[A-Z!@#$%^&*()_+{}:"<>?~|]$/.test(character),
        };
      });
      for (let index = 0; index < keys.length; index += 1) {
        if (!isCurrent(operation)) return false;
        const key = keys[index];
        if (key.shift !== operation.shift) {
          operation.shift = key.shift;
          connection.sendKey(SHIFT, null, operation.shift);
        }
        connection.sendKey(key.keysym, null);
        if (index + 1 < keys.length) await wait(operation);
      }
      return true;
    } catch (error) {
      if (isCurrent(operation)) onError(error);
      return false;
    } finally {
      releaseShift(operation);
      if (current === operation) {
        current = null;
        onBusy(false);
      }
    }
  }

  return {
    run,
    /** @param {boolean} value */
    setConnected(value) {
      connected = value;
      if (!value) cancel();
    },
    dispose() {
      active = false;
      connected = false;
      cancel();
    },
  };
}
