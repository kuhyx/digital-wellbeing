import type { Arming } from "../lib/types.ts";

import { pillFor } from "../lib/arming.ts";
import { ARMING_GLYPH } from "../lib/glyphs.ts";

// A shared status pill: the wash is one channel, the glyph's shape the other;
// the state word is spoken only.
export function StateBadge({
  state,
}: Readonly<{ state: Arming }>): React.JSX.Element {
  return (
    <span
      aria-label={state}
      className={`pill state-mark ${pillFor(state)}`}
      role="img"
    >
      {ARMING_GLYPH[state]}
    </span>
  );
}
