import type { Arming } from "../lib/types.ts";

import { toneClass } from "../lib/arming.ts";
import { ARMING_GLYPH } from "../lib/glyphs.ts";

// A state glyph: its colour is one channel, its shape the other;
// the state word is spoken only.
export function StateBadge({
  state,
}: Readonly<{ state: Arming }>): React.JSX.Element {
  return (
    <span
      aria-label={state}
      className={`state-mark ${toneClass(state)}`}
      role="img"
    >
      {ARMING_GLYPH[state]}
    </span>
  );
}
