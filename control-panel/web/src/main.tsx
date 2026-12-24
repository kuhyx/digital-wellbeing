import { StrictMode } from "react";
import { createRoot } from "react-dom/client";
import "@kuhyx/web-ui/tokens.css";
import "@kuhyx/web-ui/components.css";
import "@kuhyx/kuhy-credit";

import "./styles/app.css";
import "./styles/live.css";
import "./styles/shared.css";
import "./styles/table-controls.css";
import "./styles/glyphs.css";
import "./styles/eva.css";
import { App } from "./app.tsx";
import { applySkin, readSkin } from "./lib/skin.ts";

// Before the first render, so a saved Evangelion skin never flashes default.
applySkin(readSkin());

const root = document.querySelector("#root");
if (root !== null) {
  createRoot(root).render(
    <StrictMode>
      <App />
    </StrictMode>,
  );
}
