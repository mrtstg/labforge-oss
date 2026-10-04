declare module '@novnc/novnc/lib/input/keysymdef.js' {
  interface Keysyms {
    lookup(codepoint: number): number;
  }
  const keysyms: Keysyms & { default?: Keysyms };
  export default keysyms;
}
