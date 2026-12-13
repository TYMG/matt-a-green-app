import { accessToken } from './auth';
import { getConfig } from './config';

export interface Colors {
  dark: string;
  light: string;
  finder_dark?: string;
  finder_light?: string;
  data_dark?: string;
}

export type ErrorCorrection = 'L' | 'M' | 'Q' | 'H';

export interface Code {
  slug: string;
  destination: string;
  colors: Colors;
  error_correction: ErrorCorrection;
  uppercase: boolean;
  label: string;
  notes: string;
  placement: string;
  created_at: string;
  updated_at: string;
  active: boolean;
  scan_count: number;
  short_url: string;
  encoded_text: string;
}

export interface RenderResult {
  version: string;
  encoded_text: string;
  qr: { version: number; modules: number; mode: string };
  svg_url: string;
  png_url: string;
  png_preview_url: string;
  expires_in: number;
  warnings: string[];
}

export interface RenderListing {
  renders: { version: string; rendered_at: string; svg_url?: string; png_url?: string }[];
}

export interface Stats {
  scan_count: number;
  days: number;
  detailed_scans: number;
  truncated: boolean;
  by_day: { day: string; count: number }[];
  by_device: { device: string; count: number }[];
  by_city: { city: string; count: number }[];
  by_country: { country: string; count: number }[];
}

export class ApiError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

let onUnauthorized: () => void = () => {};
export function setUnauthorizedHandler(fn: () => void) {
  onUnauthorized = fn;
}

async function call<T>(method: string, path: string, body?: unknown): Promise<T> {
  const token = await accessToken();
  if (!token) {
    onUnauthorized();
    throw new ApiError(401, 'Signed out.');
  }
  const res = await fetch(`${getConfig().apiBase}${path}`, {
    method,
    headers: { Authorization: `Bearer ${token}`, ...(body !== undefined ? { 'Content-Type': 'application/json' } : {}) },
    body: body !== undefined ? JSON.stringify(body) : undefined,
    cache: 'no-store',
  });
  let data: unknown = null;
  try {
    data = await res.json();
  } catch {
    /* empty body */
  }
  if (res.status === 401) {
    onUnauthorized();
  }
  if (!res.ok) {
    const msg = (data as { error?: string; message?: string } | null)?.error
      || (data as { message?: string } | null)?.message
      || `Request failed (${res.status})`;
    throw new ApiError(res.status, msg);
  }
  return data as T;
}

const enc = encodeURIComponent;

export const api = {
  listCodes: () => call<{ codes: Code[] }>('GET', '/codes'),
  getCode: (slug: string) => call<{ code: Code }>('GET', `/codes/${enc(slug)}`),
  createCode: (input: Partial<Code>) => call<{ code: Code; warnings: string[] }>('POST', '/codes', input),
  updateCode: (slug: string, input: Partial<Code>) =>
    call<{ code: Code; warnings: string[] }>('PUT', `/codes/${enc(slug)}`, input),
  deactivate: (slug: string) => call<{ code: Code; note: string }>('DELETE', `/codes/${enc(slug)}`),
  stats: (slug: string, days: number) => call<Stats>('GET', `/codes/${enc(slug)}/stats?days=${days}`),
  render: (slug: string, pngScale = 16) => call<RenderResult>('POST', `/codes/${enc(slug)}/render`, { png_scale: pngScale }),
  renders: (slug: string) => call<RenderListing>('GET', `/codes/${enc(slug)}/renders`),
};
