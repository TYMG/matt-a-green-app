import { useEffect, useState, type FormEvent } from 'react';
import { api, type Code, type RenderListing, type RenderResult } from '../api';
import { destinationProblem } from '../validation';
import CodeFields, { type FieldValues } from './CodeFields';
import QrPreview from './QrPreview';
import StatsView from './StatsView';

function toFields(c: Code): FieldValues {
  return {
    destination: c.destination,
    label: c.label || '',
    notes: c.notes || '',
    placement: c.placement || '',
    colors: c.colors,
    error_correction: c.error_correction || 'M',
    uppercase: !!c.uppercase,
  };
}

export default function CodeDetail({ slug }: { slug: string }) {
  const [code, setCode] = useState<Code | null>(null);
  const [fields, setFields] = useState<FieldValues | null>(null);
  const [error, setError] = useState('');
  const [notice, setNotice] = useState('');
  const [warnings, setWarnings] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);
  const [rendered, setRendered] = useState<RenderResult | null>(null);
  const [library, setLibrary] = useState<RenderListing | null>(null);
  const [pngScale, setPngScale] = useState(16);

  useEffect(() => {
    api.getCode(slug)
      .then((r) => { setCode(r.code); setFields(toFields(r.code)); })
      .catch((e) => setError(e.message));
  }, [slug]);

  async function act(fn: () => Promise<void>) {
    setBusy(true);
    setError('');
    setNotice('');
    try {
      await fn();
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  }

  if (error && !code) return <p className="error">{error}</p>;
  if (!code || !fields) return <p>Loading…</p>;

  const dirty = JSON.stringify(fields) !== JSON.stringify(toFields(code));
  const patternChanged = fields.error_correction !== code.error_correction || fields.uppercase !== !!code.uppercase;

  const save = (e: FormEvent) => {
    e.preventDefault();
    const problem = destinationProblem(fields.destination);
    if (problem) return setError(problem);
    act(async () => {
      const r = await api.updateCode(slug, { ...fields, destination: fields.destination.trim() });
      setCode(r.code);
      setFields(toFields(r.code));
      setWarnings(r.warnings);
      setRendered(null);
      setNotice('Saved. Destination changes apply to the very next scan.');
    });
  };

  const setActive = (active: boolean) => act(async () => {
    if (!active && !window.confirm(`Deactivate ${slug}? Scans will go to mattagreen.com until you reactivate it. Nothing is deleted.`)) return;
    const r = active ? await api.updateCode(slug, { active: true }) : await api.deactivate(slug);
    setCode(r.code);
    setFields(toFields(r.code));
    setNotice(active ? 'Reactivated.' : 'Deactivated. Scans now go to mattagreen.com.');
  });

  const render = () => act(async () => {
    const r = await api.render(slug, pngScale);
    setRendered(r);
    setWarnings(r.warnings);
  });

  const loadLibrary = () => act(async () => setLibrary(await api.renders(slug)));

  return (
    <section>
      <div className="row between">
        <h1>{slug} {!code.active && <span className="badge">deactivated</span>}</h1>
        <div>
          {code.active
            ? <button className="danger" disabled={busy} onClick={() => setActive(false)}>Deactivate</button>
            : <button disabled={busy} onClick={() => setActive(true)}>Reactivate</button>}
        </div>
      </div>
      <p><code>{code.short_url}</code> → <a href={code.destination} target="_blank" rel="noopener noreferrer">{code.destination}</a></p>
      <p>{code.scan_count} scans · created {code.created_at.slice(0, 10)} · updated {code.updated_at.slice(0, 10)}</p>
      {error && <p className="error" role="alert">{error}</p>}
      {notice && <p className="notice">{notice}</p>}
      {warnings.map((w) => <p key={w} className="warning">{w}</p>)}

      <div className="split">
        <form onSubmit={save}>
          <h2>Edit</h2>
          <CodeFields value={fields} onChange={setFields} />
          {patternChanged && <p className="warning">Error correction / capitals change the printed pattern for new downloads. Codes already printed keep working.</p>}
          <button disabled={busy || !dirty}>Save</button>{' '}
          {dirty && <button type="button" className="link" onClick={() => setFields(toFields(code))}>Undo changes</button>}
        </form>
        <div>
          <QrPreview slug={slug} colors={fields.colors} ec={fields.error_correction} uppercase={fields.uppercase} />
          <h2>Download</h2>
          {dirty && <p className="warning">Save first: downloads use the saved recipe.</p>}
          <label>PNG size
            <select value={pngScale} onChange={(e) => setPngScale(Number(e.target.value))}>
              <option value={8}>Small (8 px per module)</option>
              <option value={16}>Medium (16 px per module)</option>
              <option value={32}>Large (32 px per module)</option>
            </select>
          </label>
          <button disabled={busy || dirty} onClick={render}>Render SVG + PNG</button>
          {rendered && (
            <div className="rendered">
              <img src={rendered.png_preview_url} alt="Rendered PNG" width={200} height={200} />
              <p>
                <a href={rendered.svg_url}>Download SVG (print)</a> · <a href={rendered.png_url}>Download PNG (social)</a>
                <br /><small>Links work for {Math.round(rendered.expires_in / 60)} minutes. Version {rendered.qr.version}, {rendered.qr.mode} mode.</small>
              </p>
            </div>
          )}
          <p><button className="link" disabled={busy} onClick={loadLibrary}>Earlier renders</button></p>
          {library && (library.renders.length === 0 ? <p>None yet.</p> : (
            <ul>
              {library.renders.map((r) => (
                <li key={r.version}>
                  {String(r.rendered_at).slice(0, 16).replace('T', ' ')} ({r.version}){' '}
                  {r.svg_url && <a href={r.svg_url}>SVG</a>} {r.png_url && <a href={r.png_url}>PNG</a>}
                </li>
              ))}
            </ul>
          ))}
        </div>
      </div>

      <StatsView slug={slug} />
    </section>
  );
}
