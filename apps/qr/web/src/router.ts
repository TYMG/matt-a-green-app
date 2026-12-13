// A tiny router for three screens. Paths live under /admin/ (Vite base); CloudFront rewrites
// /admin/<route> to index.html, so refreshes and bookmarks work.
import { useEffect, useState } from 'react';

const BASE = import.meta.env.BASE_URL.replace(/\/$/, ''); // "/admin"

export type Route = { name: 'list' } | { name: 'new' } | { name: 'code'; slug: string };

export function parse(pathname: string): Route {
  const rest = pathname.startsWith(BASE) ? pathname.slice(BASE.length) : pathname;
  const parts = rest.split('/').filter(Boolean);
  if (parts[0] === 'new') return { name: 'new' };
  if (parts[0] === 'codes' && parts[1]) return { name: 'code', slug: decodeURIComponent(parts[1]) };
  return { name: 'list' };
}

export function href(route: Route): string {
  switch (route.name) {
    case 'new':
      return `${BASE}/new`;
    case 'code':
      return `${BASE}/codes/${encodeURIComponent(route.slug)}`;
    default:
      return `${BASE}/`;
  }
}

export function navigate(route: Route) {
  window.history.pushState(null, '', href(route));
  window.dispatchEvent(new PopStateEvent('popstate'));
}

export function useRoute(): Route {
  const [route, setRoute] = useState<Route>(() => parse(window.location.pathname));
  useEffect(() => {
    const on = () => setRoute(parse(window.location.pathname));
    window.addEventListener('popstate', on);
    return () => window.removeEventListener('popstate', on);
  }, []);
  return route;
}
