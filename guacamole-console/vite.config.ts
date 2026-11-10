import { defineConfig } from 'vite';
import { svelte } from '@sveltejs/vite-plugin-svelte';

export default defineConfig({
  plugins: [svelte()],
  build: {
    cssCodeSplit: false,
    rollupOptions: {
      output: {
        // Also usable as a classic script in a page containing #app.
        format: 'iife',
        name: 'GuacamoleConsole',
        inlineDynamicImports: true,
        entryFileNames: 'guacamole-console.js',
        assetFileNames: 'guacamole-console.[ext]',
      },
    },
  },
});
