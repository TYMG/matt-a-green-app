import { useEffect, useState } from 'react';
import { loadConfig } from './config';
import { initAuth, isSignedIn, signOut } from './auth';
import { setUnauthorizedHandler } from './api';
import { useRoute } from './router';
import Login from './components/Login';
import CodeList from './components/CodeList';
import CodeCreate from './components/CodeCreate';
import CodeDetail from './components/CodeDetail';
import Link from './components/Link';

type State = 'loading' | 'signedOut' | 'signedIn' | { error: string };

export default function App() {
  const [state, setState] = useState<State>('loading');
  const route = useRoute();

  useEffect(() => {
    (async () => {
      try {
        const cfg = await loadConfig();
        initAuth(cfg);
        setUnauthorizedHandler(() => setState('signedOut'));
        setState((await isSignedIn()) ? 'signedIn' : 'signedOut');
      } catch (err) {
        setState({ error: err instanceof Error ? err.message : String(err) });
      }
    })();
  }, []);

  if (state === 'loading') return <main className="page"><p>Loading…</p></main>;
  if (typeof state === 'object') return <main className="page"><p className="error">{state.error}</p></main>;
  if (state === 'signedOut') return <Login onSignedIn={() => setState('signedIn')} />;

  return (
    <>
      <header className="top">
        <Link to={{ name: 'list' }} className="brand">qr.mattagreen.com</Link>
        <nav>
          <Link to={{ name: 'list' }}>Codes</Link>
          <Link to={{ name: 'new' }}>New code</Link>
          <button className="link" onClick={async () => { await signOut(); setState('signedOut'); }}>Sign out</button>
        </nav>
      </header>
      <main className="page">
        {route.name === 'list' && <CodeList />}
        {route.name === 'new' && <CodeCreate />}
        {route.name === 'code' && <CodeDetail key={route.slug} slug={route.slug} />}
      </main>
    </>
  );
}
