import { useEffect, useState } from 'react';
import { api, type Stats } from '../api';

function Table({ title, rows, k }: { title: string; rows: { count: number }[]; k: string }) {
  return (
    <div>
      <h3>{title}</h3>
      {rows.length === 0 ? <p>—</p> : (
        <table>
          <tbody>
            {rows.map((r) => (
              <tr key={String((r as Record<string, unknown>)[k])}>
                <td>{String((r as Record<string, unknown>)[k])}</td>
                <td className="num">{r.count}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}

export default function StatsView({ slug }: { slug: string }) {
  const [days, setDays] = useState(90);
  const [stats, setStats] = useState<Stats | null>(null);
  const [error, setError] = useState('');

  useEffect(() => {
    setStats(null);
    api.stats(slug, days).then(setStats).catch((e) => setError(e.message));
  }, [slug, days]);

  return (
    <section className="stats">
      <div className="row between">
        <h2>Scans</h2>
        <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
          <option value={7}>Last 7 days</option>
          <option value={30}>Last 30 days</option>
          <option value={90}>Last 90 days</option>
          <option value={365}>Last year</option>
          <option value={730}>Last 2 years</option>
        </select>
      </div>
      {error && <p className="error">{error}</p>}
      {!stats ? <p>Loading…</p> : (
        <>
          <p>{stats.scan_count} scans all time · {stats.detailed_scans} with details in this period{stats.truncated ? ' (first 50,000 only)' : ''}.</p>
          <div className="grid">
            <Table title="By day" rows={stats.by_day} k="day" />
            <Table title="By device" rows={stats.by_device} k="device" />
            <Table title="By city" rows={stats.by_city} k="city" />
            <Table title="By country" rows={stats.by_country} k="country" />
          </div>
        </>
      )}
    </section>
  );
}
