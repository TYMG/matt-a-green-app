import { Link } from "react-router-dom";
import "./main.scoped.scss";

// Port of legacy/src/app/main/main.component.html. Markup, text, links and
// image paths are unchanged (including the original mailto href and alt text).
// The {" ... "} strings keep the single leading/trailing space Angular left in
// those text nodes, so the DOM text matches the old site exactly.
export default function Main() {
  return (
    <mag-main data-nghost="main">
      <div id="main" className="main">
        <div id="main-content" className="main-content">
          <div className="content flex">
            <h1 className="content-name">
              Matt <span className="moss">Green</span>
            </h1>
            <h2 id="content-title" className="content-title">
              {" Software Developer "}
            </h2>
            <h2 id="content-email">
              <a className="content-email" href="mailto:someone@yoursite.com">
                verde.mateo.a@gmail.com
              </a>
            </h2>
          </div>
          <div className="social flex-r">
            <a href="https://github.com/TYMG">
              <img
                className="img-fluid image"
                alt="github-icon"
                src="assets/images/icons/github-icon.png"
              />
            </a>
            <a href="https://www.linkedin.com/in/mattalangreen/">
              <img
                className="img-fluid image"
                alt="github-icon"
                src="assets/images/icons/linkedin-icon.png"
              />
            </a>
          </div>
        </div>

        <div className="main-footer moss" id="main-footer">
          <p>{" Powered by Amazon Web Services. "}</p>
          <div>
            <Link to="/how-it-works">{" Curious? Click Me! See How! "}</Link>
          </div>
        </div>
      </div>
    </mag-main>
  );
}
