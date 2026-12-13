import { useMemo } from 'react';
import type { Colors, ErrorCorrection } from '../api';
import { encodedText, makeMatrix, svgDataUri, toSvg } from '../qr';

export default function QrPreview({ slug, colors, ec, uppercase }: { slug: string; colors: Colors; ec: ErrorCorrection; uppercase: boolean }) {
  const { uri, text, version, size, err } = useMemo(() => {
    const text = encodedText(slug || 'example', uppercase);
    try {
      const m = makeMatrix(text, ec);
      return { uri: svgDataUri(toSvg(text, ec, colors, 6)), text, version: m.version, size: m.size, err: '' };
    } catch (e) {
      return { uri: '', text, version: 0, size: 0, err: String(e) };
    }
  }, [slug, colors, ec, uppercase]);

  return (
    <figure className="preview">
      {uri ? <img src={uri} alt={`QR preview for ${text}`} width={240} height={240} /> : <p className="error">{err}</p>}
      <figcaption>
        <code>{text}</code><br />
        <small>Preview. Version {version}, {size}×{size} modules + 4 quiet zone. Downloads are rendered by the server.</small>
      </figcaption>
    </figure>
  );
}
