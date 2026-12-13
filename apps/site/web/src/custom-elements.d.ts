// Angular's host elements (<mag-root>, <mag-main>, ...) are kept in the DOM so
// the page structure and CSS behave exactly like the Angular build.
import "react";

type HostProps = React.DetailedHTMLProps<React.HTMLAttributes<HTMLElement>, HTMLElement> & {
  "data-nghost"?: string;
};

declare module "react" {
  // eslint-disable-next-line @typescript-eslint/no-namespace
  namespace JSX {
    interface IntrinsicElements {
      "mag-main": HostProps;
      "mag-how-it-works": HostProps;
    }
  }
}
