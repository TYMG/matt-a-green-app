# mattagreen.com — personal site (React)

Lift-and-shift of the Angular 11 site (formerly in `/legacy`, now only in git history: see
`master`) to Vite + React + TypeScript.
Same pages, text, images, styles and URLs: `/` and `/how-it-works`.

## Run

```sh
npm install
npm run dev        # dev server on http://localhost:5173
npm run build      # type-check + production build into dist/
npm run preview    # serve dist/ on http://localhost:4173
npm test           # build, then Playwright (Chromium) tests against `vite preview`
```

First time on a new machine: `npx playwright install chromium`.

## How the port is laid out

- `index.html` — same `<title>`, meta tags, favicon and Google Fonts link as `legacy/src/index.html`.
- `public/` — `favicon.ico` and `assets/**` copied unchanged, so every `/assets/...` URL
  (images, the resume PDF, the Bootswatch CSS) is the same as before. Built JS/CSS goes to
  `dist/static/` so it never mixes with those.
- `src/styles/` — global styles in the same order as `angular.json`: `styles.scss`, then the
  Cyborg Bootswatch theme (Bootstrap 4.1.3). Bootstrap's JS (jQuery/Tether) is not included:
  nothing on the site used it.
- `src/sass/` — the legacy Sass partials, verbatim, on the Sass load path.
- `src/pages/*.component.scss` — the legacy component styles, verbatim. Each `*.scoped.scss`
  nests one under its host element (`<mag-main>`, `<mag-how-it-works>`, `<mag-root>`) to
  reproduce Angular's emulated view encapsulation, which is what made them beat Bootstrap.
- `src/pages/how-it-works.component.html` — the legacy template, verbatim, rendered as
  static HTML (see `src/angularTemplate.ts` for the routerLink and whitespace handling).
- `scripts/parity-compare.mjs` — compares this build to a legacy build, element by element,
  and writes screenshots to `docs/parity/`.

Deep links: routing is client-side (`BrowserRouter`); the host must serve `index.html` for
unknown paths (CloudFront 403/404 → `/index.html`, status 200).
