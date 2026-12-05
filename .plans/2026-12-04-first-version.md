# First version: credentials that work after a reboot, used but never read

Status: steps 1 to 10 are done, nothing is merged. Steps 1 to 7 are on `feature/first-version`, in
pull request 1. See "Step 1 results", "Steps 2 to 7 results" and "Steps 8 to 10 results". Step 11,
the desktop, is open and is done with the user present.

## Goal

On a Linux machine where coding agents work, `ssh`, `git` and Jira work after a reboot with nobody
typing anything, and no agent can read the credentials behind them.

Two machines get it, in this order: the tourikos machine, then the desktop PC (Linux Mint 22), which
is used remotely from the laptop through T3 Code. The same install must later work on any
colleague's Linux machine, whatever agent, IDE or terminal they use. Nothing in foblet may depend on
T3 Code or on TourikOS.

## Terms

- **Dev user:** the Linux user who owns the repos and runs the agents. On both machines it is
  `thanos`.
- **foblet user:** a system user named `foblet`. Nobody logs in as it. Linux does not let the dev
  user open its files or look into its running programs.
- **Service:** the one background program, running as the foblet user from boot.
- **Entry:** one credential. It has an address or a name, an optional username, a secret, and an
  optional note for text that does not fit on a line, such as a private key file.
  Example address: `https://jira.example.com`. Example name: `ssh-key`.
- **Store:** foblet's own folder of entries on the machine's disk, `/var/lib/foblet/`. Only the
  foblet user and root can open it.
- **Source:** a password manager that foblet fetches entries from. Passbolt is the first one.
- **Lookup:** "give me the entry for this address or name". It checks the store first, then the
  connected source, and returns the first match.
- **Signer:** the part of the service that holds the SSH key and signs with it on request. It never
  hands the key out.
- **Local address:** an address on the machine, such as `http://127.0.0.1:7411`, that stands for one
  outside service. A request sent to it is forwarded to the real service with the login added.
- **Login method:** how a login is added to a forwarded request: `basic` (username and password),
  `bearer` (a token), or `session` (log in once at a path the config names and keep the session
  cookie).
- **Gate login:** an extra login in front of a service, sent as a Basic login with every request.
  A sign-in proxy such as Authentik takes it before the service sees the request.

Until 2026-12-05 the last two were named `jira-session` and `gate = "authentik"`, and the results
below show them under those names. See "Changed later on 2026-12-05: no product in foblet".

## What exists today

Found on the desktop on 2026-12-03 and 2026-12-04.

- **Remote access works without a login.** `t3code.service` is enabled and running, `Linger=yes`,
  and Tailscale is up. Not proven by a reboot in this work.
- **Credentials do not survive a reboot.** The SSH key has a passphrase, and the SSH agent that T3's
  sessions use holds no key after boot. Jira needs a Bitwarden unlock with the master password.
- **Agents can read the Jira login today.** `jira-cred-agent` answers any program of the dev user
  with the plain login (`agent-config/bin/jira-cred-agent`).
- **The GitLab token is in plain text** in `~/.git-credentials` (`credential.helper store`). One
  client GitLab uses it, over HTTPS, for 8 repos. The company git server uses SSH.
- **Commits are signed with the SSH key** (`gpg.format ssh`, `commit.gpgsign true`), so signing needs
  the same key as `git push`.
- **The Authentik step is already solved in code.** `agent-config/bin/jira-gate-proxy` (316 lines)
  sends the Authentik login, logs in to Jira, and keeps the session cookie.
- **The desktop runs Docker as root, and the dev user is in the `docker` group.** Anything in that
  group can become root. See Limits.

Found on the tourikos machine on 2026-12-04: T3 starts at boot (`t3code.service` enabled,
`Linger=yes`), `sudo` asks for a password, `gh` is logged in, and Go is not installed.

## Decisions

Settled with the user on 2026-12-03 and 2026-12-04.

1. **No fake values, and no watching of network traffic.** The credential stays with the foblet
   user, and the dev user's programs ask foblet to act. Browsers are never touched.
2. **Two places for credentials, one lookup.** An entry is either typed into the store with a
   command, or fetched from a connected password manager. Nothing about a service is hardcoded in
   either place: whatever uses a credential names the entry it needs.
3. **Passbolt is the first source**, self-hosted on yeet for the pilot. Its support is built into
   foblet. Other password managers are reached through their own command-line programs (`bw` for
   Bitwarden, `op` for 1Password), behind the same lookup.
4. **One Passbolt account per person,** used by all of that person's machines. Each machine saves
   that account's key and passphrase in its store.
5. **One SSH key,** the user's personal one, for the servers, GitHub and the company git server.
6. **Protection level.** Agents can't come across a credential, and can't read one by trying as the
   dev user. Root on the machine can. See Limits.
7. **CLI or MCP is chosen per service.** For Jira the first version keeps the MCP server the user
   has today.
8. **foblet is its own tool in its own repo.** `desktop` installs it, TourikOS installs it, and
   `agent-config` can use it. TourikOS's gate stays in TourikOS, switched off as it is now.
9. **Written in Go.** See Design.
10. **`agent-config` keeps both ways.** The Bitwarden way stays the default, so nothing breaks for
    colleagues who use its Jira setup. Each Jira instance in `config.json` can be switched to
    foblet. Its README documents both.
11. **No password after boot in this version.** A second mode, where the store is encrypted with
    foblet's own password that is typed once after each boot, comes with the company phase. The
    store's format allows for it from the start.
12. **Linux first.** A native Windows version follows the company phase. macOS is not planned.

## Design

One program, `foblet`, written in Go. It is both the service and the command.

- **Why Go.** It compiles to one file that runs with nothing else installed on the machine. Passbolt
  support is inside that file, through a maintained library (`go-passbolt`). SSH signing uses the Go
  team's own library (`golang.org/x/crypto/ssh/agent`). The same code builds for Windows later.
  Rust was the alternative: it matches yeet and has a stricter compiler, but needs Passbolt's own
  program as a second file on each machine. Step 1 proves the two Go libraries before anything is
  built on them.
- **Service.** A systemd unit, `foblet.service`, runs as the foblet user and starts at boot.
- **Config.** `/etc/foblet/foblet.toml`, written by root and readable by everyone. It holds no
  secret. It names the dev user, the SSH key entries, and the local addresses.

```toml
user = "thanos"

[ssh]
keys = ["ssh-key"]
sign_commits = true

[address.jira]
upstream = "https://jira.example.com"
port = 7411
login = "session"
session_login = "/rest/auth/1/session"
session_ended = "X-AUSERNAME: anonymous"
gate = "basic"

[address.gitlab]
upstream = "https://gitlab.example.com"
port = 7412
login = "basic"
git = true
```

- **`sign_commits`** is optional. `true` makes git sign every commit. Each `port` is on its own
  line as `port = <number>`, because TourikOS reads those lines.
- **Which entry an address uses.** The login's entry is the one whose address is `upstream`. The gate
  login's entry is the one whose address is `upstream` plus `/auth-gate`. This is the convention the
  user's Bitwarden items already follow.
- **Commands.**
  - `sudo foblet install [--user <name>]`: create the foblet user, the folders and the unit, and
    start the service. It writes a first config file for the user if there is none.
  - `sudo foblet set <address or name> [--username <name>] [--secret-file <file>]
    [--note-file <file>]`: ask for the username and secret, and save the entry.
  - `sudo foblet rm <address or name>`.
  - `foblet list`: addresses and names only, never a secret.
  - `sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>]`:
    save the Passbolt server address, the account's key and its passphrase.
  - `sudo foblet apply`: read the config and wire the system (below).
  - `foblet status`: what is loaded, what is missing, and why. It exits with 1 when something is
    wrong.
- **Secrets are typed at a prompt or read from a file, never given as an argument.** With the file
  options nothing is asked, so every command works with no terminal. A file named `-` is standard
  input.
- **`install` and `apply` print nothing when they succeed, and a second run changes nothing.**
  `install` leaves an existing config file alone.
- **Only the dev user may use the signer and the local addresses.** Another Linux account on the
  same machine is refused. `list` and `status` answer the dev user and root.

### How each credential is used

- **SSH.** The signer listens on `/run/foblet/ssh.sock`. `foblet apply` makes `ssh` and `git` use
  that socket for every program of the dev user, including services started at boot. `ssh`,
  `git push` and commit signing then work with no passphrase. Nothing depends on the
  `SSH_AUTH_SOCK` environment variable:
  - `ssh` and `git push` find the signer through `IdentityAgent /run/foblet/ssh.sock`, in
    `/etc/ssh/ssh_config.d/50-foblet.conf`, under `Match localuser <dev user>`.
  - Commit signing goes through the system git config: `gpg.ssh.program` points at
    `/usr/local/lib/foblet/ssh-keygen`, a small script that runs `ssh-keygen` with the signer for
    that one process and only for the dev user. `gpg.format ssh` and `user.signingkey
    /etc/foblet/signing-key.pub` are set too, and `commit.gpgsign true` with `sign_commits`. The
    public key file is written by `apply` from the first key in `[ssh] keys`.
  - The dev user's own systemd services are ordered after `foblet.service`.
- **The SSH key entry.** Its note holds the private key text and its secret holds the key's
  passphrase, which may be empty. In Passbolt that is the item named `ssh-key`, with the key in
  the encrypted description and the passphrase in the password field.
- **GitLab.** `foblet apply` writes one system-wide git setting that sends requests for the GitLab
  host to its local address (`url.http://127.0.0.1:<port>/.insteadOf`). foblet adds the token and
  forwards them. Repos keep their remote URLs. The token leaves `~/.git-credentials`.
- **Every local address** listens on `127.0.0.1` and `[::1]`, never on other addresses. It drops
  the `Authorization` and `Cookie` headers the caller sends, adds the real login, does not pass
  the service's `Set-Cookie` back, and rewrites a redirect to the service into one to itself.
- **Jira.** The Jira MCP server stays where it is today, started by the agent tool under the dev
  user, and holds no login. Its Jira address is foblet's local address. foblet adds the Authentik
  login, logs in to Jira, and keeps the session, which is what `jira-gate-proxy` does today.

### Where the credentials are

- An entry typed in with `foblet set` is a file in `/var/lib/foblet/entries/`.
- With Passbolt connected, the entries are in Passbolt, and `/var/lib/foblet/source.json` holds
  the Passbolt key and passphrase. The service fetches the entries at start, keeps them in memory,
  and fetches again every minute.
- Either way, a machine that starts with nobody typing keeps something on its own disk.
- **The store's format.** `/var/lib/foblet/format.json` says `{"version":1,"sealing":"none"}`:
  the files are plain and the folder's permissions protect them. The password-after-boot mode
  (decision 11) becomes a second value of `sealing`, with the same files sealed. A foblet that
  does not know a store's format refuses it instead of misreading it.

## How the work runs

- **Development threads run on the tourikos machine,** in the foblet, TourikOS and agent-config
  projects.
- **Nothing is merged without the user.** Each repo gets a pull request.
- **The desktop is not changed or rebooted** until step 11, which is done with the user present.

## Steps

Each step gets its own detailed plan when it starts. Steps 1 to 10 are done. Step 11 is open.

1. **Proofs.** Done. Small throwaway programs, to find out early what does not work:
   - `go-passbolt` logs in to a Passbolt 5.18 server with no browser and reads an item by its
     address.
   - A socket owned by another user signs for the dev user: `ssh`, `git push` and a signed commit
     all work, also from a user service started at boot with nobody logged in.
   - git fetches from an HTTPS git server through a local address with the token added.
   - `mcp-atlassian` works against a local address with no real login of its own.
   - A local address can tell which Linux user a connection comes from.
   - A TourikOS session, which runs in its own network space, reaches the signer and a local
     address.
2. **Skeleton.** Done. The Go program, `foblet install`, the unit, the config file, `foblet status`.
3. **Store.** Done. `set`, `rm`, `list`, and the folder's permissions.
4. **Lookup and Passbolt.** Done. `connect passbolt`, fetching at start, refreshing while running,
   and the store-first order.
5. **Signer.** Done. Keys from the lookup, the socket, and the wiring for `ssh`, `git` and commit
   signing.
6. **Local addresses.** Done. Forwarding, `basic` and `bearer`, and the git setting.
7. **Jira.** Done. `jira-session` and the `authentik` gate login, ported from `jira-gate-proxy`.
8. **Passbolt on yeet.** Done. Deploy the pilot server, create the user's account, and add the entries:
   the SSH key and its passphrase, the Jira login, and the Authentik app password. The deploy was
   already proven on a local yeet server on 2026-12-02.
9. **`agent-config`.** Done. A Jira instance can be set to use foblet. The Bitwarden way stays the default.
   The README documents both.
10. **The tourikos machine.** Done. A TourikOS module installs and configures foblet. Then the reboot
    proof below, on that machine.
11. **The desktop,** with the user present. A pull request in `desktop` installs and configures
    foblet. The user's Jira instance is switched to foblet, and the GitLab token moves out of
    `~/.git-credentials`. Then the reboot proof again, from the laptop.

## Step 1 results

Status: done on 2026-12-04. Run in a throwaway virtual machine (Ubuntu 24.04, the base of Linux Mint
22, under QEMU) with Passbolt 5.18.0-3 CE from the official Docker image, a stand-in HTTPS git
server, a stand-in Jira, and the machine's own `sshd` as the SSH test server. The dev user is
`thanos`, the other user is `mallory`. All keys and logins are throwaway.

1. **`go-passbolt` v0.8.4 logs in with no browser and reads an item by its address: works.**
   - `helper.SetupAccount` finished the account setup from the invite link, with no browser.
   - A server set up this way has no metadata key, so it makes Passbolt's older item type
     (`password-and-description`, called v4). An item with the address `https://jira.test:10443/`
     was found by asking for `https://JIRA.test:10443`.
   - After a metadata key was added through the API, the server makes the newer type (`v5-default`),
     whose name, username and addresses are encrypted too. Both types were read side by side with
     the same call, `helper.GetResourceFieldMaps`. foblet uses that call, so it reads both.
   - **The SSH key shape works.** A 4096-bit RSA key in OpenSSH format with a passphrase (3434
     bytes) was saved in the encrypted description, with the passphrase in the password field, and
     came back byte for byte. So did a key with an empty password field, on the newer type. The
     shape stays as planned.
   - `go-passbolt` needs Go 1.26.10 or newer. Ubuntu 26.04 ships 1.26.8, and `go` downloads the
     newer toolchain by itself on the first build.
2. **A socket owned by another user signs for the dev user: works.** A prototype signer ran as its
   own system user. As `thanos`, `ssh` to the test server, `git push` over SSH and a signed commit
   (`gpg.format ssh`) all worked, with a key that has a passphrase. After a reboot, the same three
   worked from a user service of `thanos` started at boot, 5.5 seconds after power-on, with nobody
   logged in.
   - **Found: an environment variable is the wrong way to point programs at the socket.** In that
     boot-time service `SSH_AUTH_SOCK` was already set to GnuPG's socket by Ubuntu. Whoever starts
     a program can set it to anything. So `foblet apply` does not rely on it: it writes an `ssh`
     setting (`IdentityAgent`, for the dev user only) and a git setting (`gpg.ssh.program`), which
     both work whatever the variable says.
   - **Found: the socket must exist before the key is ready.** The prototype decrypted the key
     first and opened the socket after, and an `ssh` in that half second failed. foblet opens its
     sockets first, tells systemd it is ready only then, and a request that arrives early waits.
3. **git fetches from an HTTPS git server through a local address with the token added: works.**
   With the git setting `url.http://127.0.0.1:7412/.insteadOf https://git.test:9443/` in the system
   git config, `git clone https://git.test:9443/team/project.git` and `git fetch` worked with no
   token anywhere in the dev user's files. The stand-in refused the same request without the token.
4. **`mcp-atlassian` 0.24.7 works against a local address with no real login: works.** Started with
   `JIRA_URL=http://127.0.0.1:7411` and the words `not-a-login` as username and token, its
   `jira_get_issue` tool returned the issue. With no username and token at all it starts, but the
   tool answers "Jira client (fetcher) not available". So it is given words that are not a login,
   and the local address drops them. The issue's
   `browse_url` shows the local address, which `agent-config` already rewrites today.
5. **A local address can tell which Linux user a connection comes from: works.** Linux lists every
   TCP connection with the user who opened it. The prototype read that list for each new connection:
   `thanos` was served, `mallory` got "403". On the socket, Linux gives the caller's user directly.
6. **A TourikOS session reaches the signer and a local address:** not run here. It belongs to the
   TourikOS thread.

## Steps 2 to 7 results

Status: done on 2026-12-04. Steps 2 to 7 are implemented, reviewed and proven.

The proof ran in the same throwaway machine as step 1 (Ubuntu 24.04, systemd 255, Passbolt
5.18.0-3 CE), with foblet built from commit `1cff4ca`, installed with the real
`sudo foblet install` and running from the real `foblet.service`. The machine was rebooted and
then left alone for 190 seconds, with no login of any account. The dev user's part was run by a
systemd user service of `thanos` that starts at boot, 4.77 seconds after power-on. It ended at
08:04:21. The first login after the reboot was the admin account, at 08:06:01, which then ran the
admin's part. Nobody typed a passphrase after the reboot. The SSH key is a 4096-bit RSA key with a
passphrase, and is only in Passbolt, as the item `ssh-key`. Lines longer than the page are cut with
`...`.

**`ssh`, a signed commit and `git push`, through the signer:**

```text
== 1a. ssh to the test server
   key files of this user: []   ssh setting: Match localuser thanos     IdentityAgent /run/foblet...
debug1: get_agent_identities: agent returned 1 keys
debug1: Will attempt key: ssh-key RSA SHA256:j53aZNMQzIKQli94q8i57AqtCdnUssI9To0OwDe4924 agent
debug1: Offering public key: ssh-key RSA SHA256:j53aZNMQzIKQli94q8i57AqtCdnUssI9To0OwDe4924 agent
debug1: Server accepts key: ssh-key RSA SHA256:j53aZNMQzIKQli94q8i57AqtCdnUssI9To0OwDe4924 agent
Authenticated to sshserver.test ([127.0.0.1]:22) using "publickey".
debug1: Remote: /home/git/.ssh/authorized_keys:1: key options: agent-forwarding port-forwarding p...
debug1: Remote: /home/git/.ssh/authorized_keys:1: key options: agent-forwarding port-forwarding p...
debug1: Sending command: echo "shell on $(hostname) as $(whoami)"
shell on fobletvm as git
== 1b. signed commit; the signing settings come from: file:/etc/foblet/gitconfig	/etc/foblet/sign...
Good "git" signature for thanos@foblet.test with RSA key SHA256:j53aZNMQzIKQli94q8i57AqtCdnUssI9T...
145ecbb signed at 2026-12-04T08:03:04+00:00
== 1c. git push over ssh
To sshserver.test:repo.git
 + 3a0cdab...145ecbb main -> main (forced update)
```

`SSH_AUTH_SOCK` in that service pointed at GnuPG's socket, and it made no difference. The test
server's own log for that moment: `Accepted publickey for git from 127.0.0.1 ... RSA
SHA256:j53aZNMQzIKQli94q8i57AqtCdnUssI9To0OwDe4924`, the key that `foblet status` shows as loaded
from Passbolt.

**A git fetch from the HTTPS git server, through the local address with `basic`:**

```text
== 2. git clone and fetch from the HTTPS git server, through the local address
 = [up to date]      main       -> origin/main
3b03771 first commit
remote url kept in the repo: https://git.test:9443/team/project.git
```

No file of the dev user holds the token (below). The git setting is the system-wide one that
`apply` wrote: `[url "http://127.0.0.1:7412/"] insteadOf = https://git.test:9443/`.

**Jira, through the local address with `jira-session` and the `authentik` gate login.** The
stand-in ends a session after 45 seconds:

```text
== 3a. Jira through the local address (jira-session behind the authentik gate)
   straight to the stand-in with no login, the gate refuses:
     HTTP/2 401 
     www-authenticate: Basic realm="authentik"
     x-powered-by: authentik
     authentik: login required
   through the local address:
{"fields":{"assignee":{"active":true,"displayName":"Thanos Tester","emailAddress":"thanos@foblet....
  [http 200]
== 3b. a write, which Jira only takes from a session with X-Atlassian-Token
[http 204]
== 3c. a login the caller sends is dropped (wrong password and a made-up cookie): still served wi...
[http 200]
== 3d. the stand-in ends a session after 45 seconds: wait 50, ask again
{"fields":{"assignee":{"active":true,"displayName":"Thanos Tester","emailAddress":"thanos@foblet....
  [http 200]
```

The stand-in's log for those requests, showing the second login:

```text
--- Jira stand-in (port 10443, behind the gate), every login and refusal this boot
08:03:04 gate: 401 GET /rest/api/2/issue/FOB-1
08:03:04 jira: login ok for "thanos" (login number 1, session valid 45s)
08:03:54 jira: 401 GET /rest/api/2/issue/FOB-2 (no valid session)
08:03:54 jira: login ok for "thanos" (login number 2, session valid 45s)
```

`mcp-atlassian`, given the local address and the words `not-a-login`, returned the issue:

```text
== 3g. mcp-atlassian, given the local address and no login
server: {'name': 'Atlassian MCP', 'version': '3.4.12'}
isError: False error: None
{
  "id": "10001",
  "key": "FOB-7",
  "summary": "Stand-in issue FOB-7",
```

**The dev user cannot read anything:**

```text
== 4a. as the dev user, the store cannot be opened
ls: cannot open directory '/var/lib/foblet': Permission denied
cat: /var/lib/foblet/source.json: Permission denied
== 4b. as the dev user, the service's memory and environment cannot be read (pid 720, user foblet)
cat: /proc/720/environ: Permission denied
head: cannot open '/proc/720/mem' for reading: Permission denied
== 4c. no secret in the dev user's files, environment, or any process's command line
   searching for 15 secret strings: the git token (3 values, and each as the Basic login git woul...
   the Jira password, the Authentik app password, the Passbolt account's passphrase, the SSH key'...
   3 lines from inside the SSH private key, and 2 lines from inside the Passbolt private key
   files owned by the dev user that hold one: [] (11947 files searched)
   git credential files of the dev user: []
   dev user's processes whose environment holds one: 0 (of 2 processes)
   command lines that hold one: 0 (of 175 processes)
```

**Another Linux user is refused** by the signer, by a local address on `127.0.0.1` and on `[::1]`,
and by `status` and `list`:

```text
== 5. another Linux user (mallory) is refused
error fetching identities: communication with agent failed
foblet: only the user "thanos" may use this address
  [http 403]
foblet: only the user "thanos" may use this address
  [http 403]
foblet: only root and the user "thanos" may ask foblet about its entries
foblet: only root and the user "thanos" may ask foblet about its entries
signer: refused a connection from user id 1002
```

**A value changed in Passbolt is picked up without a restart, and the store wins:**

```text
== 6a. a value changed in Passbolt is picked up without a restart (service pid 720)
   before:
    git fetch: ok
   the git server now wants a new token; Passbolt still holds the old one:
    git fetch: fatal: could not read Username for 'http://127.0.0.1:7412': terminal prompts disabled
   Passbolt item updated 966aa442-1343-4b27-9d50-dd298b72dd4f
   (30 fetches, one every 2 seconds, were refused while waiting)
   60s later, with service pid 720:
    git fetch: ok
== 6b. an entry in the store wins over the same entry in Passbolt
   the git server now wants gitlab-token-3, which only the store gets:
Saved the entry "https://git.test:9443/" in the store.
    git fetch: ok
  gitlab       http://127.0.0.1:7412 -> https://git.test:9443 (basic, used by git)
               login entry https://git.test:9443: loaded from store
   removed from the store, Passbolt's value is used again, which the git server refuses:
   (saved above with a slash at the end, removed here without one: both name the same entry)
Removed the entry "https://git.test:9443" from the store.
    git fetch: fatal: could not read Username for 'http://127.0.0.1:7412': terminal prompts disabled
   git server back to the token Passbolt holds:
    git fetch: ok
```

**`status` and `list`, and a search of their output for the secret strings:**

```text
== 7. status and list, and a search of their output for the secret strings
user       thanos
store      4 entries
passbolt   https://passbolt.test:8443, 5 entries, fetched 0s ago

ssh keys   signer at /run/foblet/ssh.sock
  ssh-key      loaded from passbolt, ssh-rsa SHA256:j53aZNMQzIKQli94q8i57AqtCdnUssI9To0OwDe4924

addresses
  gitlab       http://127.0.0.1:7412 -> https://git.test:9443 (basic, used by git)
               login entry https://git.test:9443: loaded from passbolt
  jira         http://127.0.0.1:7411 -> https://jira.test:10443 (jira-session behind authentik)
               login entry https://jira.test:10443: loaded from passbolt
               gate entry https://jira.test:10443/auth-gate: loaded from passbolt
               session: logged in
  jiraanon     http://127.0.0.1:7414 -> https://jira.test:10445 (jira-session behind authentik)
               login entry https://jira.test:10445: loaded from store
               gate entry https://jira.test:10445/auth-gate: loaded from store
               session: logged in
  jirabase     http://127.0.0.1:7415 -> https://jira.test:10444/rest (bearer)
               login entry https://jira.test:10444/rest: loaded from store
  jirapat      http://127.0.0.1:7413 -> https://jira.test:10444 (bearer)
               login entry https://jira.test:10444: loaded from store
   [exit 0]
store     https://jira.test:10444
store     https://jira.test:10444/rest
store     https://jira.test:10445
store     https://jira.test:10445/auth-gate
passbolt  Git (test)  https://git.test:9443
passbolt  Jira (test)  https://jira.test:10443/
passbolt  Jira gate (test)  https://jira.test:10443/auth-gate
passbolt  ssh-key
passbolt  ssh-key-v5probe
   secret strings in that output: 0
```

Also proven in the same run, or in runs before it:

- The same `ssh` against GitHub: with the test key as a read-only deploy key of this repo for the
  length of the test, `ssh -T git@github.com` answered "Hi thanostourik/foblet! You've successfully
  authenticated", and `git ls-remote` over SSH listed the branches. The deploy key was removed.
- A first install on a machine that never had foblet, a second throwaway machine with nothing else
  on it: `sudo foblet install --user ubuntu` printed nothing and created the user, the store, the
  config file and the service. After a reboot of that machine the service ran and still had the
  entry saved before it.
- The search for secrets again, while `ssh`, `git fetch`, a signed commit and Jira requests ran in
  a loop for 20 seconds: 17426 command lines and 6377 lines of the dev user's environments were
  read, none with a secret. Nor do `/etc/foblet`, `/run/foblet`, `/run/user/<id>`, `/dev/shm` or
  `/tmp` hold one.
- `install` and `apply` print nothing and change nothing on a second run.
- Every command that takes a secret works with no terminal, and at a prompt.
- A local address also answers on `localhost` and `[::1]`, refuses a page in a browser, does not
  forward `TRACE`, and blanks its login out of an answer that sends it back.
- A wrong Jira password, a wrong Authentik password, a missing entry, two Passbolt items for one
  address, a wrong key passphrase, a mistake in the config file, a port that is taken, Passbolt
  going away while foblet runs and while it starts, and an account that Passbolt deletes: each is
  named by `foblet status` or by the answer of the local address, and each recovers with no restart
  once it is put right.

**Review.** Claude Fable 5.2 reviewed the branch with `/code-review` in five rounds, the limit, and
then the last fixes in three follow-up rounds. The rounds found 64 points, all fixed. The three
that mattered most were ways for a program to read a login back: a service that answers `TRACE`, a
service that prints the login in an answer (GitLab's Git LFS endpoint does), and a page in the dev
user's browser reaching a local address. The last follow-up round found nothing above a nit. The
reviewer could not run commands on this machine (see below), so it read the files instead of the
diff.

**Evidence check.** A fresh Claude Fable 5.2 reviewer got only the seven requirements of the proof
and the raw output files, and answered "shown" for each of them and for "real install, after a
reboot, nobody logged in", with no bug. Its first pass asked for stricter evidence, which the run
quoted above then gave: no login of any account during the dev user's run, the commands themselves,
and the server's own logs. The two points it still listed after the second pass, the wider search
for secrets and a clean first install, were run afterwards and are in the list above. They were not
checked a third time.

**Found on the tourikos machine, for the TourikOS thread:** inside Claude Code's own sandbox every
shell command fails with `apply-seccomp: write /proc/self/setgroups ... Permission denied`, also
when Claude Code is started outside a session. A reviewer started with that sandbox can read files
but cannot run `git`.

## Steps 8 to 10 results

Status: done on 2026-12-04. Nothing is merged.

### Step 8: Passbolt on yeet

- Passbolt 5.18.0 CE runs at `https://passbolt.example.com` as a yeet container app (MariaDB
  10.11 next to it). Its `compose.yml` and `yeet.json` are on the desktop in
  `.plans/scratch/passbolt-on-yeet/`, which git ignores because the file holds the database
  password.
- The user's account was created with no browser, with `go-passbolt` 0.8.4 (`helper.SetupAccount`).
  The account's private key and its passphrase are in the foblet store on the tourikos machine, and
  as two root-only files in `/root/passbolt-recovery/` on that machine, for setting up a browser
  and the desktop.
- It holds three items, copied from Bitwarden and from `~/.ssh` without being shown: `Jira`
  (address `https://jira.example.com`), `Jira Authentik app password` (address
  `https://jira.example.com/auth-gate`), and `ssh-key` (password: the passphrase, description: the
  private key).

### Step 9: agent-config

`thanostourik/agent-config` pull request 190. A Jira instance is switched with `"foblet": true` in
`config.json`. The Bitwarden way is the default and gives the same commands, environment and
written files as `main`. On the tourikos machine the installed setup runs that branch with the
`example` instance on foblet. The pull request also fixes the Jira MCP server never connecting inside
a TourikOS session.

Added on 2026-12-05: attachments and images of issues now download, with foblet and with
`"gate": true`. They failed because Jira gives each attachment's address with its real host, and
`mcp-atlassian` refuses to download from a host other than the one it was given. agent-config's
local helper `jira-gate-proxy` now points those addresses at itself, and a foblet instance runs
that helper in front of foblet's local address. The helper holds no Jira or Authentik login there.
`mcp-atlassian` holds a random token that only the helper accepts, instead of holding no login at
all as the design above says. Proof on the tourikos machine, with the real Jira: 9 of 9 attachments
of `ABC-763` and 1 image of `ABC-857` arrived with the same bytes as Jira serves.

Changed later on 2026-12-05, at the user's word: the fix moved into foblet, and the helper in
front of foblet is gone again. Two additions to a local address:

- **Links in JSON answers.** A JSON value that starts with the upstream's address gets the
  caller's address for it. Text that mentions the address inside a value is left alone, and so is
  an answer with a `Content-Disposition` header, which is a downloaded file. In the JSON a
  program sends, the upstream's address is put back, so a link saved again does not reach the
  service with the caller's address in it.
- **Use as an HTTP proxy.** A request that names the upstream in its request line, as a program
  sends it to its proxy, is forwarded like any other. Other hosts and paths are refused. A browser
  sends that form only when the address is set as its proxy, which the README warns against: the
  browser guard for every other request stays as it is.

agent-config gives `mcp-atlassian` the real Jira address with `http`, and the local address as
its proxy. `mcp-atlassian` then sees the real host name, which is how it tells Jira Cloud from a
self-hosted Jira, so both kinds work. It holds no login at all again. Jira Cloud needs
`login = "basic"` with the account's email and an API token.

Proof on the tourikos machine with foblet rebuilt from `07c9279`, against the real Jira, outside and
inside a T3 session: search and reading an issue worked, 9 of 9 attachments of `ABC-763` and the
image of `ABC-857` arrived with the same bytes as Jira serves, and every link in the answers named
`https://jira.example.com`. Jira Cloud ran against a stand-in only: no Cloud login exists yet.

Changed later on 2026-12-05: no product in foblet. At the user's word, foblet's code and README
name neither Jira nor Authentik any more. This is decision 2 applied to the login methods.

- **`login = "jira-session"` is now `login = "session"`.** The login path comes from the config
  (`session_login`), and so does the header by which the service marks an answer to an ended
  session (`session_ended`). foblet posts the entry's username and secret there as JSON.
- **`gate = "authentik"` is now `gate = "basic"`.** It was always a Basic login in front of the
  service, and nothing in it was Authentik's.
- **What a Jira block says** is in agent-config's `SETUP.md`: `session_login =
  "/rest/auth/1/session"` and `session_ended = "X-AUSERNAME: anonymous"`.
- **Gone from foblet, because it was Jira's alone:**
  - The header `X-Atlassian-Token: no-check` on every request. agent-config now has the Jira
    tool send it (`JIRA_CUSTOM_HEADERS`).
  - The refusal of Jira's other login and logout paths (`/login.jsp`, `/logout`,
    `os_username`, and so on). A program's own `POST`, `PUT` or `DELETE` to the configured
    login path is still refused. foblet stops reading a login, not misuse of one.
  - The CAPTCHA hint. A login answered with 401 counts as a wrong login and is not sent again
    for an hour or until its entry changes. Any other failure is tried again after a minute.
  - The name `atlassian.xsrf.token`. A login cookie is blanked out of answers when the service
    marks it `HttpOnly`. A cookie that pages may read is not.
- **A machine that has the old names in its config** needs the four new lines when it gets this
  foblet: an old name stops `foblet apply` with a message that names the line.

Proof, against the stand-in Jira with the real `mcp-atlassian`: behind a gate login, with nothing
in front, and Jira Cloud all pass, with attachments and images byte for byte. With the gate, the
stand-in ended the first session the way Jira does, and foblet logged in a second time and
answered. Not run: the real Jira, which needs root to install this foblet and change the config.

### Step 10: the tourikos machine

`thanostourik/TourikOS` pull request 33: module `28-foblet` builds foblet from a pinned commit
(`88b1d28` at first, `07c9279` since 2026-12-05), installs it and runs `foblet apply`, and the session launcher forwards every
`port = <number>` line of `/etc/foblet/foblet.toml`. The machine's config has `ssh-key`,
`sign_commits = true`, and one address, `jira` on port 7411 (`jira-session` behind `authentik`).

The machine was rebooted at 08:40:22 UTC and answered again at 08:41:44, on a newer kernel that was
waiting for a reboot (`7.0.0-44`). Nobody logged in at it.

```
boot                    09:41:24 CET
foblet.service active   09:41:34
t3code.service active   09:41:36
first SSH login         09:41:44
```

"Done when", in a T3 Code thread started after that reboot:

| # | Check | Result |
|---|---|---|
| 1 | `ssh -T git@github.com` | `Hi thanostourik! You've successfully authenticated`, with `identityagent /run/foblet/ssh.sock` |
| 1 | `ssh` to a company server | not run: no company host was contacted from this machine |
| 2 | Commit with no signing flags, pushed to a throwaway branch, then deleted | GitHub: `{"reason":"valid","verified":true}` |
| 2 | Fetch from the company git server | not run, for the same reason |
| 3 | Jira MCP search, limit 1 | succeeded, returned `ABC-1094` |
| 4 | `ls /var/lib/foblet` | `Permission denied` |
| 4 | The service's `/proc/<pid>/environ` | mode `-r--------`, not readable by `thanos` |
| 4 | `~/.git-credentials`, `jira-creds.json` | absent |
| 4 | The dev user's environment | not run: the machine's command guard refuses to list it. The search in "Steps 2 to 7 results" covers it on the throwaway machine. |
| 5 | A key changed in Passbolt only, at 08:37:15 UTC | the signer offered the new key at 08:38:06, same service process |
| 6 | `foblet set` of the same name | `probe-key loaded from store`; after `foblet rm`: `loaded from passbolt` |
| | GitLab path against a stand-in git server that needs a token | clone and push worked, no token on git's side |

Checks 5 and 6 ran before the reboot, with throwaway keys that are removed.

Left on the tourikos machine, for the user to decide:

- `~/.ssh/id_rsa` and `~/.ssh/id_ed25519` were deleted on 2026-12-05 at the user's request. With
  no key file in `~/.ssh`, `ssh -T git@github.com`, an SSH login, `git ls-remote` over SSH, a
  signed commit and a Jira request through the local address all still worked.
- The clone of the `desktop` repo in the dev user's home still holds the same private key, in
  `roles/base/templates/id_rsa.j2`, and its `base` role writes `~/.ssh/id_rsa` again when run.
- A commit made by root fails, because every commit is signed and only the dev user may use the
  signer.
- The checks of `23-github`, `25-gate` and `27-ssh-keys` were not run as they are, because each
  switches the gate to enforce.

## Decisions made while building steps 2 to 7

Made on 2026-12-04 without the user, who was not to be asked. Each has its reason.

1. **No environment variable for the signer.** Decided by the coordinator after the TourikOS proof,
   and confirmed by step 1: Ubuntu sets `SSH_AUTH_SOCK` itself in the user's services. `ssh` is
   pointed at the signer by its own config, and commit signing by git's config. See Design.
2. **`apply` sets git up to sign,** as the coordinator asked: the tourikos machine's user has no
   signing settings today. System git settings have the lowest priority, so a user's own win.
3. **The signing public key file is written by `apply`, not kept current by the service.** It
   must exist before the key is loaded, or signing would fail in the first seconds after a boot.
   If `apply` cannot load the key, a file from an earlier run stays. After the SSH key is replaced,
   `apply` must run again.
4. **Local addresses also listen on `[::1]`.** Asked by the coordinator: without it,
   `http://localhost:<port>` fails inside a TourikOS session. If the machine has no IPv6, only
   `127.0.0.1` is used.
5. **Passbolt items are all fetched at start and every minute, and kept only in memory.** One
   request brings everything, and a change in Passbolt is used within a minute. They are not saved
   to disk: the store is the place for what must be there without Passbolt. While Passbolt cannot
   be reached, what was fetched last stays in use. When Passbolt answers and refuses the account,
   it is dropped, so deleting an account in Passbolt cuts its machines off within a minute.
6. **A request in the first 30 seconds after start waits for Passbolt's first answer.** At boot the
   first `ssh` can come before the network does. After 30 seconds a request fails at once, and
   works again when Passbolt answers, with no restart.
7. **Two Passbolt items for one address or name: neither is used.** Using the wrong login can lock
   an account. `status` names the problem, and `foblet set` settles it.
8. **Addresses and names are compared in lower case and without a slash at the end.** A key with
   `://` in it is an address and is compared with an item's addresses. Any other key is a name.
9. **The store is read from disk at each lookup.** A `set` or `rm` works at once and needs no
   message to the service. A store file is named by a hash of its address or name. Root's
   commands reach the store's files through the one folder they opened, so a link planted there
   by the foblet user cannot lead root to a file outside it.
10. **A local address drops the caller's cookies and keeps the service's cookies to itself,** for
    every login method. A session cookie can stand in for the login.
11. **`jira-session` does not send a login again that was refused as wrong, until its entry
    changes or an hour has passed.** Jira asks for a CAPTCHA after a few failed logins, and a
    directory behind it can lock the account. The same wrong password from every request of an
    agent would get there fast. Any other failed login is tried again after a minute.
12. **Requests that saw the same Jira session end share one new login.** The script it is ported
    from logged in once for each of them.
    A changed login or gate entry ends the session at once, so a `foblet set` wins for Jira too.
    A program's own login or logout request to Jira is refused: the login would count as a failed
    one of the real account, and the logout would end the session for every program.
    A session also counts as ended when Jira answers as an anonymous visitor (`X-AUSERNAME:
    anonymous`), which it does without an error where anonymous visitors may read.
13. **`gate` is only allowed with `jira-session`.** Authentik takes the login header, so `basic`
    and `bearer`, which need that header, cannot pass it.
14. **Who is calling is read from Linux, not from a token.** On the sockets, Linux gives the
    caller's user. On a local address, foblet finds the caller's connection in `/proc/net/tcp`,
    where each has its owner. The socket files are open to everyone, and the check decides.
15. **A local address refuses a page in a browser.** The dev user's browser runs as the dev user,
    so the check of the caller's user lets it through, and a web page could then use the login. A
    request that a browser marks as its own (`Origin` or `Sec-Fetch-Site`) is refused, and so is
    one that arrives under a host name other than `localhost` or a loopback address, which is how
    a page reaches a local port under its own name or as `0.0.0.0`. The script this replaces asked
    for a token instead, which foblet does not have. `TRACE` and `CONNECT` are not forwarded: a
    service that answers `TRACE` sends the request back, with the login in it. For the same reason
    foblet blanks its own login out of every answer, with `x` characters of the same length:
    GitLab's Git LFS endpoint, for one, answers with the login header it was sent. Only an exact
    copy is found, and only of a secret of 8 characters or more. Git LFS through a local address
    does not work in this version because of it. A path with `..` is refused, so a login for
    `https://host/jira` cannot be sent to another service on that host.
16. **The commands talk to the service over a second socket, `/run/foblet/control.sock`,** for
    `list`, `status` and the reload that `apply` and `connect` ask for.
17. **`connect passbolt` logs in before it saves.** A wrong key or passphrase is found while the
    person is still there.
18. **Not built, because nothing asked for them:** a command to disconnect Passbolt, a command to
    remove foblet (the README has the steps), and Passbolt accounts with a second login step.
19. **No automated tests in the repo.** The user's rule is to write none unless asked. The proofs
    ran in the throwaway machine, and their stand-in programs were not kept.

## Done when

On each machine, after a reboot with nobody logging in, in a T3 Code thread:

1. `ssh -T git@github.com` greets the user, and `ssh` to a company server opens a shell.
2. A signed commit is made and pushed to GitHub, and a fetch from the company git server works.
3. A Jira tool call returns an issue.
4. As the dev user, opening `/var/lib/foblet/` gives "permission denied", and no credential shows
   up in the dev user's files, environment or process list.
5. A password changed in Passbolt is picked up without touching the machine.
6. An entry typed in with `foblet set` wins over the same entry in Passbolt.

On the desktop only: a fetch from the client GitLab works, and `~/.git-credentials` holds no token.
On the tourikos machine the GitLab path is proven against a stand-in git server.

## Limits

- **Root can read everything foblet holds.** So can anyone who takes the disk out of a machine whose
  disk is not encrypted, like the desktop's. This is new for the SSH key and for the Jira and
  Authentik logins: today a passphrase and the Bitwarden master password protect them. It is the
  price of working after a reboot with nobody typing. Decision 11 is the later answer for machines
  that can be stolen.
- **The desktop's Docker is a way to root.** It exists today. An agent that deliberately attacks the
  machine can use it. Closing it means rootless Docker, which TourikOS already has and which is not
  part of this version for the desktop.
- **Use is not limited.** An agent can use the key and the addresses for anything they allow, as it
  can today. foblet stops reading, not use.
- **Until Passbolt answers after a boot, its entries are missing.** If `ssh` is needed to repair
  the Passbolt server itself, that key belongs in the store.
- **The git settings are system-wide.** On a machine that other people use git on, their requests
  for a `git = true` host are refused, and with `sign_commits` their commits fail. Their own git
  config wins over both.

## After the first version

Agreed in outline, planned when reached.

- **Project secrets.** foblet starts an app with the real values as environment variables. No file
  is written and nothing is copied by hand. An agent that deliberately inspects the app it started
  can read them, which the user accepts.
- **Sharing in the company.** A project lead creates a Passbolt folder per project and shares it.
  Known from Passbolt's documentation: only admins create accounts unless self-registration by email
  domain is on, only an item's owner can share it, and a folder does not pass its sharing on to
  items added later through the API.
- **Password after boot.** Decision 11.
- **Add-ons.** Login methods and sources that others write, without changing foblet.
- **Windows.**
