// Quick checks for instant feedback in forms. The API is the authority (api/qrcore/validation.py)
// and checks everything again, including the reserved words.
export const SLUG_RE = /^[a-z0-9](?:[a-z0-9-]{0,38}[a-z0-9])?$/;

export function slugProblem(raw: string): string | null {
  const slug = raw.trim().toLowerCase();
  if (!slug) return 'Slug is required.';
  if (slug.startsWith('_') || slug.startsWith('.')) return 'Slugs starting with _ or . are reserved.';
  if (slug.startsWith('admin')) return "Slugs starting with 'admin' are reserved.";
  if (!SLUG_RE.test(slug) || slug.includes('--'))
    return '1-40 characters: a-z, 0-9 and single hyphens, not at the start or end.';
  return null;
}

export function destinationProblem(raw: string): string | null {
  const url = raw.trim();
  if (!url) return 'Destination is required.';
  if (url.length > 2048) return 'Destination is longer than 2048 characters.';
  if (!/^https:\/\//i.test(url)) return 'Destination must start with https://';
  if (/[^\x21-\x7e]/.test(url))
    return 'Destination can only contain plain ASCII. Use a percent-encoded / punycode URL.';
  let parsed: URL;
  try {
    parsed = new URL(url);
  } catch {
    return 'Destination is not a valid URL.';
  }
  if (parsed.username || parsed.password) return "Destination can't contain a username or password.";
  if (parsed.hostname.toLowerCase().replace(/\.$/, '') === 'qr.mattagreen.com')
    return "Destination can't point back at qr.mattagreen.com.";
  return null;
}
