import { useCallback, type MouseEvent } from "react";
import { useNavigate } from "react-router-dom";
import template from "./how-it-works.component.html?raw";
import { angularTemplateToHtml } from "../angularTemplate";
import "./how-it-works.scoped.scss";

// legacy/src/app/how-it-works/how-it-works.component.html is kept verbatim
// (copied next to this file) and rendered as static HTML, so the escaped code
// blocks (&#123; &quot; ...) and all text come out exactly as before.
const html = angularTemplateToHtml(template);

export default function HowItWorks() {
  const navigate = useNavigate();

  // The template's only router link is the "Back" link: keep it client-side.
  const onClick = useCallback(
    (e: MouseEvent<HTMLElement>) => {
      const a = (e.target as HTMLElement).closest("a[data-router-link]");
      if (!a || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
      e.preventDefault();
      navigate(a.getAttribute("href") ?? "/");
    },
    [navigate]
  );

  return (
    <mag-how-it-works
      data-nghost="how-it-works"
      onClick={onClick}
      dangerouslySetInnerHTML={{ __html: html }}
    />
  );
}
