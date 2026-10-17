/**
 * Parse the two console routes and retain the page's authority, including ports.
 * @param {string} href
 */
export function getConsoleLocation(href) {
  try {
    const page = new URL(href);
    if (page.protocol !== 'http:' && page.protocol !== 'https:') return null;
    const match = page.pathname.match(/^\/vnc\/([^/]+)(\/full)?\/?$/);
    if (match == null) return null;

    const identifier = decodeURIComponent(match[1]);
    if (!identifier || identifier === '.' || identifier === '..' ||
        /[\s/\\?#\u0000-\u001f\u007f]/u.test(identifier)) return null;

    const socket = new URL(`/api/vm/${encodeURIComponent(identifier)}/vnc`, page);
    socket.protocol = page.protocol === 'https:' ? 'wss:' : 'ws:';
    return { url: socket.href, isFull: match[2] != null };
  } catch {
    return null;
  }
}
