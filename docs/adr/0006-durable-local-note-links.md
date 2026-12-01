# Durable local Note Links

Note Links will open a note, optionally at an H1-H6 heading, in Notess on the same Mac without publishing content or granting access. Unlike name-based Wiki-links, they must survive note moves and renames, heading renames and relocation of the Vault. This is an accepted design, not an implemented capability.

Persist identity in linked Markdown destinations and a small hidden identity file in the Vault; keep remembered Vault locations local to the Mac. Names, paths and a local-only registry cannot reliably identify destinations after external moves and rewrites. Identity metadata travels with the destination, preserving Markdown as the source of truth (ADR 0002), at the cost of modifying linked files and requiring other editors to preserve it. Exact metadata encoding and URL syntax remain implementation details.

## Consequences

- Context menus provide Copy Note Link and Copy Link to Heading, copying a plain URL. Existing Wiki-links remain unchanged; automatic paste conversion, arbitrary selected-text anchors, publishing and cross-device resolution are out of scope.
- Identity is added only when needed. If creating identity or establishing a saved heading destination requires saving, explain that the note's current edits will also be saved and require confirmation before copying. Cancellation or save failure copies nothing; this preserves explicit-save behavior (ADR 0003).
- Brain Notes participate. Notess may maintain their link-identity metadata, but only the Agent maintains their content. Brain Runs must preserve identity metadata for surviving destinations; removed headings are not silently replaced.
- Durability depends on retained identity metadata. Missing destinations or metadata and duplicate destination identities produce explicit errors, never name-based guesses, automatic ID rewrites or replacement notes. Accessible Vault copies with the same identity are likewise ambiguous.
- Opening a link is navigation only: reuse open tabs, resolve headings against current unsaved text, and reveal the target by unfolding its ancestors as needed. Do not reload, save, create files or start Agent operations.
- Confirm switching to another Vault and honor unsaved-change safeguards. If a Vault moved, allow the user to locate it and verify its identity; do not search the whole disk or create a substitute.
