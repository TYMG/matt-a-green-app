import { Route, Routes } from "react-router-dom";
import Main from "./pages/Main";
import HowItWorks from "./pages/HowItWorks";
import "./app.scoped.scss";

// Port of legacy/src/app/app.component.html (the navbar component was declared
// but never rendered, so it is not ported). Routes mirror app-routing.module.ts.
export default function App() {
  return (
    <div className="app__main flex-r">
      <div className="app__main-content">
        <Routes>
          <Route path="/" element={<Main />} />
          <Route path="/how-it-works" element={<HowItWorks />} />
        </Routes>
      </div>
    </div>
  );
}
