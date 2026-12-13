import { useEffect, useState } from 'react';
import { api, type Code } from '../api';
import Link from './Link';

export default function CodeList() {
  const [codes, setCodes] = useState<Code[] | null>(null);
  const [error, setError] = useState('');
  const [showInactive, setShowInactive] = useState(true);

  useEffect(() => {
    api.listCodes().then((r) => setCodes(r.codes)).catch((e) => setError(e.message));
  }, []);

  if (error) return <p className="error">{error}</p>;
  if (!codes) return <p>Loading…</p>;
  const shown = showInactive ? codes : codes.filter((c) => c.active);

  return (
    <section>
      <div className="row between">
        <h1>Codes</h1>
        <Link to={{ name: 'new' }} className="button">New code</Link>
      </div>
      <label className="inline"><input type="checkbox" checked={showInactive} onChange={(e) => setShowInactive(e.target.checked)} /> Show deactivated</label>
      {shown.length === 0 ? <p>No codes yet.</p> : (
        <table>
          <thead><tr><th>Slug</th><th>Destination</th><th>Label / placement</th><th className="num">Scans</th><th>Active</th></tr></thead>
          <tbody>
            {shown.map((c) => (
              <tr key={c.slug} className={c.active ? '' : 'inactive'}>
                <td><Link to={{ name: 'code', slug: c.slug }}>{c.slug}</Link></td>
                <td className="url" title={c.destination}>{c.destination}</td>
                <td>{[c.label, c.placement].filter(Boolean).join(' · ')}</td>
                <td className="num">{c.scan_count}</td>
                <td>{c.active ? 'yes' : 'no'}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </section>
  );
}
