// Side-by-side parity check: legacy Angular build vs this React build.
// Serve both first, e.g.
//   npx vite preview --outDir /tmp/legacy-build/dist/browser --port 4300   (legacy dist)
//   npm run preview                                                        (this app, port 4173)
// then: node scripts/parity-compare.mjs
// Writes old-*.png / new-*.png to docs/parity and prints every element whose
// position, size, own text or key computed styles differ.
import { chromium } from "@playwright/test";
import fs from "node:fs";
const OUT = process.env.OUT ?? new URL("../../../../docs/parity", import.meta.url).pathname;
fs.mkdirSync(OUT, { recursive: true });
const sites = { old: process.env.OLD_URL ?? "http://localhost:4300", new: process.env.NEW_URL ?? "http://localhost:4173" };
const routes = { home: "/", "how-it-works": "/how-it-works" };
const views = { desktop: { width: 1440, height: 900 }, mobile: { width: 390, height: 844 } };
const PROPS = ["display","position","font-family","font-size","font-weight","line-height","color","background-color","background-image","margin","padding","width","height","text-align","white-space","overflow-y"];
const browser = await chromium.launch();
let diffs = 0;
for (const [vn, vp] of Object.entries(views)) for (const [rn, path] of Object.entries(routes)) {
  const snaps = {};
  for (const [sn, base] of Object.entries(sites)) {
    const page = await browser.newPage({ viewport: vp });
    const errs = [];
    page.on("pageerror", e => errs.push(String(e)));
    page.on("console", m => { if (m.type()==="error") errs.push(m.text()); });
    await page.goto(base + path, { waitUntil: "networkidle" });
    await page.waitForTimeout(500);
    await page.screenshot({ path: `${OUT}/${sn}-${rn}-${vn}.png` });
    snaps[sn] = await page.evaluate((PROPS) => {
      const root = document.querySelector(".app__main");
      const out = [];
      for (const el of root.querySelectorAll("*")) {
        if (el.tagName.includes("-") || el.tagName === "ROUTER-OUTLET") continue;
        const r = el.getBoundingClientRect();
        const cs = getComputedStyle(el);
        const own = [...el.childNodes].filter(n => n.nodeType===3).map(n=>n.data).join("|");
        out.push({ tag: el.tagName, cls: el.className, text: own, rect: [r.x, r.y, r.width, r.height].map(v=>Math.round(v)), st: PROPS.map(p => { let v = cs.getPropertyValue(p).replace(/https?:\/\/localhost:\d+/g,""); if (p==="font-family") v=[...new Set(v.split(", "))].join(", "); return v; }) });
      }
      return { out, scrollH: document.querySelector(".hiw")?.scrollHeight ?? document.documentElement.scrollHeight, text: root.innerText };
    }, PROPS);
    snaps[sn].errs = errs;
    await page.close();
  }
  const a = snaps.old, b = snaps.new;
  const label = `${rn}@${vn}`;
  if (a.out.length !== b.out.length) console.log(label, "ELEMENT COUNT", a.out.length, b.out.length);
  if (a.text !== b.text) { console.log(label, "INNERTEXT DIFFERS"); diffs++; }
  if (a.scrollH !== b.scrollH) console.log(label, "scrollHeight", a.scrollH, b.scrollH);
  let n = 0;
  for (let i = 0; i < Math.min(a.out.length, b.out.length); i++) {
    const x = a.out[i], y = b.out[i];
    const pd = PROPS.filter((p, j) => x.st[j] !== y.st[j]).map(p => `${p}: ${x.st[PROPS.indexOf(p)]} -> ${y.st[PROPS.indexOf(p)]}`);
    const issues = [];
    if (x.tag !== y.tag) issues.push(`tag ${x.tag}->${y.tag}`);
    if (x.text !== y.text) issues.push(`text ${JSON.stringify(x.text)} -> ${JSON.stringify(y.text)}`);
    if (x.rect.join() !== y.rect.join()) issues.push(`rect ${x.rect} -> ${y.rect}`);
    if (pd.length) issues.push(...pd);
    if (issues.length && n++ < 8) console.log(label, i, x.tag, x.cls, issues.join("; "));
  }
  diffs += n;
  console.log(label, `elements=${a.out.length}/${b.out.length} mismatches=${n} errs old=${a.errs.length} new=${b.errs.length}`, b.errs.filter(e=>!/fonts|403|ERR_/.test(e)));
}
await browser.close();
console.log("TOTAL element mismatches", diffs);
