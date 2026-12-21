# foblet

## Verification

Before calling work on foblet complete, verify it with
[verify-foblet](.agents/skills/verify-foblet/SKILL.md). Run
`.agents/skills/verify-foblet/bin/verify up`. For a bug, drive the feature that shows it
before the fix, and see it fail. Update the recipes for behavior the change adds, alters
or removes. Drive only the changed behavior while working. Finish each drive
before editing or reviewing. Wait for every reviewer before editing or driving.
The outer caller owns one final regression after all reviews and simplification.
Inspect `verify affected --dry`, then run `verify affected` once with any extra
`--include <feature>` choices. Resolve failures and run `verify down` at the end. `verify affected` skips validated reference-only edits and drives changed recipes and the
features that check the code it edited. Run `verify all` only when asked. A refactor is
verified too, even though it is meant to change no behavior.

Never attach to or change services and data the verification did not create. Never run
foblet on this machine itself: it needs root and changes the machine; the skill runs it in
containers of its own. Report each driven feature as pass, fail or blocked, include proof
for the feature of the change (a short verbatim response, output, or log excerpt, with
absolute paths checked after `verify down`), and report cleanup failures separately.

Run the focused checks relevant to the change as well:

- Tests: none (the repo has no test suite); `go build ./...`
- Lint and type checks: `go vet ./...` and `gofmt -l .` (prints nothing when clean)

`/verify-foblet full` drives every feature, repairs the failing ones and records what no recipe
covers. `/maintain-project-verification-skill` brings this skill up to date with its generator.
