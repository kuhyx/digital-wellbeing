import { useCallback, useState } from "react";

// The optional look. "default" is the shared kuhy palette; "eva" is an
// Evangelion control-room restyle (styles/eva.css) that only remaps tokens,
// so every component renders the same markup under either skin.
export type Skin = "default" | "eva";

export const SKIN_KEY = "control-panel-skin";

function isSkin(value: unknown): value is Skin {
  return value === "default" || value === "eva";
}

export function readSkin(): Skin {
  try {
    const stored = globalThis.localStorage.getItem(SKIN_KEY);
    return isSkin(stored) ? stored : "default";
  } catch {
    // Storage can be off (private mode, a locked-down profile): fall back.
    return "default";
  }
}

// The skin rides on <html data-skin>, so the CSS can restyle the whole page,
// body background included. The default skin removes the attribute.
export function applySkin(skin: Skin): void {
  if (skin === "default") {
    delete document.documentElement.dataset.skin;
  } else {
    document.documentElement.dataset.skin = skin;
  }
}

export function storeSkin(skin: Skin): void {
  try {
    globalThis.localStorage.setItem(SKIN_KEY, skin);
  } catch {
    // Not persisted, but the page still switches for this visit.
  }
}

export function useSkin(): readonly [Skin, () => void] {
  const [skin, setSkin] = useState<Skin>(readSkin);
  const toggle = useCallback(() => {
    const next: Skin = skin === "eva" ? "default" : "eva";
    applySkin(next);
    storeSkin(next);
    setSkin(next);
  }, [skin]);
  return [skin, toggle] as const;
}
