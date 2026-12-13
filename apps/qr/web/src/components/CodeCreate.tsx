import { useState, type FormEvent } from 'react';
import { api } from '../api';
import { navigate } from '../router';
import { slugProblem, destinationProblem } from '../validation';
import CodeFields, { DEFAULT_FIELDS, type FieldValues } from './CodeFields';
import QrPreview from './QrPreview';

export default function CodeCreate() {
  const [slug, setSlug] = useState('');
  const [fields, setFields] = useState<FieldValues>(DEFAULT_FIELDS);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const normalized = slug.trim().toLowerCase();
  const slugErr = slug ? slugProblem(slug) : null;

  async function submit(e: FormEvent) {
    e.preventDefault();
    const problem = slugProblem(slug) || destinationProblem(fields.destination);
    if (problem) return setError(problem);
    setBusy(true);
    setError('');
    try {
      await api.createCode({ slug: normalized, ...fields, destination: fields.destination.trim() });
      navigate({ name: 'code', slug: normalized });
    } catch (err) {
      setError(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  }

  return (
    <section>
      <h1>New code</h1>
      <div className="split">
        <form onSubmit={submit}>
          {error && <p className="error" role="alert">{error}</p>}
          <label>Slug
            <span className="prefix"><span>qr.mattagreen.com/</span>
              <input value={slug} onChange={(e) => setSlug(e.target.value)} required maxLength={40} placeholder="card" autoFocus />
            </span>
            {slugErr && <small className="error">{slugErr}</small>}
            <small>One slug per placement (lymans, flipout, pins) shows which placements work. Slugs can't be renamed or deleted later.</small>
          </label>
          <CodeFields value={fields} onChange={setFields} />
          <button disabled={busy}>Create</button>
        </form>
        <QrPreview slug={normalized} colors={fields.colors} ec={fields.error_correction} uppercase={fields.uppercase} />
      </div>
    </section>
  );
}
