---
name: verify-foblet
description: "Use before calling any work on foblet done, and when asked to verify foblet, test it end to end, record its features, or run /verify-foblet full."
---

# Verify foblet

The user explicitly requests the drivers that `PROJECT.md` names for every step of this
skill, including runs you start yourself. Do not use the host's integrated browser, preview
or computer-use tools. If a driver breaks, repair it or report a blocker; do not switch
drivers. The one exception is a step that needs the user watching, such as a manual login:
ask first, then return to the driver.

This file is shipped by `create-project-verification-skill` and is replaced on upgrade. The
project's own facts are in `PROJECT.md`: read it once before your first command. Run every
command from the repository root. `verify` below is `.agents/skills/verify-foblet/bin/verify`,
and other paths are relative to `.agents/skills/verify-foblet/`.

## Words used here

- **Feature:** one thing a user can do: a screen, a route group, a command, a job.
  **Recipe:** the bash script `features/<feature>.sh` that drives one feature.
- **Drive:** run recipes against the live app. `verify all` drives every feature at once.
- **Run's environment:** the app and services this skill starts for itself, from `verify up`
  to `verify down`. **Lanes** are extra copies of it for features marked `# alone`.
- **Summary line:** the one line `verify` prints per feature: a pass with its time, or the
  step, command and error where it failed.
- **Feature of the change:** the feature whose steps fail before a change and pass after
  it.
- **Recorder:** a subagent that writes the recipes of one area of the app.

## Modes

- `/verify-foblet` (default): [Check a change](#check-a-change).
- `/verify-foblet full`: drive every feature, repair the failing ones, and record what no
  recipe covers. Follow `FULL.md`.

A request with the same meaning, such as "update the verification map" for `full`, picks the
same mode.

## Check a change

At isolation level `checks-only` there is no live drive: run the focused checks `PROJECT.md`
names, and report every feature `blocked: no isolation`. Otherwise:

1. **Size the check to what could go wrong**, not to the lines or files changed. Take the
   first row that would show this change broken. A change with several parts can need a row
   for each part.

   | The change | The check |
   |---|---|
   | Nothing a user, client or job can notice: comments, types, formatting, tests, a rename the compiler checks | No drive. Run the focused checks in `PROJECT.md` |
   | Only how something looks or reads: a text, color, spacing, icon, order, or a button moved or removed with its action unchanged | One [`verify look`](#look): open what changed once and save a screenshot or the output |
   | One result, at a step you can name: a validation rule, a field, a message with a condition, where a link leads | `verify <feature> --until "<step>"`, the last step that checks the result |
   | How something works: logic, data, permissions, state, timing, or a refactor of them | `verify <feature>` for each feature with a result that could come out differently |

   An edited recipe is not a reason to drive it. When a change only moves a way in, such as a
   menu entry, update the recipes that pass through it, drive the first steps of one of them,
   and report the others as edited, not run.
2. **Find the feature of the change** before you write code, unless the check is a look.
   - **A bug.** Find the one feature that shows it most directly, with `verify list` or
     by searching the recipes for the screen, route, command or message of the report. Run
     `verify up` and drive it, with `--until` the step that shows the bug. It must fail
     there. When it passes, no step sees the bug: add that step, to this feature or to a new
     one, and drive it until it fails for the reason the report gives.
   - **New or altered behavior.** Write or edit `features/<feature>.sh` for it as
     [Recipes](#recipes) says, as part of the change, like tests. A whole new feature or
     screen can go to a recorder: `FULL.md` says how to start one.
   - **A change meant to alter no behavior**, such as a refactor, has no such feature. Go on
     with step 3.
3. **Make the change, and loop on that one check.** After every code change run `verify up`,
   then the look or the feature, and nothing else.
   - `verify up` reuses the run's environment when it is already up. It restarts the
     app, plus any dependency whose files changed: each runs the code it started with.
     Keep the environment up for the whole task.
   - `verify up` prints `no app restart` when it left the app running, because the app's
     dev server reloads every file you changed (the skill's `reloads` file lists those
     folders). It sees only files git tracks or would add. After a change to a file git
     ignores, such as a local env file, run `verify down` first.
   - The environment also keeps what earlier code did to it, such as the migrations it
     applied. When a change or a rebase alters one of those (edits, renames or renumbers an
     applied migration, or adds one before it), run `verify down` first, so `verify up`
     starts from the new code.
   - Save proof of the new or fixed state to `$EVIDENCE/` so your report can show it: a
     `.png` screenshot for a UI, or the response, command output, or log excerpt for an API,
     CLI, or job.
4. **Pick what else the change could break**, once, when the change is finished and reviewed.
   Under a review workflow, only the outer caller does this, after the final review. Wait for
   every reviewer before driving, and for every drive before editing.
   - Write down each result a user, client or job would get differently because of the diff.
     For a change meant to alter nothing, write the result it would break first if it were
     wrong. Follow the change past the edited file, such as to a screen that shows what a
     changed writer stored.
   - Run `verify affected`. It lists the recipes that check code near the change, each with
     the checks to weigh, their step, and how long the last drive took to reach it. It
     drives nothing, and being listed is no reason to drive.
   - Pick a feature only when you can name one of its checks that could now come out
     differently. A feature that only passes through the edited code is not picked: it needs
     that code the way every feature needs sign-in. When several check the same result the
     same way, pick the one that reaches it soonest. When the list misses a result you wrote
     down, search the recipes for its route, table, message or label.
   - One pick is common, and none is fine after a look. Drive all picks in one
     `verify <feature>...`, and give a pick `--until` when its last check comes early. Skip a
     feature marked `passed on this code already`.
5. **Work through the other lists `verify affected` prints:**
   - **Coverage gaps.** Unchanged inherited gaps are informational. Resolve new
     gaps, lost coverage and changed or uncertain handlers before driving. Cite each
     changed behavior with a step or a justified not-driven reason. Check the source
     when a binding is ambiguous. A coverage failure alone needs no UI rerun.
   - **Edited code no recipe names.** When it changes behavior a feature checks, drive that
     feature and add the file to its `# touches:` line.
   - **`# expects:` lines marked not driven that the change added or edited**, including
     lines another author of the branch wrote. Check each reason against
     [Header](#header). Give a line whose reason does not hold a step, and drive its
     feature.
6. On a failure, open the log only when the summary line is not enough. Classify the
   failure ([When a drive fails](#when-a-drive-fails)), fix it, and loop as in step 3 on the
   failed check alone. Keep the passes the fix cannot change.
7. At the end of the task, also after a failure, run `verify down`.

Never run `verify all` to check a change, and never drive every feature `verify affected`
lists, unless the user asks for it. A feature far from the change that goes undriven costs
less than many features driven on every round.

### Look

`verify look` runs the commands on stdin as a throwaway recipe: `bin/` on `PATH`, the run's
values, `$EVIDENCE`, a `cleanup` you may define, and nothing recorded as a pass. Open what
changed by the shortest way, check that it is there, and save proof. Then open the
screenshot or read the output yourself: that is the check. `PROJECT.md`'s Quick look section
has a working one for each surface of this project.

```bash
verify look <<'EOF'
pw.sh open "$WEB_URL/notes/new"
pw.sh run-code "async page => { await page.getByRole('button', { name: 'Save note' }).waitFor(); }"
pw.sh screenshot --filename "$EVIDENCE/editor.png"
EOF
```

## Commands

If a task was interrupted, use `work-phase status` to check active owners.
Run `work-phase recover` for dead local jobs. Confirm delegates stopped and
save completed reports as `<directory>/report.md`
before `peer-review --check <directory>`. The generated helper is in `bin/`.

A drive can outlast your command timeout. Run `verify` the way your harness runs background
commands. Wait until it finishes, then read its output once. Do not poll it or tail its logs.

- `verify up` / `verify down`: start or reuse the run's environment, and remove it. The app
  runs on its dev server unless the first `verify up` set `VERIFY_APP=build`. A failed
  `verify up` prints the launch output of each copy that did not start, and the errors its
  app logged meanwhile (`bin/server-errors.sh`).
- `verify affected [--base <ref>]`: list the recipes near the change, as step 4 of
  [Check a change](#check-a-change) says. It drives nothing. `--base <ref>` compares against
  another ref. It exits 1 while the change adds entry points or actions no recipe covers.
- `verify <feature>...`: drive those features on the run's environment.
- `verify <feature> --until "<step>"`: drive one feature up to the end of that step, then
  clean up. The steps before it always run, since later steps build on them. It never counts
  as a pass of the feature.
- `verify look`: drive the commands on stdin once, as [Look](#look) says.
- `verify all`: drive every feature on the production build. It brings the run up on that
  build first, and removes a run on the dev server before that.
- `verify all --failed`: the same, but drive only the features that did not pass in the
  last `verify all` or `verify all --failed`, plus the features whose recipe changed since
  that run started.
- `verify uncovered [area]`: list what no recipe covers:
  - entry points (routes, screens, commands) that no feature's `# covers:` line names, with
    the count covered;
  - actions `bin/actions.sh` prints that no `# expects:` line cites by file and name;
  - planned behaviors missing from the assigned recipe or step, and harvested
    examples still needing a plan. These checks use the local planning cache.

  With an area of `.cache/areas.txt`, it lists only that area's. It ends with every reason
  an `# expects:` line is marked not driven, most used first, with the count of its lines
  and its features.
- `verify list`: every feature with its one-line summary.
- `verify lint [feature...]`: check the recipe rules the runner enforces. It then lists
  the `# expects:` lines that cite a file or a name the code does not have. A change can
  never select a feature through such a line: give it the function's name in the code.
- `verify --profile` ranks the last measurement of each feature in this checkout by
  active time. Each drive prints the top five and saves all measured features to a
  separate `.cache/profiles/*.tsv`. Compare passing runs on the same inputs.
  Queue time covers locks and shared queue waits after dispatch. It excludes
  time waiting for a local job or earlier work in a serial group. Active time includes
  setup and cleanup. Browser time sums `pw.sh` calls within it, which can overlap.
  Never add these columns to estimate drive time. Use the summary for elapsed time.
  In `phases_ms`, the first number is setup, then one per executed step in order,
  then cleanup if reached. A timeout can cut a phase short. Profiles contain counts,
  timings, feature names, phase numbers and results. Keep secrets out of feature names.
- `verify room`: wait until the machine has room for one more browser session or process.
- `--jobs N` (default: the skill's `jobs` file, else the machine's cores) and
  `--deadline SECONDS` per feature (default 180) go anywhere.
- On Linux, runs sharing a runtime directory use file locks to share one queue. A feature
  starts only while the reserve stays free, which is 20% of memory by default. One feature
  always runs. The user sets another reserve with `VERIFY_RESERVE=<percent>` or the file
  `~/.config/verify/reserve`. The reserve applies to every memory limit the run lives under:
  the machine, each cgroup above `verify` that sets `memory.max`, and each one above the
  Docker containers the run starts. Each limit keeps that share of itself free, and the
  tightest one decides. Inactive file cache counts as free inside a cgroup. With no cgroup
  limit, only the machine counts.
- The shared CPU limit starts at three quarters of logical CPUs and can fall to three
  eighths, both rounded down with a minimum of one. On a 32-CPU host that is 24 to 12.
  While busy, the queue checks Linux CPU pressure (`some avg10`) at most every five
  seconds when deciding whether to start work. At 30% or higher the limit drops by one.
  Below 10% it rises by one if at most one slot is free. An empty queue resets the limit.
  Running features continue. Without pressure data only the memory checks limit capacity.
- Waiting drives of up to five features go ahead of larger drives. Within a drive,
  older requests go first, with a 30-second head start for `# alone` and `# shares`
  work. Requests blocked on memory yield their place while they wait. The summary
  breaks down waits across features by CPU, memory, priority, locks and order within
  a drive. Parallel waits overlap and do not count against feature deadlines.
- Lanes run on the production build. `# alone` features take them from one queue, longest
  first. `verify up --lanes N` keeps exactly N. A drive also starts lanes itself, up to the
  number in the skill's `lanes` file, when both hold:
  - its `# alone` features take at least twice as long as a copy takes to start;
  - the copy, with a feature running on it, fits beside the reserve of every limit. The
    first `up` of a run measures how much memory a copy took under each limit, so a copy
    whose stack runs in containers counts only its browser against the cgroup of `verify`.
    A limit that `up` has not measured yet counts the whole copy.

  The summary line of a feature that ran on a lane names it (`lane 1`).
- In a companion repo, `apps` lists the app repos, and `verify` finds each app's clone
  next to this repo's main clone. `APP_<NAME>=<path> verify ...` drives another checkout
  of that app, such as a worktree. A `--base <ref>` that only the
  app checkout has still works: the companion's own changes are then compared with its
  default branch.

## Recipes

`verify` runs each recipe under `set -euo pipefail` from the repository root, with `bin/` on
`PATH`. When `bin/env.sh` exists, `verify` sources it first for the run's values (base URLs,
ports, keys):

```bash
# Create a note from the browser, and confirm it is saved.
# touches: web/src/NoteEditor.tsx server/routes/notes.ts
# covers: /notes/new, POST /api/notes
# expects: a new note opens an empty editor (NoteEditor.tsx: NoteEditor) -> Open editor
# expects: a saved note is stored with its title (notes.ts: saveNote) -> Save note
# expects: a blank title is refused (NoteEditor.tsx: handleSave) -> not driven: the form blocks the submit natively

cleanup() { notes delete --prefix verify-create-note- || true; }

step "Open editor" "Choose New note; an empty Note editor form opens."
pw.sh run-code "async page => { await page.getByRole('button', { name: 'New note' }).click(); await page.getByRole('form', { name: 'Note editor' }).waitFor(); }"

step "Save note" "Enter a title and choose Save note; the note is stored with that title."
pw.sh run-code "async page => {
  const title = 'verify-create-note-1'
  await page.getByRole('textbox', { name: 'Title' }).fill(title)
  await page.getByRole('button', { name: 'Save note' }).click()
  await page.getByText('Note saved', { exact: true }).waitFor()
  await page.reload()
  await page.getByRole('heading', { name: title, exact: true }).waitFor()
}"
```

`verify lint` checks the format. Performance hints flag fixed delays, network idle,
direct browser launches and consecutive identical opens, navigation or waits. Inspect
each hint in context. A hint alone never fails a recipe. Keep intentional repetitions
that prove behavior, such as a second reload to check persistence.

### Header

- Line 1 says what the feature lets a user do.
- `# touches:` lists the source files the feature's behavior lives in: routes, handlers,
  components, services, queries, migrations of its tables. Write them as repository paths,
  `foblet/<path>` in a companion repo. Name files, never folders. Several `# touches:` lines
  are fine. Leave out files every feature only passes through, such as bootstrap code or
  shared config. A file that holds this feature's routes or handlers belongs in, even when
  other features' are there too.
- Optional `# independent:` names exact source files whose contents cannot affect
  this recipe. Use only after proving isolation. Never exclude shared inputs,
  fixtures, helpers, config, drivers or a cited file. Unknown inputs invalidate
  the pass. Adding or removing a file also invalidates it.
- `# covers:` lists the entry points the recipe drives, comma-separated, written exactly as
  `bin/entrypoints.sh` prints them (such as `POST /api/notes, /notes/[id]`).
- `# expects: <behavior> (<source>) -> <step label>` comes once for every behavior the
  docs, the tests or the request state for this feature: what it does, its errors, limits
  and side effects. Join several labels with `, `.
  - Cite the application file and actual function that produces the behavior, such
    as `NoteEditor.tsx: handleSave`. Use the enclosing named component for an inline
    handler. State what the user does in the behavior. Include the relative path
    when filenames repeat. `verify affected` uses that reference to list recipes near a change.
    Keep test names and documentation headings in temporary planning files only.
  - A behavior that several functions produce cites each, joined with `, `
    (`notes.py: add, store.py: save`).
- Each behavior gets one line, in the recipe whose step drives it. A recipe that only
  passes through a behavior another recipe drives writes no line for it: `verify uncovered`
  counts a line in any recipe.
- Write no line for a branch no input can reach, such as a check an earlier layer always
  makes first, or an error a unique index rules out. It is dead code, not a behavior.
  Report it as dead code, with what reaches first.
- A behavior no step of the recipe drives gets `-> not driven: <reason>`. Only two reasons
  hold:
  - Nothing the run owns could make it happen, even after you extend its stubs, helpers
    and fixtures. The reason names what it would take, such as a charge at the real
    payment provider, or a second request landing between two statements of the first.
  - It waits on a timer that `PROJECT.md`'s Timers section lists as left undriven. The
    reason names the timer.

  These are not reasons:
  - Another feature drives it. Write no line: that feature's line covers it.
  - A timer that `PROJECT.md`'s Timers section does not list. Report it: the user decides
    once, for every recipe, how the run shortens it.
  - A stub, fake or helper that does not yet return the data, or cannot yet fail on
    demand. It is the project's own tooling: extend it, or start a listener of the
    feature's own, as part of writing the recipe.
  - A shared service the step would have to stop or reconfigure. Mark the feature
    `# alone`.
  - A unit test that covers the behavior. A unit test runs on input its author typed, so
    it proves nothing about what the running app receives.
- The `# expects:` lines decide how deep the recipe goes:
  - Read the feature's tests and docs for them before writing steps. Read each test's
    body, not only its name. The expectation list holds one line per test, but a test that
    checks several cases, such as a loop over rejected values or one date at each edge of a
    period, gives one `# expects:` line per case, each citing production code.
  - Then always take the rest from the source, one behavior per line, never merged, for
    every branch some input can reach: each field and its validation message, each button and what it does, each state (empty,
    loading, filtered, paging, editing, error, limit), each error response, each
    permission rule (who may, and who is refused), and each side effect (row, mail, file,
    event) in the feature's files.
- Behavior another feature covers is setup here, with no checks of its own.
- Optional lines:
  - `# shares: <group>: <the shared state it changes>` when the feature changes state that
    only some other features also change or read, such as the one active API key or one
    global setting. Features of the same group take turns. Every other feature runs beside
    them.
  - `# alone: <the shared state it changes>` when every other feature would break
    meanwhile, such as a clock change or a service restart. The feature runs by itself.
  - `# needs: <part>` when the feature uses a part of the environment that `bin/verify up`
    does not start, such as the phone emulator. `PROJECT.md` names the parts. The runner
    starts the part before the feature (`bin/start-<part>.sh`), outside its deadline.
  - `# deadline: <seconds>` when the whole feature needs longer than 180 s. Give it at
    least one and a half times its time in a `verify all` pass. The runner marks a pass
    that used two thirds of its deadline.
  - `# known failure: <defect-id> | <final step label>` for one reported defect.
    See "When a drive fails" for the exact check. Report an unexpected pass for
    review. Keep the marker until confirmed, with no extra run for that purpose.

  First give the feature its own tenant, account, key, workspace, schema, prefix or data
  folder. Mark it `# shares` or `# alone` only when the clash remains.

### Steps

Share repeated sign-in, menu navigation, readiness waits and isolated temporary
directory setup in project helpers. Wait for a usable control or a successful
response. A missing spinner alone proves nothing. Keep business assertions in
each recipe. Exercise changed helpers through representative callers, including
a cold start. Leave unrelated recipes alone.

- Write each locator from a snapshot of the real screen, and each check from one real API
  response. Never write them from the source alone: names and response shapes read from
  the source are often wrong.
  - Open the screen once in a browser session of your own, named
    `VERIFY_SESSION=<feature>-probe` (a recorder uses `<area>-probe`). Save its snapshot
    (`bin/pw.sh snapshot`) with each of its dialogs and menus open.
  - A behavior the snapshot does not show, such as an error, an empty state or a refused
    permission, keeps its `# expects:` line.
- `step "<label>" "<what it proves>"` comes before each user action. The second argument is
  one sentence with the action and its expected result. A failing step's summary line
  repeats it, so whoever repairs the recipe knows what the step was meant to prove.
- Every step ends with a check that exits non-zero when the result is wrong: `test`,
  `jq -e`, `grep -q` on a saved file, the driver's own assertion. A command that only prints
  proves nothing. Under `set -e`, `! command` never fails: use `test` or `if`.
- In a recipe, `grep -q` reads all its input, so a pipe into it never kills the command that
  writes into it. Never pipe an endless stream into it, such as `tail -f`: use `wait_for`
  with a `grep` of the file.
- Exercise the real user path, not test-only endpoints or internal setters. Check side
  effects (rows, files, messages) next to what is visible. Administrative setup is fine,
  but never in place of the user action being proved.
- A save step fills every field the form offers (each input, select, toggle and list
  entry), not only the required ones, with values unlike the defaults. Then it reloads the
  page or reads the record back and checks each field, not only the success message. A
  field the app forgets to save shows only after a reload, and only when the step set it.
- Use Playwright `run-code` for all actions. Keep the action and its waits in one call.
  `pw.sh` adds no pause. Before reading, reloading or taking a screenshot, wait for a
  result specific to this action, such as the new row or the destination heading.
  When waiting for a response, start the wait before the click, match the request and
  check the expected status. Wait separately for the UI to show the result.
- To prove absence or no change, establish the starting state and wait for evidence
  that the action finished, such as a rejection or the updated results count. For a
  deletion, wait for the dialog to close and a surviving neighbor to be visible before
  checking absence. A dialog can hide the entire list from role queries.
- Use stable handles: roles and accessible names, data attributes, routes, prompt strings.
  Never coordinates or tab order. The helper calls and traps of this project are in
  `PROJECT.md`.
- Save proof to `$EVIDENCE/`: a `.png` screenshot for a UI (not an accessibility snapshot),
  or the response, command output, or log excerpt for an API, CLI, or job. On a failure,
  `bin/observe.sh` saves the app's state there, and `bin/server-errors.sh` saves the app's
  server errors since the failing step began to `server-errors.txt`. The summary line then
  shows the first of them.

### Android flows

Give each step its own `maestro.sh flow <name> <<'EOF'`. Maestro stays running between calls,
so a call costs only its own commands and shell checks can sit anywhere between two flows.
`maestro_batch` in older recipes still works.

### Waits and errors

These rules hold for recipes and for every helper in `bin/`.

- Size every wait for a busy machine, never an idle one. In `verify all` every feature runs
  at once, and a step can take many times its time alone. Wait for state with
  `wait_for <seconds> <command...>` or the driver's own waits, 30 s at most. `run-code`
  waits 30 s by default.
- A simple action, such as a save, that takes over 10 s in a drive of a few features is a
  finding to report, not a reason for a longer wait. A pass line names its steps over 10 s.
- Only a step that waits for slow work by design waits longer, such as a background job, a
  report over production-sized data or a restart. Put `# slow: <reason>` on that line
  (`// slow: <reason>` inside JavaScript). Its limit is at least twice the step's time in a
  `verify all` pass line, never its time alone. When it timed out there, double it and
  drive it again with `verify all --failed`.
- Every Playwright call in a slow step gets that same limit, the click that starts a
  navigation included, such as with `page.setDefaultTimeout(<ms>)` first in the `run-code`
  function. Playwright counts the navigation a click starts inside the click's own timeout,
  so raising only the wait after the click changes nothing.
- A helper that restarts the app returns only when a real page answers, signed in where
  the app has sign-in, never only a health check. A server answers its health check before
  its first page is ready. The steps after a restart then need no longer waits.
- A wait that runs out says what it waited for.
- Wait for something to happen, never for a fixed extra time. To prove a job left something
  alone, add an old probe item and stop waiting when the job removes it.
- Never wait for real time. A job interval, retry delay, rate-limit window or expiry that
  takes longer than a few seconds is shortened in the run's environment, never waited out.
  `PROJECT.md`'s Timers section says how, or that the user chose to leave it undriven. Never turn a behavior off to make a recipe faster or pass.
- Use a fresh identifier instead of waiting for a window to reset. A rate limit or quota
  counts per key, account or caller, so take a new one. Check whether a wait is needed
  before waiting.
- Remove a race instead of trying to win it. When a job would remove state a step still
  needs, keep that state through a stub mode or the recipe's own data, not a slower job.
- A failure names its cause. A driver helper prints a failed call's error on stderr, as
  `pw.sh` does, and nothing discards stderr. A step may then send a driver's stdout to
  `/dev/null` or into `jq`, and the summary line still shows the driver's error, such as the
  locator that timed out, never "exit 1" or a jq parse error.

### Data

- Every name the recipe creates starts with `verify-<feature>-`, dash included, or the
  closest the app's naming rules allow (such as `VERIFY-ITEMS-1`), so features running at
  once never collide. The recipe creates its own data. It never relies on another feature.
  When leftovers of an interrupted run would break a check, call `cleanup` once before
  creating data.
- `cleanup()` removes what the recipe created, found by that whole prefix or by ids the
  recipe saved. It never removes "everything this account can list": an admin account lists
  every feature's data. It always runs, after a failure too. `|| true` goes only on a
  delete whose failure cannot matter.
- Other features run at the same time on the same environment. Never assume shared state
  is quiet, such as a global counter, a job queue or a list of every user's rows. Check
  only what this recipe created.
- A fixture that inserts rows directly, past the app, holds every rule real data holds,
  such as a finished order always having its line items. Its author checks that against the
  seed data or the dump. Every feature shares one database at once, and pages that add up
  every row (reports, dashboards, counts) also read this feature's rows. One row real data
  never has can break another feature's page.
- A row that several features insert directly comes from one fixture helper in `bin/`, such
  as `fixture user verify-notes-1 editor`, never from the same `insert` in each recipe. The
  table's columns and the rules of real data then sit in one place. A schema change needs
  one edit there, and `verify affected` lists every feature that uses a changed helper.

### Size

At most about 15 steps, and a pass in 45 s or less: the runner marks a slower pass `slow`.
Use the step timestamps in `.cache/drive/<feature>/log` and browser call durations in
`pw-calls.log` beside it to find where time goes. Remove redundant waits, repeated
navigation and extra browser launches. Combine related actions and checks in one
`run-code` call when they belong to the same step. Keep separate sessions for different
users, reloads that prove persistence and screenshots that show the result.
Split a slow feature at independent outcomes. Separate display, rejection,
timeout and recovery. Share navigation selectors in helpers. Preserve a real
end-to-end path for setup. Use isolated fixtures for other starting states.
For Android inspect `maestro-calls.log` and `verify --profile`. Use controlled timers only
when allowed and check both sides of an expiry.

### Done

In Full mode (`FULL.md`), and when the generator proves recipes, a new or repaired recipe
is done only when it passes in the final `verify all` with no `--jobs`, where every other
feature runs beside it. A pass in `verify all --failed`, alone or in a small batch, proves
nothing about its waits. It only saves full drives until the final one.

When you [check a change](#check-a-change), a pass in the features you drive is enough.
For upgrades, follow the maintain skill's proof steps. Size recipe waits for `verify all`
in both cases.

## When a drive fails

Record the action, the expected result and its basis (the request, a documented contract
or a test), and the actual result. Diagnose before fixing. In the log, each step's line
ends with the time since the recipe began, such as `(at 21s)`. A step took the difference
to the next line. The failure is one of:

- **Recipe or helper defect:** a command, locator or wait is wrong. Fix it when the change
  caused it, when the change added or edited the recipe, or when it blocks a check of a
  result the change alters. Keep the expected behavior, and rerun the feature. Otherwise
  report it as a defect that existed before the change, with the failing step, and leave
  it.
- **Environment defect or missing prerequisite:** create what is missing with the project's
  own APIs or setup, inside the run's environment. Missing seed data is not a blocker.
- **Product defect:** the app contradicts supported expected behavior. Fix the code when it
  is part of the task. Otherwise report it, leave the recipe failing, and add
  one marker such as `# known failure: date-one-day-early | Check saved date`.
  Put the assertion last in that final step. Only after a successful read,
  use `if [[ "$saved" == "$yesterday" ]]; then known_failure date-one-day-early; fi`
  followed by the normal assertion `[[ "$saved" == "$today" ]]`. Use a short
  lowercase id with digits or hyphens. Never match log text or excuse every
  incorrect value. A different failure still fails. Split independent defects
  into separate recipes. A legacy step-only marker grants no exemption. Convert
  it only with evidence of the exact result during a normal run.
- **Uncertain expectation:** report what you saw and the decision that is missing. Never
  rewrite an expectation just to pass.

A summary line with `server errors:` means the app failed while the step ran. Read that
file before the recipe. The error may come from another feature's data.

If the app works and the recipe fails, the recipe is broken. Some features fail in one
drive and pass in another on the same code, such as alone after `verify all`, or on a
second try on a busy machine. That is a recipe or helper defect, never flakiness or machine
load. Find the wait sized for an idle machine, or the state another feature changes, and
fix it. Then drive the feature again with the other failed features, with
`verify all --failed` when it failed in `verify all`. A later pass does not excuse the
failure.

When `doctor.sh` fails after a feature, the runner stops starting features. Fix the
environment, or run `verify down` and `verify up`, then rerun what did not run.

## Isolation

Follow `PROJECT.md`'s Isolation section. Verification never touches what the developer uses:
their running services, data, sessions and configuration. Never attach to, change, reset or
stop anything the run did not create. An occupied resource the run needs is a blocker.
At level `shared`, pass `--jobs 1` and write only to fixtures named `verify-<feature>-`.

## Report

Start from the summary lines.

- Name each drive by its command and its number of features, such as "`verify`, 2 features"
  or "one look". Only `verify all` without `--failed` drives every feature, so call no other
  drive full.
- Say in one line which row of the size table the change got, and why.
- Give one line per driven feature: **pass**, **passed until** its step, **fail** (with the
  step and the failure kind), or **blocked** (with what was tried). For the feature of the
  change, name the step that failed before the change. For each other one, add the result
  your change alters that it checks.
- Name the recipes you edited and did not run. Say in one line how many features
  `verify affected` listed and you left out, so the user can ask for them or for `verify all`.
- List every `# expects:` line the change left marked not driven, with its reason.
- List the dead code you found: each branch no input can reach, with what reaches first.
- List what you left because it existed before the change: recipe or helper defects with
  their failing step, and uncovered items in changed files.
- For the feature of the change (a bug fix or new/altered behavior), show proof in the
  report — not for `verify all` or unaffected regression features:
  - **UI (web, mobile, desktop):** embed the `.png` screenshot(s) showing the new or fixed
    state (`![caption](/abs/path/to/file.png)`), not an accessibility snapshot.
  - **API, CLI, or job:** include a short verbatim excerpt of the real response, command
    output, or log lines, plus a Markdown link to the full file in `$EVIDENCE/` when it is
    longer.
  Check that every embedded or linked evidence file exists after `verify down`.
- Report a failed `verify down` separately: a passing feature does not mean cleanup
  succeeded.
- For isolation level `shared`, label the report `lower confidence: shared <resources>`.
