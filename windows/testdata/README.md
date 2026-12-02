# Test data

These files contain no personal data. They are fixtures for the Go tests and
document the JSON shapes shared with the macOS client.

- `workbench-modern.json`: the current `{"cards":[...]}` workbench shape with a
  two-card group, a collapsed card and a UTF-16 placeholder style.
- `workbench-legacy.json`: the old `{"entries":[...]}` shape. The Go decoder
  must migrate it to flat cards and keep the group.
- `quickball.json`: an old quick ball payload with three slots, a disabled
  switch and the macOS hotkey fields that Windows must not rewrite.
- `version-scenario.json`: a small version graph with a side branch, a working
  base and a gap in `prompt_id/number` ordering; the rules test uses it for fold,
  archive and remove eligibility.
