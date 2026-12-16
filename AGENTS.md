# foblet

## Verification

Before calling work on foblet complete, verify it with
[verify-foblet](.agents/skills/verify-foblet/SKILL.md). Run
`.agents/skills/verify-foblet/bin/verify up`. For a bug, drive the feature that shows it
before the fix, and see it fail. Update the recipes for behavior the change adds, alters
or removes. Drive only that feature until it passes. Then run `verify affected` once,
drive by name the features it lists that your change alters, fix failures, and run
`verify down` at the end. `verify affected` skips validated reference-only edits and drives changed recipes and the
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
