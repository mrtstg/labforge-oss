/**
 * Convert the console's CSS area to remote pixels. Match DPI to device scale
 * so desktop text retains its apparent size on high-density displays.
 * @param {number} width
 * @param {number} height
 * @param {number} [pixelRatio]
 */
export function getDisplaySize(width, height, pixelRatio = 1) {
  const ratio = Number.isFinite(pixelRatio) && pixelRatio > 0
    ? Math.min(4, Math.max(0.5, pixelRatio)) : 1;
  /** @param {number} value @param {number} fallback */
  const dimension = (value, fallback) => Math.min(8192, Math.max(200,
    Math.round((Number.isFinite(value) && value > 0 ? value : fallback) * ratio)));
  return {
    width: dimension(width, 1024),
    height: dimension(height, 768),
    dpi: Math.round(96 * ratio),
  };
}
