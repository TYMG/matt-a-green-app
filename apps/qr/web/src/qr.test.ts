import { describe, expect, it } from 'vitest';
import { encodedText, isFinder, makeMatrix, toSvg } from './qr';
import { destinationProblem, slugProblem } from './validation';

describe('qr preview', () => {
  it('encodes lower and upper', () => {
    expect(encodedText('card', false)).toBe('https://qr.mattagreen.com/card');
    expect(encodedText('flip-out', true)).toBe('HTTPS://QR.MATTAGREEN.COM/FLIP-OUT');
  });
  it('uppercase is never bigger', () => {
    const lower = makeMatrix(encodedText('business-card', false), 'M');
    const upper = makeMatrix(encodedText('business-card', true), 'M');
    expect(upper.size).toBeLessThanOrEqual(lower.size);
  });
  it('applies colors by role', () => {
    const svg = toSvg('https://qr.mattagreen.com/card', 'M', { dark: '#111111', light: '#fafad2', finder_dark: '#ff0000', data_dark: '#0000ff' });
    expect(svg).toContain('fill="#fafad2"');
    expect(svg).toContain('fill="#ff0000"');
    expect(svg).toContain('fill="#0000ff"');
    expect(svg).toContain('fill="#111111"'); // timing/format modules
  });
  it('ignores non-hex colors (no markup injection)', () => {
    const svg = toSvg('x', 'L', { dark: '"/><script>', light: '#fff' });
    expect(svg).not.toContain('<script>');
    expect(svg).toContain('fill="#000000"');
  });
  it('finder regions', () => {
    expect(isFinder(25, 0, 0)).toBe(true);
    expect(isFinder(25, 0, 24)).toBe(true);
    expect(isFinder(25, 24, 0)).toBe(true);
    expect(isFinder(25, 24, 24)).toBe(false);
    expect(isFinder(25, 12, 12)).toBe(false);
  });
});

describe('form checks', () => {
  it('slugs', () => {
    expect(slugProblem('card')).toBeNull();
    expect(slugProblem('Card')).toBeNull();
    expect(slugProblem('-x')).not.toBeNull();
    expect(slugProblem('a--b')).not.toBeNull();
    expect(slugProblem('_x')).not.toBeNull();
  });
  it('destinations', () => {
    expect(destinationProblem('https://mattagreen.com')).toBeNull();
    expect(destinationProblem('http://mattagreen.com')).not.toBeNull();
    expect(destinationProblem('javascript:alert(1)')).not.toBeNull();
    expect(destinationProblem('https://u:p@x.com')).not.toBeNull();
    expect(destinationProblem('https://qr.mattagreen.com/x')).not.toBeNull();
  });
});
