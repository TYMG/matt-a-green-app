import React from "react";
import ReactDOM from "react-dom/client";
import { BrowserRouter } from "react-router-dom";

// Global styles, in the same order as the "styles" array in legacy/angular.json:
// src/styles.scss first, then the Cyborg Bootswatch theme.
import "./styles/styles.scss";
import "./styles/cyborg-bootstrap.min.css";

import App from "./App";

ReactDOM.createRoot(document.querySelector("mag-root") as HTMLElement).render(
  <React.StrictMode>
    <BrowserRouter>
      <App />
    </BrowserRouter>
  </React.StrictMode>
);
