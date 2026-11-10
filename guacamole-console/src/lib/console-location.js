/** @param {string} href */
export function getConsoleLocation(href) {
  try {
    const page = new URL(href);
    if (page.protocol !== 'http:' && page.protocol !== 'https:') return null;
    const match = page.pathname.match(/^\/connection\/([0-9]+)\/console\/?$/);
    if (!match || BigInt(match[1]) < 1n || BigInt(match[1]) > 9223372036854775807n) return null;
    const socket = new URL('/api/guacamole', page);
    socket.protocol = page.protocol === 'https:' ? 'wss:' : 'ws:';
    return { connectionId: BigInt(match[1]).toString(), url: socket.href };
  } catch {
    return null;
  }
}
