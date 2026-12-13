import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import { fileURLToPath } from "node:url";

// Lift-and-shift of the Angular 11 site in /legacy.
// `src/sass` is on the Sass load path, like `stylePreprocessorOptions.includePaths`
// in legacy/angular.json, so `@import "main"` resolves the same way.
export default defineConfig({
  plugins: [react()],
  css: {
    preprocessorOptions: {
      scss: {
        api: "modern-compiler",
        loadPaths: [fileURLToPath(new URL("./src/sass", import.meta.url))],
        // The legacy SCSS uses @import and old color functions; keep it verbatim.
        silenceDeprecations: ["import", "global-builtin", "color-functions"],
      },
    },
  },
  build: {
    outDir: "dist",
    // Keep bundles apart from the legacy /assets/... URLs served from public/.
    assetsDir: "static",
    emptyOutDir: true,
  },
  preview: {
    port: 4173,
    strictPort: true,
  },
});
