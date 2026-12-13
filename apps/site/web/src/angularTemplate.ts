// Turns a static Angular component template into plain HTML that renders the
// same way Angular 11 rendered it:
//  - [routerLink]="['/x']" becomes href="/x" (marked data-router-link so the
//    page can handle the click client-side, like Angular's router did);
//  - whitespace is handled like Angular's default preserveWhitespaces: false:
//    whitespace-only text nodes are dropped and runs of whitespace collapse to
//    one space, except inside <pre>.
const WS_CHARS =
  " \\f\\n\\r\\t\\v\\u1680\\u180e\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000\\ufeff";
const NO_WS = new RegExp(`[^${WS_CHARS}]`);
const WS_RUN = new RegExp(`[${WS_CHARS}]{2,}`, "g");

export function angularTemplateToHtml(template: string): string {
  const withLinks = template.replace(
    /\[routerLink\]="\['([^']*)'\]"/g,
    (_m, path: string) => `href="/${path.replace(/^\//, "")}" data-router-link=""`
  );

  const tpl = document.createElement("template");
  tpl.innerHTML = withLinks;

  const walker = document.createTreeWalker(tpl.content, NodeFilter.SHOW_TEXT);
  const remove: Text[] = [];
  for (let n = walker.nextNode() as Text | null; n; n = walker.nextNode() as Text | null) {
    if (n.parentElement?.closest("pre")) continue;
    if (!NO_WS.test(n.data)) remove.push(n);
    else n.data = n.data.replace(WS_RUN, " ");
  }
  remove.forEach((n) => n.remove());

  return tpl.innerHTML;
}
