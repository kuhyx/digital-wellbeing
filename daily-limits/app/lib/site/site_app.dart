/// Whether this is the public browser build (scripts/build_site_app.sh).
///
/// A const, so the compiler drops the sync sign-in from that build.
library;

/// True only in the public browser build.
const bool siteApp = bool.fromEnvironment('SITE_APP');
