import { GLYPH } from "../lib/glyphs.ts";
import { useSkin } from "../lib/skin.ts";

// One glyph in the masthead switches between the default palette and the
// optional Evangelion skin. aria-pressed carries the state for a screen
// reader; the pressed look carries it on screen.
export function SkinToggle(): React.JSX.Element {
  const [skin, toggle] = useSkin();
  return (
    <button
      aria-label="Evangelion theme"
      aria-pressed={skin === "eva"}
      className="skin-toggle icon-btn"
      onClick={toggle}
      title="theme"
      type="button"
    >
      <span aria-hidden="true">{GLYPH.skin}</span>
    </button>
  );
}
