# foblet: project facts for verify-foblet

foblet is a Go CLI plus a systemd service that holds credentials for one Linux user (see `README.md`). Everything it
does needs root, systemd, a `foblet` system user and fixed paths (`/etc/foblet`, `/var/lib/foblet`, `/run/foblet`), so
every feature runs it inside a **box**: a throwaway systemd container of its own where `foblet install` runs for real.

## Drivers

bash, `docker exec` (through `bin/box`), `curl` inside a box (for the sockets), and `ssh`/`git` inside a box. foblet has
no UI and no port of its own on the host: its surfaces are its commands, `/run/foblet/api.sock`, `/run/foblet/ssh.sock`,
the control socket and the local addresses, all inside the box. Never run foblet on the host: it changes the machine.

## Isolation

Isolation level: full. Each run owns a Docker network with no way out (`--internal`), its containers and a folder.

- Markers: every container and the network carry the label `verify-foblet.run=<run id>`; names start with
  `verify-foblet-<run id>-`; boxes also carry `verify-foblet.feature=<feature>`. Run folder `.cache/run/<run id>/`.
- Nothing is published on the host, so no port can clash and lanes are possible. No box can reach the internet:
  `*.example.com`, `*.atlassian.net`, `*.github.com` and GitHub's download hosts resolve to the stub (its dnsmasq), `passbolt.example.com` to
  the run's Passbolt, `vault.example.com` to the run's Vaultwarden, anything else fails.
- Rootless Docker: `--privileged` in a box gives root only inside the box's user namespace, mapped to the developer's own
  user. The box's systemd, users and files never touch the host.
  `bin/launch.sh` refuses a Docker whose container root is the machine's real root, where a box's systemd sets the
  machine's kernel settings. It reads the user mapping (`/proc/self/uid_map`) of an unprivileged container: a rootless
  Docker that runs inside another user namespace does not list `rootless` in `docker info`.
- Unreachable success paths: a real GitHub release signed with the real release key (the run's foblet holds the run's
  own key, see Timers and update); a real Jira Server or Jira Cloud (a stub answers, see Stubs); Bitwarden's cloud
  (`vault.bitwarden.com`, Vaultwarden stands in for it); a real directory service for users (README Limits); arm64.

## Environment

- `bin/launch.sh` builds what is missing, then creates or reuses: the network; MariaDB 11.8 (data on tmpfs, with
  `--innodb-snapshot-isolation=OFF`, which Passbolt needs for concurrent writes); Passbolt CE 5.18.0
  (`passbolt/passbolt:5.18.0-3-ce`, the version foblet's Passbolt code was checked against) at
  `https://passbolt.example.com` with the run's certificate; Vaultwarden 1.37.5 (`vaultwarden/server:1.37.5`, data on
  tmpfs, sign-ups open, login rate limit raised) at `https://vault.example.com` with the run's certificate; the stub container (`tools/upstream`, dnsmasq, sshd); the
  Passbolt admin account `verify-admin@example.com`, a shared metadata key and the settings that allow v5 items.
- The run's foblet is `bin/test-build.sh dev`: this checkout's source copied under `.cache/build/`, with shorter timers
  and the run's release key. `launch.sh` places it at `.cache/run/<id>/foblet`; each box mounts it at
  `/opt/foblet/foblet`, and `box up` runs `/opt/foblet/foblet install --user dev`, which copies it to `/usr/local/bin`.
- `VERIFY_APP=dev` and `VERIFY_APP=build` run that same build: foblet is a Go program with no dev server. For the same
  reason `reloads` is empty, so a second `up` always calls `launch.sh` in full.
- Build cache shared by runs and lanes, which `cleanup.sh` leaves: the box image `verify-foblet-box:<hash>` (Ubuntu 26.04
  with systemd, OpenSSH, git, curl, jq, openssl, dnsmasq, and `gh` 2.108.0 from its release, checked by checksum; label `verify-foblet.cache=1`), `.cache/build/`, and the
  release key `.cache/release-key/`.
- First `bin/verify up` with images and builds cached: 10 s. With no build cache: about 50 s more (box image 40 s, Go
  builds 5 s). A second `up`: 0.5 s. A second `up` rebuilds foblet when `go.mod`, `go.sum`, `main.go`, `internal/` or
  `bin/test-build.sh` changed (new boxes use it; boxes already running keep theirs), and recreates the stub when
  `tools/` or `tools/box/Dockerfile` changed or Passbolt or Vaultwarden got a new address (stub state is lost then).
- `bin/cleanup.sh` removes every container and network with the run's label and the run folder, then checks they are
  gone. `bin/doctor.sh` checks the labels, that MariaDB, Passbolt, Vaultwarden and the stub run and answer, the admin account, and
  that the run's foblet runs. `bin/after-feature.sh` removes the feature's boxes.
- Memory limits (about 1.5 times the use after 30 boxes at once each set up a Passbolt account and five Jira calls):
  MariaDB 512 MB (302 used, tmpfs data included), Passbolt 256 MB (127), Vaultwarden 128 MB (about 20), stub 512 MB (12 idle; it holds each request body, up to 32 MB, while it answers, so parallel big uploads need room, and each `vwadmin` run for an Argon2id account takes 64 MB), each box 256 MB (21; unlocking a sealed store takes 64 MB more for Argon2id in the service, which a 128 MB box ran out of).

## Sign-in and data

There is no sign-in. Each box has root, `dev` (uid 1000, the configured user of `foblet install --user dev`) and `other`
(uid 1001, any other Linux user). A fresh box has an empty store, no source connected, `user = "dev"`, `[ssh] keys = []`,
and no modules. Checked: `box up && box dev foblet status` prints `user dev`, `store 0 entries`, `source not
connected`.

Passbolt holds only the admin account at the start. Each feature makes its own accounts
(`passbolt user verify-<feature>-1@example.com`), which see only their own items. Checked:
`passbolt user verify-x-1@example.com && passbolt list verify-x-1@example.com` prints `null`.

Vaultwarden starts empty. Each feature makes its own accounts (`vaultwarden user verify-<feature>-<n>-$(date
+%s)@example.com`), and its own organizations, which only their owner and members see.

## Timers and update

The user chose a test build for the compiled timers: `bin/test-build.sh` changes these constants in its copy of the
source, and stops with an error when one is renamed or changed:

| constant | product | run |
| --- | --- | --- |
| `source.go: refreshEvery` (fetch the source again) | 1 min | 3 s |
| `source.go: retryEvery` (retry before the first fetch worked, during the first refresh interval) | 5 s | 1 s |
| `source.go: firstAnswerWait` (a lookup at boot waits for the source) | 30 s | 6 s |
| `command.go: runFor` (the longest a source program may run) | 30 s | 2 s |
| `forward/jira.go: failedLoginPause` (no login after a failed one) | 1 min | 3 s |
| `forward/jira.go: wrongLoginPause` (no login after a wrong password) | 1 h | 6 s |
| `forward/jira.go: youngSession` | 10 s | 2 s |
| `address.go: idleTimeout` (a local address closes an idle connection) | 30 s | 6 s |
| `api.go: followWithin` (a host stays open after a bearer module's host redirected to it) | 1 min | 6 s |

Messages keep the product's words ("for a minute", "for an hour"). Timeouts that no feature waits on stay as they are
(Jira answer 2 min, Passbolt client 30 s, service read timeouts).

The user chose a test release key for `foblet update`: `test-build.sh` embeds `.cache/release-key/public.pem` in place of
`internal/cli/release-key.pem` (in every run build, not only the update features'; only `update` reads it). The run's
foblet says version `dev`, which `update` replaces with any release.

## Stubs

**Passbolt** is real (5.18.0), not a stub. v4 items (`password-and-description`) and v5 items (encrypted metadata, with the
account's personal key) can both be made. Check: `passbolt create <email> '{"type":"v5",...}'` prints an id and
`foblet list` in a connected box shows the item's name.

**Vaultwarden** is real (1.37.5), not a stub, and stands in for Bitwarden's cloud too: both speak the same API, and
foblet only changes the address it reaches. `tools/vwadmin` (run in the stub container by `bin/vaultwarden`) makes
accounts with PBKDF2 or Argon2id, organizations, read-only members, logins, secure notes, SSH keys and cards, items with
their own key, damaged items and URIs whose checksum does not match, and encrypts them the way Bitwarden's clients do.
Checked once against the official `bw` CLI 2025.12.0: it read every kind of item `vwadmin` made, and foblet read an
item `bw` made.

**The stub** (`tools/upstream/main.go`, one Go program in `verify-foblet-<id>-stub`) answers HTTPS on 443 with a
certificate of the run's CA for `*.example.com`, `*.atlassian.net`, `api.media.atlassian.com`, `github.com`, `*.github.com` and
GitHub's download hosts, chosen by the request's host. It stores state in memory per host, lost when it restarts. It records every
request: `stub requests <host>`.

- `jira*.example.com`, set up first with `stub jira <host> '<json>'` (or `jira-entry`): a self-hosted Jira. Session login
  at `POST /rest/auth/1/session` (`JSESSIONID` cookie; 401 `Login failed` for a wrong password, counted in `stub
  jira-state` as `failed`); an optional front login (Basic) on every request; `myself`, `serverInfo`, `search` (JQL:
  `project`, `key`, `status`, `assignee` with `currentUser()`, `summary`/`text ~`, `resolution = Unresolved`, `labels`,
  joined by `AND`, `ORDER BY` ignored; anything else is a 400 JQL error), issue get/create/edit, comments (an issue
  embeds at most 3, the rest come from `/comment` pages), transitions (To Do: 11 Start -> In Progress, 21 Finish -> Done,
  41 Close -> Done; In Progress: 51 Resolve -> Done needs field `resolution`, 61 Stop -> To Do; Done: 31 Reopen), assignee
  (only users of the host's `users` or `assignable`, else 400), issue links (`Blocks`, `Relates`, `Duplicate`; unknown is
  404), attachments (upload needs `X-Atlassian-Token: no-check`; download at `/secure/attachment/<id>/<name>`).
  Issue types: Task, Bug, Story. Fields other than summary, description, labels, resolution and `customfield_*` are
  refused with 400. `stub end-sessions <host>` ends every session, as Jira does. `/stub/redirect?to=<url>&status=<code>`
  answers a redirect and `/stub/echo` echoes, both behind the login. To hold an answer back after Jira has handled the
  request: `late=<ms>` in any Jira request's query, or `"loginLate":<ms>` in the host's config for its session logins
  (the login already shows in `stub jira-state` and `stub requests` meanwhile). The same Jira also answers under the
  path `/jira`, in any case. It cannot: paginate search beyond `startAt`, check
  permissions per project, or send 1xx answers.
- `<x>.atlassian.net`: Jira Cloud, the same API with Basic email:token on every request, users by `accountId`, search
  at `/rest/api/2/search/jql` with `nextPageToken`, attachments downloaded from `/rest/api/2/attachment/content/<id>`,
  which redirects (303) to `https://api.media.atlassian.com/file/<id>`; that host answers 400 when a login or cookie
  comes with the request.
- `passbolt-<x>.example.com`: the run's Passbolt, passed through; `stub break <host> <path>` makes it answer 500 for one path.
  `stub requests <host>` lists what foblet asked it.
- `git*.example.com`: git over HTTPS (`git http-backend`) after `stub git-host <host> basic <user>:<pass>` or
  `bearer <token>`; 401 otherwise. `stub git-repo <host> <repo>` makes `<repo>.git` with one commit on `main`.
- SSH on the stub (port 22, any name resolving to it, user `git` with `git-shell`): `stub ssh-key '<public key>'`,
  `stub ssh-repo <repo>`.
- `api.github.com/repos/thanostourik/foblet/releases/latest` and `github.com/.../releases/download/...`: what
  `bin/release` wrote for the calling box's address; 404 when nothing was published for it.
- Everything else on `api.github.com`, and `uploads.github.com` (`tools/upstream/github.go`): the calls `gh` makes about the
  repository `octo/demo`, for the tokens set with `stub github <token>`; 401 for any other token. Logs, release assets and archives
  redirect to `productionresultssa0.blob.core.windows.net`, `release-assets.githubusercontent.com` and `codeload.github.com`, as
  GitHub does (the last two checked against GitHub on 2026-12-23); those answer 400 when a login comes with the request. GraphQL answers by operation name with one fixed pull request
  and issue, and does not check the query. `/stub/echo-login` sends the login back. All boxes share these hosts: pick a box's
  requests by `from`.
- Any other host: an echo of the request as JSON (method, host, path, query, headers, body). The query shapes the answer:
  `status=<code>`, `location=<url>`, `header=<Name>:<value>` (repeatable), `body=<text>` (sent as text instead of the
  echo; a request with a `Range` gets that part of it, and `gzip=1` sends it compressed), `trailer=<Name>:<value>` (repeatable, after the body), `early=<Name>:<value>` (repeatable, a 103 answer with
  these headers first), `wait=<ms>` (with `body`: the headers at once, the body that much later). `unread=<code>` on any host answers that
  status at once without reading the request's body (no 100 Continue); on an `h1-` host it is written on the
  connection, which then closes, since Go's HTTP/1.1 server would hold it back until the body arrives. On an `h1-` host, `upgrade=<text>` answers 101 to the protocol the request's `Upgrade` names
  (`websocket` when none) and sends `<text>` on the switched connection.

## Helpers

- `box up` (fresh box, foblet installed; `box up --bare` without), `box root|dev|other <command...>` (stdin passes
  through), `box put <host file> <path>`, `box get <path> <host file>`, `box rm`, `box name`. `BOX=<suffix> box ...` is a
  second box. Boot plus install: 2 to 3 s (deadline 30 s).
- `pb-connect verify-<feature>-1@example.com`: makes the account if needed and runs `foblet connect passbolt` in the box;
  prints `Connected to Passbolt at https://passbolt.example.com: it has N entries for this account.`
- `bw-connect <email>`: runs `foblet connect bitwarden --url https://vault.example.com ...` in the box with the
  account's API key and master password; prints `Connected to Bitwarden at https://vault.example.com: it has N entries
  for this account.`
- `vaultwarden user|org|member|remove-member|create|update|trash|change-password|delete-user ...` (header of
  `bin/vaultwarden`). `create` prints the item's id.
- `passbolt user|create|update|delete|list|delete-user|require-totp ...` (header of `bin/passbolt`). Make items before `pb-connect`,
  or wait for the next fetch (below).
- `jira-entry <host> <user> <secret> [<front user>:<front password>]`: stub Jira plus the store entry, plus with a front
  login the entry `https://<host>/auth-gate` and the module `front-<first label of host>`.
- `stub jira|jira-state|end-sessions|requests|forget|git-host|git-repo|ssh-key|ssh-repo|sh ...` (header of `bin/stub`).
- `release publish <tag> [--says <v>] [--bad-signature] [--bad-checksum] [--without <asset>]`, `release clear`, for the
  feature's box.
- `test-build.sh <version> <output>`: another foblet build, such as a release.

## Quick look

Run `.agents/skills/verify-foblet/bin/verify up` from the repository root first. Each example
uses the cached build in a fresh box and prints the saved output. Read it before the next
look replaces it. Run `.agents/skills/verify-foblet/bin/verify down` when finished.

**CLI (3 s).** Replace `status` and its output check to inspect another command.

```bash
.agents/skills/verify-foblet/bin/verify look <<'EOF'
cleanup() { box rm; }
box up
box dev foblet status | tee "$EVIDENCE/status.txt"
grep -Fq '0 entries' "$EVIDENCE/status.txt"
EOF
```

**Control socket (3 s).** Change `/list` to another control route and check its response.

```bash
.agents/skills/verify-foblet/bin/verify look <<'EOF'
cleanup() { box rm; }
box up
box dev curl -fsS --unix-socket /run/foblet/control.sock http://foblet/list | tee "$EVIDENCE/list.json"
jq -e '. == []' "$EVIDENCE/list.json"
EOF
```

**Module API (2 s).** This checks the missing-login message. Change the URL and headers to try another request.

```bash
.agents/skills/verify-foblet/bin/verify look <<'EOF'
cleanup() { box rm; }
box up
box dev curl -sS --unix-socket /run/foblet/api.sock http://look.example.com/ | tee "$EVIDENCE/api.txt"
grep -Fq 'no login to add for look.example.com' "$EVIDENCE/api.txt"
EOF
```

**SSH agent (3 s).** An empty agent returns status 1. Change the command and expected result to inspect another agent operation.

```bash
.agents/skills/verify-foblet/bin/verify look <<'EOF'
cleanup() { box rm; }
box up
rc=0
box dev env SSH_AUTH_SOCK=/run/foblet/ssh.sock ssh-add -l > "$EVIDENCE/agent.txt" 2>&1 || rc=$?
cat "$EVIDENCE/agent.txt"
test "$rc" = 1
grep -Fxq 'The agent has no identities.' "$EVIDENCE/agent.txt"
EOF
```

**Local address (3 s).** Change `/check` in the request and in the echoed path to inspect another route.

```bash
.agents/skills/verify-foblet/bin/verify look <<'EOF'
cleanup() { box rm; stub forget verify-look.example.com; }
box up
address-add verify-look https://verify-look.example.com 7421 dev sample
box dev curl -fsS http://127.0.0.1:7421/check | tee "$EVIDENCE/address.json"
jq -e '.path == "/check"' "$EVIDENCE/address.json"
EOF
```

## Focused checks

- Tests: none (the repo has no test files); `go build ./...`.
- Lint and type checks: `go vet ./...` and `gofmt -l .` (prints nothing when clean).

## Gotchas

- foblet's commands that change the machine need root: `box root foblet set ...`. Read-only ones run as the configured
  user: `box dev foblet list`. `box other ...` is refused (`only root and the user "dev" may ...`).
- A secret goes through stdin: `printf '%s\n' "$secret" | box root foblet set <address> --secret-file -`. A pipe is not a
  terminal, so foblet never prompts; it only prompts on a terminal, which `docker exec -i` is not.
- `box put` writes through `cat` (mode 600, owned by root): `docker cp` into `/tmp` lands under systemd's tmpfs and is
  not seen. `chmod` it for `dev` when `dev` must read it.
- A store entry's key is kept as typed: `foblet set https://D.example.com/` after `https://d.example.com` replaces the
  entry, and `foblet list` then shows `https://D.example.com/`.
- Passbolt is fetched every 3 s in the run. An item made after `foblet connect` shows after the next fetch:
  `wait_for 10 box dev foblet list` with a `grep` of its output. Two items with the same address or name make the
  lookup refuse (`Passbolt has 2 items for ...`).
- Passbolt accounts see only their own items; name them `verify-<feature>-<n>@example.com`. v5 items list with an empty
  name in `passbolt list` (their metadata is encrypted); foblet decrypts it.
- Stub hosts are per feature: use `jira-<feature>.example.com`, `<feature>.atlassian.net`, `git-<feature>.example.com`,
  `<feature>.example.com` for the echo. Call `stub forget <host>` in `cleanup`.
- After editing `/etc/foblet/foblet.toml` in a box, run `box root foblet apply`; after a module file, `foblet module add`.
- A box's `foblet.service` log: `box root journalctl -u foblet -o cat`.
- The run lives in the Docker of the session that ran `bin/verify up`. On TourikOS each T3 thread, delegated ones too,
  has its own Docker: start recorders as subagents of that same session (Claude Code's `Agent` tool), never as
  `delegate_task` threads, which see an empty Docker.
- `curl -o` inside `box` writes into the box, not to `$EVIDENCE` (curl then fails with exit 23). Capture stdout on the
  host instead: `out=$(box dev curl -sS -w '\n%{http_code}' ...)`, code `${out##*$'\n'}`, body `${out%$'\n'*}`. Use `-sS`
  so foblet's error shows.
- A box has no sudo, python3, nc, ip, iptables or nss-systemd. Blockers: `box root systemd-run -q --unit=<name> openssl
  s_server -accept 127.0.0.1:<port> ...` (start it before `foblet apply` takes the port), or perl. Directory-service users
  are faked with an `id` shim in `/usr/local/sbin` that answers `-u <name>`; a uid with no passwd entry runs through
  `setpriv --reuid`. A terminal is `bin/box-tty` or `box root script -qefc "<command>" /dev/null` with answers piped in.
- `/etc/hosts` in a box is a bind mount: `sed -i` fails; rewrite it with `grep -v ... > /tmp/h; cat /tmp/h > /etc/hosts`.
  A hosts change does not break a connection that is already open (entries-passbolt-sync uses a perl relay it kills).
- Stub details: the echo host masks `Authorization` in its reply, so read what it got with `stub requests <host>`;
  recorded `path` includes the query (match with `startswith`); attachment ids are global to all hosts (read them from
  `upload --json`); an `h1-*` host speaks only HTTP/1.1; never loop big bodies at it.
- A Jira session younger than `youngSession` (2 s) is not renewed on a 401: let it age before `stub end-sessions`.
- `jira-entry` sets one user; for `assign`, call `stub jira <host> '{"users":{...},"assignable":[...]}'` after it.
- `jira api` takes only paths starting with `/`; reach another host through `/stub/redirect?to=...`.
- Passbolt account emails in recipes carry `$(date +%s)`. `cleanup` deletes the user, but its
  `$VERIFY_RUN_DIR/data/passbolt/<email>.key` stays: never guard `passbolt user` on that file.
- After a Passbolt account is deleted, `foblet status` shows `0 entries` and `PROBLEM: the last fetch failed`.
- `systemctl stop foblet` removes `/run/foblet`; failed starts retry every 2 s (`Restart=on-failure`), so stop the unit
  after each failed start.
- A function passed to `wait_for` sets `rc` itself (`foblet status || rc=$?`): `wait_for` discards the exit status.
- `Foblet-Address` must cover the request's Host or the api answers 403 before it checks the front login.
- `box root bash -s` writing to a connection the server closed dies of SIGPIPE: start the script with `trap "" PIPE`.
- A recipe's `cleanup` that runs `box rm` is defined before `box up`, so a failed start still removes the box.
- `git config --system --get` does not follow includes: add `--includes` to read foblet's gitconfig. Root `git` in the
  stub needs `-c safe.directory=\*`.
- `release publish <tag> --says <version>` reuses an earlier build. The box's release files are in
  `$VERIFY_RUN_DIR/data/github/<box ip>/` and can be edited (remove one for a 404, re-sign `SHA256SUMS` with
  `.cache/release-key/private.pem`).
- An item foblet cannot read: `passbolt create-raw <email> '<item json>'` (secret not JSON; add `"corrupt":true` for a
  secret that cannot be decrypted). Passbolt itself refuses a secret encrypted for another account and garbage armor.
- Vaultwarden, like Bitwarden, leaves SSH key items out of the sync unless the client says it is version 2024.12.0 or
  later (`Bitwarden-Client-Version`); foblet says 2025.1.0. Its names (the account's `name`) take at most 50 characters.
- After `passbolt require-totp <email>`, foblet's fetch and connect fail with `MFA callback is not defined`, and what it
  fetched before stays listed.
- A Vaultwarden owner cannot be deleted while it owns an organization: `vaultwarden delete-user` deletes its
  organizations first. Delete members before owners in `cleanup`.
- Changing a Vaultwarden account's master password ends its access tokens (the next sync answers 401 `Invalid security
  stamp`); deleting the account makes the next sync answer 401 `Invalid device id` and the API key login 400.
- Argon2id accounts need 64 MB for each login: a box peaked at 95 MB through `bw-connect` and a restart.
