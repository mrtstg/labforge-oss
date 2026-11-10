export const MAX_TYPED_LENGTH = 1000;
export const MAX_CLIPBOARD_LENGTH = 65536;

/** @param {string} text */
export function textKeysyms(text) {
  const characters = Array.from(text.replace(/\r\n?/g, '\n'));
  if (characters.length > MAX_TYPED_LENGTH) {
    throw new Error(`Вставка клавишами ограничена ${MAX_TYPED_LENGTH} символами.`);
  }
  return characters.map(character => {
    const point = /** @type {number} */ (character.codePointAt(0));
    if (point === 10) return 0xff0d;
    if (point === 9) return 0xff09;
    if (point < 32 || (point >= 127 && point < 160) || (point >= 0xd800 && point <= 0xdfff)) {
      throw new Error('Текст содержит неподдерживаемые управляющие символы.');
    }
    return point <= 255 ? point : 0x01000000 | point;
  });
}
