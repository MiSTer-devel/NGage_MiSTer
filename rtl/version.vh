// The core's version: the menu shows "v" and this date (YYMMDD). It is the
// date of the release the sources belong to, set by hand in the commit that
// starts a release's seed sweep, and not the day of the build. The string is
// part of the logic, so a change of it changes every fit: with it fixed, the
// same sources and fitter seed give the same core on any day
// (docs/BUILDING.md). The framework still writes build_id.v with the
// build's date before every compile; nothing reads it.
`define NGAGE_VERSION "261202"
