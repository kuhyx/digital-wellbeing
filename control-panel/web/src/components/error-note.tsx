import { GLYPH } from "../lib/glyphs.ts";

// A failed read or action: a warning glyph in the danger tone, the error
// itself spoken only (it is a sentence built by the client or the server).
export function ErrorNote({
  error,
}: Readonly<{ error: string }>): React.JSX.Element {
  return (
    <div className="card">
      <div aria-label={error} className="list-row is-danger" role="alert" title="error">
        <span style={{ color: "var(--tone)" }}>{GLYPH.error}</span>
      </div>
    </div>
  );
}
