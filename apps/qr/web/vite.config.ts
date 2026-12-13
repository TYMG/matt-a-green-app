import { defineConfig } from 'vitest/config';
import react from '@vitejs/plugin-react';

// Served at https://qr.mattagreen.com/admin/ (CloudFront /admin* -> admin bucket, keys under admin/).
// Runtime settings come from /admin/config.json, written at deploy time from Terraform outputs.
export default defineConfig({
  base: '/admin/',
  plugins: [react()],
  build: {
    outDir: 'dist',
    sourcemap: false,
  },
  test: {
    environment: 'node',
    include: ['src/**/*.test.ts'],
  },
});
