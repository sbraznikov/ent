# ent: working rules

Every change is judged first on speed, low resource use and efficiency. A feature that makes
typing, scrolling, launch or memory noticeably worse is not done, even if it works.

## Budgets (Release, 13 MB / 200k-line buffer, `Scripts/profile.sh`)

- Typing latency: p50 ≤ 3 ms, p99 ≤ 5 ms per key. Nothing on the keystroke path may be O(buffer).
- Launch to first input: ≤ 0.7 s.
- CPU at rest: 0 %. No timers, polling or animations while idle.
- Main-thread work per run-loop pass: ≤ 8 ms (`Highlighter.sliceBudget`). Longer work is sliced
  or moved off the main thread.
- Autosave on the main thread: ≤ 10 ms (a UTF-16 copy only; encoding and disk I/O in `BufferWriter`).
- Live heap after Open → Clear → Undo of a large file stays bounded (10 MB undo budget).

## Rules that came from real regressions

- Never read text-storage attributes inside `processEditing`/`didProcessEditing`: it fixes
  attributes across the whole buffer (ms per read). Keep derived state (like `FenceIndex`) instead.
- Use `storage.mutableString`, not `storage.string` (no copy).
- Never enumerate all TextKit 2 layout fragments or force full layout: it creates objects for
  every paragraph (GBs). Work with the viewport only.
- Parsing must be linear in the line length; no backtracking regexes on user text.
- Large work runs visible text first, in time-budgeted slices, and only on what changed.
- Set attributes once per run; skip unchanged attributes; cache attribute dictionaries.
- File I/O and encoding never on the main thread (except the synchronous test paths).
- Avoid small allocations in hot loops (per-character `String`s, temporary arrays per line).

## Workflow

- Before and after a change that touches editing, highlighting, scrolling, saving or launch,
  run `Scripts/profile.sh` and compare with the budgets above; report the numbers.
- Measure memory with `malloc_zone_statistics` (live heap), not `phys_footprint`; wrap
  measured steps in `autoreleasepool`.
- `Scripts/selftest.sh` and the unit tests must pass; Release builds with no warnings.
- Prefer system components (NSTextView, system colours, system spell checking) over new
  dependencies. No new third-party dependencies without a clear performance reason.
