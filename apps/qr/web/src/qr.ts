// Client-side QR preview, for instant feedback while editing. The real files (SVG for print,
// PNG for social) come from the API, rendered with segno. Pattern note: both libraries encode the
// same text at the same error-correction level, but each picks its own mask, so the preview can
// differ slightly in its dots from the download. Colors and size match.
import QRCode from 'qrcode';
import type { Colors, ErrorCorrection } from './api';

export const SHORT_HOST = 'qr.mattagreen.com';
export const QUIET_ZONE = 4;

export function encodedText(slug: string, uppercase: boolean): string {
  const text = `https://${SHORT_HOST}/${slug}`;
  return uppercase ? text.toUpperCase() : text;
}

export interface Matrix {
  size: number;
  version: number;
  dark: (row: number, col: number) => boolean;
  /** true for modules that are part of a function pattern (finders, timing, format, ...) */
  reserved: (row: number, col: number) => boolean;
}

export function makeMatrix(text: string, ec: ErrorCorrection): Matrix {
  const qr = QRCode.create(text, { errorCorrectionLevel: ec });
  const m = qr.modules as unknown as { size: number; data: Uint8Array; reservedBit?: Uint8Array };
  return {
    size: m.size,
    version: qr.version,
    dark: (r, c) => m.data[r * m.size + c] === 1,
    reserved: (r, c) => (m.reservedBit ? m.reservedBit[r * m.size + c] === 1 : false),
  };
}

export function isFinder(size: number, r: number, c: number): boolean {
  const near = (v: number) => v < 7;
  const far = (v: number) => v >= size - 7;
  return (near(r) && near(c)) || (near(r) && far(c)) || (far(r) && near(c));
}

const HEX = /^#(?:[0-9a-f]{3}|[0-9a-f]{6})$/i;
function safe(color: string | undefined, fallback: string): string {
  return color && HEX.test(color) ? color : fallback;
}

/** SVG markup with the same color roles segno uses: finder_dark / finder_light for the three
 *  corner eyes, data_dark for data modules, dark for everything else, light for the background. */
export function toSvg(text: string, ec: ErrorCorrection, colors: Colors, scale = 8): string {
  const m = makeMatrix(text, ec);
  const dark = safe(colors.dark, '#000000');
  const light = safe(colors.light, '#ffffff');
  const finderDark = safe(colors.finder_dark, dark);
  const finderLight = safe(colors.finder_light, light);
  const dataDark = safe(colors.data_dark, dark);
  const paths: Record<string, string[]> = {};
  const add = (color: string, r: number, c: number) => {
    (paths[color] ||= []).push(`M${c + QUIET_ZONE} ${r + QUIET_ZONE}h1v1h-1z`);
  };
  for (let r = 0; r < m.size; r++) {
    for (let c = 0; c < m.size; c++) {
      const isDark = m.dark(r, c);
      if (isFinder(m.size, r, c)) {
        if (isDark) add(finderDark, r, c);
        else if (finderLight !== light) add(finderLight, r, c);
      } else if (isDark) {
        add(m.reserved(r, c) ? dark : dataDark, r, c);
      }
    }
  }
  const total = m.size + QUIET_ZONE * 2;
  const px = total * scale;
  const body = Object.entries(paths).map(([color, d]) => `<path fill="${color}" d="${d.join('')}"/>`).join('');
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${px}" height="${px}" viewBox="0 0 ${total} ${total}" shape-rendering="crispEdges"><rect width="${total}" height="${total}" fill="${light}"/>${body}</svg>`;
}

export function svgDataUri(svg: string): string {
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
}

/** For the Google Authenticator setup QR (otpauth://...). Rendered locally, never sent anywhere. */
export function plainQrDataUri(text: string): string {
  return svgDataUri(toSvg(text, 'M', { dark: '#000000', light: '#ffffff' }, 5));
}
