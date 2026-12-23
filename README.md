# foblet

Lets programs on a Linux machine use credentials without being able to read them.

On a machine where coding agents work, `ssh`, `git` and web services such as an issue tracker need credentials. An
agent that runs as you can read anything you can read: your SSH key, a token in
`~/.git-credentials`, a password in an environment variable. foblet moves the credentials to a
separate system user. Your programs ask foblet to sign or to forward a request, and never get the
credential itself. It starts at boot, so everything works after a reboot with nobody typing. A
machine that can be stolen can have its store sealed instead, with a password typed once after each
boot.

## How it works

- **The foblet user.** `foblet install` creates a system user named `foblet`. Nobody logs in as
  it. Linux does not let other users open its files or look into its running programs.
- **The service.** One background program, `foblet.service`, runs as the foblet user from boot and
  holds the credentials in memory.
- **Entries.** An entry is one credential. It has an address (`https://tracker.example.com`) or a
  name (`ssh-key`), and holds an optional username, a secret, and an optional note.
- **The store.** foblet's own folder of entries, `/var/lib/foblet/`. Only the foblet user and root
  can open it. It is not encrypted unless you seal it (`sudo foblet seal`).
- **A source.** A password manager that foblet fetches entries from: Passbolt, Bitwarden (its
  cloud, or a self-hosted Bitwarden or Vaultwarden), or a program of your own for any other. One
  is connected at a time.
- **The lookup.** Whatever needs a credential asks for the entry by its address or name. foblet
  looks in the store first, then in the connected source, and uses the first match.
- **The signer.** An SSH agent at `/run/foblet/ssh.sock`. It lists its keys and signs with them.
  It never hands a key out, and it refuses to add or remove keys.
- **The service socket.** `/run/foblet/api.sock`. A module, such as a `foblet` command for one
  service, sends its HTTP requests here. The service adds the logins, sends the request to the
  service over HTTPS, and returns the answer without any login in it.
- **Modules.** What foblet knows about one kind of service. An official module is built into
  foblet, for a product many companies use: `jira` is the first. A custom module is a file for
  something specific to one company, such as the sign-in in front of its services (a front login).
  It is installed with `sudo foblet module add`.
- **Local addresses.** An address on the machine, such as `http://127.0.0.1:7412`, that stands for
  one git server. git sends its requests there, and they are forwarded with the login added.
- **One user.** Only the user named in the config file may use the signer, the service socket and
  the local addresses. Any other Linux user on the machine is refused. A page in that user's browser
  is refused too: a local address is for programs, and a browser cannot reach a socket file.

## Install

foblet needs a Linux with systemd, on amd64 or arm64. `ssh` needs OpenSSH, and the git parts need
git.

Download the latest release into a new empty folder, check it, and install it. The check needs
`curl` and OpenSSL 3.0 or newer (Ubuntu 22.04 and Linux Mint 21 on); with an older one, build foblet
yourself as described below. Put the user who may use the credentials in place of `thanos`:

```sh
cd "$(mktemp -d)"
arch=$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')
tag=$(curl -fsSL https://api.github.com/repos/thanostourik/foblet/releases/latest |
  sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p')
base=https://github.com/thanostourik/foblet/releases/download/$tag
curl -fsSL --remote-name-all "$base/foblet-linux-$arch" "$base/SHA256SUMS" "$base/SHA256SUMS.sig" \
  https://raw.githubusercontent.com/thanostourik/foblet/main/internal/cli/release-key.pem
openssl pkeyutl -verify -pubin -inkey release-key.pem -rawin -in SHA256SUMS -sigfile SHA256SUMS.sig &&
  sha256sum --check --ignore-missing SHA256SUMS &&
  chmod +x foblet-linux-$arch &&
  test "$(./foblet-linux-$arch version)" = "$tag" &&
  sudo ./foblet-linux-$arch install --user thanos ||
  { echo "foblet was not installed: see the lines above"; false; }
```

`install` runs only when every check passed, the same checks `sudo foblet update` makes: `openssl`
prints `Signature Verified Successfully`, `sha256sum` prints `foblet-linux-amd64: OK` (or `arm64`),
and the program says it is the version of the release (that check prints nothing of its own). When
a check fails, the block ends with `foblet was not installed`: delete the folder and do not run the
file. When every check passed but `install` itself failed, it prints its error first: fix that
and run `sudo ./foblet-linux-$arch install --user thanos` again in the same folder.
`release-key.pem` is the public key that every release is signed with.

This copies the program to `/usr/local/bin/foblet`, creates the `foblet` user, the store and
`/etc/foblet/foblet.toml`, and starts `foblet.service`, which also starts at every boot. Without
`--user`, the user who ran `sudo` is used. The downloaded folder can be deleted afterwards. Later
versions come with `sudo foblet update`.

To build it yourself instead, use Go 1.26.12 or newer (an older Go, from 1.21 on, downloads the
right version by itself), then run the result's `install` the same way:

```sh
git clone git@github.com:thanostourik/foblet.git
cd foblet
go build -o foblet .
```

A build of your own says `dev` as its version, and `sudo foblet update` replaces it with the latest
release.

`install` and `apply` print nothing when they succeed, and running them again changes nothing. An
existing `/etc/foblet/foblet.toml` is never touched.

Then set it up in this order:

1. Give foblet its credentials: `sudo foblet connect passbolt` or `sudo foblet connect bitwarden`,
   or `sudo foblet set` for each entry.
2. Edit `/etc/foblet/foblet.toml` (next section).
3. Run `sudo foblet apply`.
4. Check with `foblet status`.

## The config file

`/etc/foblet/foblet.toml` is written by root and readable by everyone. It holds no secret.

```toml
user = "thanos"

[ssh]
keys = ["ssh-key"]
sign_commits = true

[address.gitlab]
upstream = "https://gitlab.example.com"
port = 7412
login = "basic"
git = true
```

- `user`: the Linux user who may use the signer, the service socket and the local addresses.
- `[ssh] keys`: the names of the entries that hold SSH keys. Leave the list empty to not use the
  signer.
- `[ssh] sign_commits`: `true` makes git sign every commit of every repo on the machine. Without
  it, git is still set up to sign with the first key when asked (`git commit -S`).
- `[address.<name>]`: one local address, for a git server over HTTPS. The name is yours to choose.
  - `upstream`: the real service, `https://host` or `https://host/path`. A plain `http://` address is
    refused, because the login would cross the network unencrypted.
  - `port`: the port of the local address. It listens on `127.0.0.1` and `[::1]` only. Write it
    on its own line as `port = <number>`: other tools read these lines.
  - `login`: how the login is added.
    - `basic`: the entry's username and secret, as an HTTP Basic login.
    - `bearer`: the entry's secret, as a Bearer token.
  - `git`: must be `true`: local addresses are only for git. It makes git send every request for
    `upstream` to the local address. Other programs reach a service through the service socket.

**Which entry an address uses.** The one whose address is `upstream`: in the example above,
`https://gitlab.example.com`.

**What an address passes on.** The same as the service socket: it drops the caller's login header
and cookie, never passes the service's `Set-Cookie`, trailers or 1xx answers back, does not forward
`TRACE`, `CONNECT`, a protocol upgrade or a path with `..` in it, and replaces a login that the
service sends back with `x` characters. So that it can find that login, it always asks for the whole
answer, uncompressed (it drops `Range`), and refuses an answer that comes back compressed or in part. git over
HTTPS needs none of what it drops. A connection that is idle for 30 seconds is closed.

After every change to the file, run `sudo foblet apply`.

## Commands

A secret is typed at a prompt, or read from a file. It is never given as an argument, because
every user on the machine can see the arguments of running programs. With a file option, nothing
is asked, so the commands also work with no terminal. A file named `-` is read from standard input.

### `sudo foblet install [--user <name>]`

Sets up the program, the foblet user, the store, the config file and the service. See Install.

### `sudo foblet set <address or name> [--username <name>] [--secret-file <file>] [--note-file <file>]`

Saves an entry in the store. On a terminal it asks for what you did not give:

```sh
sudo foblet set https://gitlab.example.com
# Username (optional): thanos
# Secret:
```

With no terminal:

```sh
sudo foblet set https://gitlab.example.com --username thanos --secret-file /root/token.txt
```

Line breaks at the end of the secret file are dropped. The note is for text that does not fit
on a line. An SSH key is saved with the private key file as the note and the key's passphrase as
the secret:

```sh
sudo foblet set ssh-key --note-file /root/id_ed25519 --secret-file /root/passphrase.txt
```

For a key with no passphrase, leave `--secret-file` out and press Enter at the prompts. Delete the
files you read from when you are done. The service uses a new or changed entry at once.

### `sudo foblet rm <address or name>`

Removes an entry from the store. If the connected source has an entry for the same address or
name, that one is used from then on.

### `sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>] [--replace]`

Connects foblet to one Passbolt account: the server's address, the account's private key (the
recovery kit file that Passbolt gave you at setup), and the passphrase of that key. foblet logs in
once to check them. If the login fails, nothing is saved. If the service then cannot fetch with
it, `connect` says so and exits with an error, and the account stays saved. On a terminal it asks
for what you did not give.

```sh
sudo foblet connect passbolt --url https://passbolt.example.com --key-file /root/passbolt-key.asc --passphrase-file /root/passbolt-pass.txt
```

The address must be `https://`, or `http://` on this machine.

The key and passphrase are saved in the store, so the service can log in after a reboot. Run the
command again to connect to another account or server.

One source is connected at a time, so connecting replaces the source that is connected, of any
kind. Before it asks for anything else, `connect` names that source and asks whether to replace it:
anything but `y` or `yes` saves nothing. `--replace` replaces it without asking, and with no
terminal `connect` refuses to replace a source without `--replace`. The same holds for
`connect bitwarden` and `connect command`.

### `sudo foblet connect bitwarden [--url <address>] [--client-id <id>] [--client-secret-file <file>] [--password-file <file>] [--replace]`

Connects foblet to one Bitwarden account, in Bitwarden's cloud or on a server of your own, such as
Vaultwarden. It replaces the connected source, Passbolt too, once you confirm it or give `--replace`
(see `connect passbolt`).

- `--url`: the address of the web vault. `https://vault.bitwarden.com` for Bitwarden's cloud,
  `https://vault.bitwarden.eu` for its European cloud, or your own server's address.
- `--client-id` and `--client-secret-file`: the account's API key. In the web vault: Settings,
  Security, Keys, View API key. foblet logs in with it, so no second login step (2FA) and no
  email code for a new device stand in the way.
- `--password-file`: the account's master password. Bitwarden encrypts the items with it, and
  foblet needs it to decrypt them. The server never sees it.

foblet logs in once and decrypts the account's items to check them. If that fails, nothing is
saved. If the service then cannot fetch with it, `connect` says so and exits with an error, and the
account stays saved. On a terminal it asks for what you did not give.

```sh
sudo foblet connect bitwarden --url https://vault.example.com --client-id user.0e5e3f7c-… \
  --client-secret-file /root/bw-client-secret.txt --password-file /root/bw-password.txt
```

The API key and master password are saved in the store, so the service can log in after a
reboot. Each machine shows as a device named `foblet` in the account's devices. On a machine with a
sealed store, each `connect` adds a new one, because the command cannot read the device it saved.

### `sudo foblet connect command [--program <path>] [--secret-file <file>] [--replace]`

Connects foblet to a password manager it does not include, through a program that prints the
entries. The program's calling convention is below, under
[A password manager foblet does not include](#a-password-manager-foblet-does-not-include).

- `--program`: the program's full path, without `..`. Only a program that root alone can change is accepted:
  root must own it, every folder above it and every symbolic link on the way to it, and nobody
  else may write to them. foblet checks this again before each run, and runs the file it checked.
- `--secret-file`: an optional secret, such as the password manager's token, saved in the store
  and given to the program on standard input at each run.

foblet runs the program once to check it. If it fails, nothing is saved. Then the service fetches
with it, inside its sandbox: if that fails, `connect` says so and exits with an error, and the
source stays saved.

```sh
sudo foblet connect command --program /usr/local/lib/foblet/sources/example --secret-file /root/example-token.txt
```

### `sudo foblet seal [--password-file <file>]`

Seals the store with a password, for a machine that can be stolen. On a terminal it asks for the
new password twice. Every entry and the connected source's settings are then encrypted on disk, and
only the service can open them, after you give it the password. Without the password, the disk
gives none of them away.

```sh
sudo foblet seal
# Password:
# Password again:
# The store is sealed. Run "sudo foblet unlock" now and after each boot.
```

From then on, the service starts locked: after a boot, a restart and `sudo foblet update`. While it
is locked, nothing that needs an entry works: `ssh`, git, Jira and the source all wait for
`sudo foblet unlock`, and `foblet status` says so. `set`, `rm` and `connect` still work, and what
they save is sealed too.

The store holds a key pair. The public key is in `/var/lib/foblet/format.json`, so `set` and
`connect` can seal with no password. The private key is in the same file, encrypted with a key that
is made from the password with Argon2id. Each file is sealed to the public key with HPKE.

Running `seal` again asks for the password and seals any file a run that stopped half way left
open. To change the password, `unseal`, then `seal` again. If you forget the password, the entries
are lost: remove `/var/lib/foblet`, run `sudo foblet install` and `sudo systemctl restart foblet` to
start with an empty store.

The service is never swapped out, so the key it holds once unlocked stays off the disk. Hibernation
still writes memory to disk, unless the disk or its swap is encrypted. Sealing does not wipe what
the store held before: the disk may still hold the old files in its free space, so change the
credentials you saved before you sealed, or seal a fresh machine.

### `sudo foblet unlock [--password-file <file>]`

Gives the service the password of the sealed store. The service keeps the store's key in memory
until it stops, so everything works again until the next boot. A wrong password is refused and
changes nothing.

```sh
sudo foblet unlock
# Password:
# Unlocked: foblet uses the sealed store until the service stops.
```

### `sudo foblet unseal [--password-file <file>]`

Turns a sealed store back into one that needs no password: every file is written decrypted again,
and the service works after a boot with nobody typing.

### `sudo foblet apply`

Reads the config file and wires the machine to it. It writes these files in full each time, so a
setting that you take out of the config file is taken off the machine too:

- `/etc/ssh/ssh_config.d/50-foblet.conf`: makes `ssh` use the signer, for the configured user only.
  This also covers `git` over SSH, `scp` and `rsync`.
- `/usr/local/lib/foblet/ssh-keygen`: a three-line script that git calls to sign. It runs
  `ssh-keygen` with the signer, for the configured user only.
- `/etc/foblet/signing-key.pub`: the public half of the first key in `[ssh] keys`.
- `/etc/foblet/gitconfig`: git's settings. It makes git sign with the files above
  (`gpg.format ssh`, `gpg.ssh.program`, `user.signingkey`, and `commit.gpgsign` if
  `sign_commits` is on), and sends requests for each local address's upstream to the local address
  (`url.<local address>.insteadOf`). One `include` line for this file is added to `/etc/gitconfig`.
- `/etc/systemd/system/user@<user id>.service.d/foblet.conf`: makes the user's own services start
  after foblet at boot.

Then it tells the running service to read the config file again.

These are system-wide git settings, which have the lowest priority in git: a setting in your own
`~/.gitconfig` or in a repo still wins. None of this depends on the `SSH_AUTH_SOCK` environment
variable.

If the first SSH key cannot be loaded yet, `apply` wires everything else, says why, and leaves the
git signing settings out. Run it again once `foblet status` shows the key. If an earlier run
already saved the public half of that same key, the signing settings stay as they were.

### `sudo foblet module add <file>`

Installs a custom module file into `/etc/foblet/modules/` and tells the running service to read it.
The file is named `<name>.toml`, and its name is the module's name, which can't be the name of an
official module. Today a module file describes one
thing, a front login: a login that foblet adds to every request for some hosts. It is for a sign-in
in front of some services, such as a company's sign-in proxy, that takes a username and password of
its own, or for a service whose program cannot name a login itself, such as
[the GitHub CLI](#the-github-cli).

```toml
[front]
hosts = ["jira.example.com"]
login = "https://jira.example.com/auth-gate"
type = "basic"
```

- `hosts`: the host names that get the login. Add `:port` for a port other than 443. One host can
  be in only one module.
- `login`: the address or name of the entry that holds the login.
- `type`: how the login is added to every request that goes through the service socket to those
  hosts.
  - `basic`: the entry's username and secret, as an HTTP Basic login.
  - `bearer`: the entry's secret, as a Bearer token. When one of the hosts redirects to a host that is
    not in the list, such as a download server, the service socket also takes `GET` and `HEAD` requests
    for that host for a minute, and sends them with no login.

A module's login takes the request's `Authorization` header, so a service behind a sign-in must log
in another way, for example with a session cookie. foblet refuses a request that would need the header
twice. Running the command again with the same file changes nothing. To change a module, edit the file
and add it again.

### `sudo foblet module rm <name>`

Removes the custom module with that name, and tells the running service.

### `foblet module list`

Prints each official and custom module with what it does.

```text
jira         official, "foblet jira": a session login on self-hosted Jira, the email and API token on Jira Cloud
signin       basic front login for jira.example.com, with the entry https://jira.example.com/auth-gate
```

### `foblet jira --url <jira address> [--json] <command>`

Uses a Jira with the login of the entry whose address is `--url`. The command runs as you and
holds no secret: it sends its requests over the service socket, and the service adds the login.

```sh
foblet jira --url https://jira.example.com search 'assignee = currentUser() AND resolution = Unresolved'
```

| command | what it does |
| --- | --- |
| `search <jql> [--max <n>]` | the issues that match, at most 50 unless `--max` says otherwise |
| `view <key>` | one issue, with its links, attachments and comments |
| `create --project <key> --type <name> --summary <text> [--description <text>] [--field <id>=<value>]...` | a new issue |
| `edit <key> [--summary <text>] [--description <text>] [--field <id>=<value>]...` | changes fields |
| `comment <key> <text>` | adds a comment |
| `transition <key> [<name>] [--field <id>=<value>]...` | moves the issue by a transition or status name; with no name, lists its transitions |
| `assign <key> <user>` | a username, or an account id on Jira Cloud; `none` unassigns |
| `link <key> <type> <other key>` | `link PROJ-1 Blocks PROJ-2` makes PROJ-1 block PROJ-2 |
| `attachment download <key> [<id or file name>...] [--to <folder>]` | all attachments, or the ones named, into the current folder; an existing file is never replaced |
| `attachment upload <key> <file>...` | adds files to the issue |
| `api <method> <path> [--data <json>]` | any other Jira call, such as `api GET /rest/api/2/myself`; prints Jira's answer as it is |

- A `--description`, a comment's text or `--data` given as `-` is read from standard input. Put
  `--` before a text or file name that starts with `-`. The value of `--field` is JSON,
  such as `5`, `"text"` or `["a","b"]`; a value that is not JSON is taken as text.
- Output is plain text, or JSON with `--json`. The JSON has the same fields for both kinds of
  Jira; `view --json` adds every other field Jira sent, when it is not null, under `fields`.
- Issues are read and written through Jira's API version 2, which takes descriptions and comments
  as plain text (Jira's wiki markup).
- **Self-hosted Jira** logs in with a session, from the entry's username and password. The session
  stays in the service, and foblet logs in again when Jira ends it. A program's own login or logout
  at `/rest/auth/<version>/session` is refused, so it can't end the session or count as a failed
  login. A host behind a front login gets that login too.
- Creating a personal access token (`/rest/pat/<version>/tokens`) is refused with any login, because
  Jira's answer would hold a new login that the program can read.
- **Jira Cloud** (`*.atlassian.net`) logs in with the entry's username as the account's email and
  its secret as an API token.
- A redirect is followed only for a `GET` with no body, at most 10 times, and never from `https` to `http`. A
  redirect to another host, such as Jira Cloud's attachment downloads, goes there directly, with no
  login.

### `foblet list`

Prints the address or name of every entry, and where it is. Never a username, a secret or a note.

```text
store     https://gitlab.example.com
passbolt  Jira     https://jira.example.com
passbolt  ssh-key
```

### `foblet status`

Shows what is loaded, what is missing, and why. It exits with 1 when something is wrong, so a
script can check it.

```text
user       thanos
store      1 entry
passbolt   https://passbolt.example.com, 3 entries, fetched 12s ago

ssh keys   signer at /run/foblet/ssh.sock
  ssh-key      loaded from passbolt, ssh-rsa SHA256:j53aZNMQzIKQli94q8i57AqtCdnUssI9To0OwDe4924

modules    requests at /run/foblet/api.sock
  signin       front login for jira.example.com
               login entry https://jira.example.com/auth-gate: loaded from passbolt

addresses
  gitlab       http://127.0.0.1:7412 -> https://gitlab.example.com (basic)
               login entry https://gitlab.example.com: loaded from store
```

With a sealed store, the store line ends in `, sealed`. While the service is locked it says:

```text
store      PROBLEM: the store is sealed and foblet is locked: run "sudo foblet unlock"
source     unknown while foblet is locked
```

`list` and `status` work for the configured user and for root.

### `sudo foblet update`

Asks GitHub for the latest release. When it is newer than the installed foblet, it downloads
`SHA256SUMS`, `SHA256SUMS.sig` and the program for this machine, and checks, in this order:

1. the signature of `SHA256SUMS`, with the public key built into the installed foblet;
2. the program's checksum in `SHA256SUMS`;
3. that the program runs here and says it is the version of the release.

Then it runs the new program's `install`, which puts it in place and restarts the service, and
prints `foblet updated from v0.1.0 to v0.2.0`. With a sealed store, run `sudo foblet unlock` after
it. If any check fails, it says which one and changes
nothing: the installed foblet keeps running. When foblet is already the latest, it prints nothing
and changes nothing. A release older than the installed foblet is never installed.

Nothing updates foblet by itself. Run this by hand when you want a new version.

### `foblet version`

Prints the version of this foblet, such as `v0.1.0`, or `dev` for a build of your own.

## How entries map to Passbolt items

foblet reads every item the connected account can see, of Passbolt's older and newer item types.

| foblet asks for | Passbolt item that matches |
| --- | --- |
| an address, such as `https://jira.example.com` | the item that has this address as its URI. Upper and lower case and a slash at the end do not matter. |
| a name, such as `ssh-key` | the item with this name. Upper and lower case do not matter. |

| part of the entry | where it is in the item |
| --- | --- |
| username | Username |
| secret | Password |
| note | Description (the encrypted one) |

So in Passbolt:

- **A login** is an item whose URI is the service's address, with its username and password.
- **A custom module's login** is an item whose URI is the address in the module file's `login`, with
  the username and password that the sign-in takes, or with a `bearer` module's token as the password.
- **Jira Cloud** is an item whose URI is the site's address, such as `https://example.atlassian.net`,
  with the account's email as the username and an API token as the password.
- **The SSH key** is an item named `ssh-key` (or whatever name is in `[ssh] keys`). Its password
  field holds the key's passphrase, and may be empty. Its description holds the whole private key
  file, from `-----BEGIN` to `-----END`.

If two items match the same address or name, foblet uses neither and `foblet status` says so. Keep
one, or save the one to use with `foblet set`. An item that foblet cannot read is left out, and
`foblet status` counts it.

foblet fetches all items when the service starts and again every minute. A value changed in
Passbolt is used within a minute, with no restart. If Passbolt cannot be reached, foblet keeps
using what it fetched last. If Passbolt answers and refuses the account, for example because the
account was deleted, foblet drops what it fetched.

## How entries map to Bitwarden items

foblet reads every item the connected account can see: its own, and those of the organizations it
belongs to, through the collections it can open. Items in the trash or the archive are left out.

| foblet asks for | Bitwarden item that matches |
| --- | --- |
| an address, such as `https://jira.example.com` | the login that has this address as one of its URIs. Upper and lower case and a slash at the end do not matter. |
| a name, such as `ssh-key` | the item with this name. Upper and lower case do not matter. |

| Bitwarden item | username | secret | note |
| --- | --- | --- | --- |
| Login | Username | Password | Notes |
| Secure note | | | Notes |
| SSH key | | | the private key |

Cards and identities are not used. So in Bitwarden:

- **A login, a front login or Jira Cloud** is a login whose URI is the address, as for Passbolt.
- **The SSH key** is an item named `ssh-key` (or whatever name is in `[ssh] keys`): an SSH key
  item, or a secure note whose notes hold the whole private key file. Bitwarden's SSH keys have
  no passphrase.

**Sharing with foblet.** Give foblet an account of its own, such as `foblet@example.com`, and make
it a member of an organization with read-only access to one collection. Put the credentials foblet
should use in that collection. foblet sees new items at its next fetch, and removing the account
from the organization takes them away.

If two items match the same address or name, foblet uses neither and `foblet status` says so. An
item that foblet cannot decrypt is left out, and `foblet status` counts it.

foblet fetches all items when the service starts and again every minute. If the server cannot be
reached, foblet keeps using what it fetched last. If it refuses the API key, for example because the
key was rotated or the account was deleted, foblet drops what it fetched. If the master password was
changed, foblet keeps what it fetched last, and `foblet status` says the master password does
not unlock the account: run `foblet connect bitwarden` again.

## A password manager foblet does not include

A program installed by root can give foblet the entries of any password manager, the way git
credential helpers give git its logins. foblet runs it when the service starts and every minute,
and treats what it prints like the items of any other source: the same lookup, `list` and
`status`.

- foblet runs `<program> list` as the foblet user, in `/`, with only `PATH` in its environment
  and the saved secret on standard input. It runs inside the service's sandbox: the files are
  read-only except a private `/tmp`, `/home` is hidden, and it can't make a sandbox of its own, so
  a program started through `bwrap`, Flatpak or a container fails. Interpreters and programs that
  compile while they run, such as Python, Node and Java, work. It must finish within 30 seconds.
  When it ends, foblet stops whatever it left running in its process group, so a helper that
  should keep running must start a session of its own (`setsid`).
- It prints the entries on standard output, as JSON, at most 16 MB:

  ```json
  {"items": [
    {"name": "ssh-key", "note": "-----BEGIN OPENSSH PRIVATE KEY-----\n…\n-----END OPENSSH PRIVATE KEY-----\n"},
    {"name": "GitLab", "uris": ["https://gitlab.example.com"], "username": "me", "secret": "glpat-…"}
  ]}
  ```

  `items` must be there, even when it is empty, and nothing may follow the JSON. `name`, `uris`,
  `username`, `secret` and `note` may each be left out. A field foblet does not know fails the
  whole run, so a misspelt field is not quietly an empty secret. An item with
  neither a name nor a URI is left out, and `foblet status` counts it.
- Exit status 0: these are the entries. Exit status 77 (`EX_NOPERM`): the password manager refused
  the account, and foblet drops what it fetched before. Any other exit status, or no end within 30
  seconds: foblet keeps what it fetched last, and `foblet status` shows the last line the program
  wrote on standard error. The last 64 KB it writes on standard error go to foblet's journal
  (`journalctl -u foblet`), one line at a time.

An example, for entries kept in a file that only root and the foblet user can read:

```sh
#!/bin/sh
# /usr/local/lib/foblet/sources/example: root owns it, mode 755
[ "$1" = list ] || { echo "usage: example list" >&2; exit 2; }
exec cat /etc/foblet-example/items.json
```

## Using it

- **`ssh`, `git push`, `scp`:** nothing to do. They sign through foblet with no passphrase.
- **Signed commits:** `git commit -S`, or every commit with `sign_commits = true`. To have GitHub
  or GitLab show them as verified, add `/etc/foblet/signing-key.pub` to your account as a signing
  key. If your own git config already sets `user.signingkey` to another key, yours wins: remove it
  to sign through foblet.
- **git over HTTPS:** nothing to do. Repos keep their remote URLs. Remove the old token from
  `~/.git-credentials`.
- **Jira:** `foblet jira`, above.
- **A service through the service socket:** a module sends plain HTTP over
  `/run/foblet/api.sock`, with the service's host in the `Host` header. foblet sends it on over
  HTTPS. Two headers name the service login: `Foblet-Login` (`basic`, `bearer`, or `jira`, the login of
  the jira module) and `Foblet-Address`, the address of the entry. The login goes only to paths under
  that address. A host behind a front login gets the front login too, and a request with neither
  login is refused, unless it follows a redirect of a `bearer` module's host. foblet drops any login
  header, cookie and `Foblet-` header the caller sends, never passes the service's `Set-Cookie`,
  trailers or 1xx answers back, does not forward `TRACE`, `CONNECT`, a protocol upgrade or a path
  with `..` in it, and replaces a login that the service sends back with `x` characters.
  It drops `Range`, so an answer always comes whole and a partial download cannot be resumed, and it
  refuses an answer that the service sent compressed or in part. The service has handled the request
  by then, so do not repeat a write after that error. It does not follow redirects. By hand, with `curl`:

  ```sh
  curl --unix-socket /run/foblet/api.sock -H 'Foblet-Login: bearer' \
    -H 'Foblet-Address: https://gitlab.example.com' http://gitlab.example.com/api/v4/user
  ```
- **The GitHub CLI:** see [below](#the-github-cli).
- **Another program that wants an SSH agent:** start it with
  `SSH_AUTH_SOCK=/run/foblet/ssh.sock`.

## The GitHub CLI

`gh` normally keeps your GitHub token where any program of yours can get it: `gh auth token` prints
it. With these steps the token is only in foblet, and `gh` sends its requests to the service socket,
where foblet adds it. Checked with `gh` 2.108.0. Run the commands as the configured user:

1. Take the token that `gh` has out of it. `gh auth status` lists your accounts. For each one:

   ```sh
   gh auth logout --hostname github.com --user <account>
   ```

   If `GH_TOKEN` or `GITHUB_TOKEN` is set in your shell's files, such as `~/.bashrc`, delete that line
   and open a new terminal. A program may have read the old token already, so end it too: `gh auth
   logout` revokes a token that `gh auth login` made in the browser, and prints a warning for one that
   you have to delete yourself at <https://github.com/settings/tokens>.
2. If `gh` is also git's login for GitHub (`gh auth setup-git`), remove that. git then needs an
   SSH key in the signer:

   ```sh
   git config --global --unset-all credential.https://github.com.helper
   git config --global --unset-all credential.https://gist.github.com.helper
   ```

   A local address for `https://github.com` works for git too, but it changes the address that `gh`
   reads from a clone, so `gh` no longer knows the repository and needs `-R owner/repo` each time.
3. Make a new token at <https://github.com/settings/personal-access-tokens>, for only the
   repositories and permissions you need, and save it in foblet. Leave the username empty and paste
   the token as the secret:

   ```sh
   sudo foblet set https://api.github.com
   ```

   With a password manager connected, an item with this address works too.
4. Save this as `github.toml` and install it with `sudo foblet module add github.toml`:

   ```toml
   [front]
   hosts = ["api.github.com", "uploads.github.com"]
   login = "https://api.github.com"
   type = "bearer"
   ```
5. Point `gh` at the socket, and sign it in with a word in place of the token. `gh` does nothing
   before it has some token, and foblet replaces whatever it sends:

   ```sh
   gh config set http_unix_socket /run/foblet/api.sock
   echo foblet | gh auth login --hostname github.com --with-token
   ```

   If git uses an SSH key for GitHub, also run `gh config set git_protocol ssh --host github.com`, so that
   `gh repo clone` does too.
6. Check it: `gh auth status` shows your account, and `gh auth token` prints `foblet`.

What works: everything that uses GitHub's API, such as `gh pr`, `gh issue`, `gh run`, `gh release`
with its uploads and downloads, and `gh api` for REST and GraphQL. `gh pr create`, `gh pr checkout` and
`gh repo clone` run git, which uses its own login (step 2).

What does not work, because `gh` sends it to the socket for a host that is not in the module:

- `gh auth login` in the browser and `gh auth refresh`. Change the token with `sudo foblet set`.
- `gh attestation`, `gh release verify` and `gh codespace ssh`.
- A file of a gist that is too long for GitHub's API, in `gh gist view`.
- An account on another GitHub server, until its host has a module of its own.

`gh agent-task` does not work either: it only takes a token from `gh auth login` in the browser.

To undo it: `gh config set http_unix_socket ""`, `gh auth logout`, `sudo foblet module rm github` and
`sudo foblet rm https://api.github.com`.

GitHub's API has no call that returns the token or makes another personal access token. It does give
out smaller, temporary credentials, and foblet passes them on: a clone token for one private repository
(`temp_clone_token`), signed download links, and tokens that register an Actions runner, when the token
in foblet may administer the repository. A token that may add SSH keys or deploy keys also lets a
program add a key of its own, which keeps working after the token is gone. Give the token none of
those permissions if you do not need them.

## What was used

The service writes one line to the systemd journal each time a login or a key is used:

```sh
journalctl -u foblet | grep 'INFO used'
```

```text
Dec 23 10:14:02 laptop foblet[812]: INFO used program=curl pid=4121 login=https://gitlab.example.com method=GET url=https://gitlab.example.com/api/v4/user status=200
Dec 23 10:14:09 laptop foblet[812]: INFO used address=gitlab login=https://gitlab.example.com method=POST url=https://gitlab.example.com/team/app.git/git-receive-pack status=200
Dec 23 10:15:31 laptop foblet[812]: INFO used program=ssh pid=4130 key=ssh-key for="ssh login" user=root server=SHA256:uNiVztksCsDhcc0u9e8BgrJXVGDgUT2kZZJgnzJ7sgQ
Dec 23 10:16:12 laptop foblet[812]: INFO used program=ssh-keygen pid=4144 key=ssh-key for="git commit or tag"
```

- **A request** shows the entry of the login (`login`), of the front login (`front`), or both, and the
  status the service answered with. `status=failed` means foblet has no answer to pass on: the
  request may still have reached the service. A request that foblet refuses itself is not logged, and
  neither is one that gets no login, such as a download that GitHub redirects `gh` to.
  The line is written when the answer arrives, so a request that is still open when the service stops
  leaves none.
- **A signature** shows the name of the key and what the signed data says it is for: an `ssh login` with
  the user name on the server, and the fingerprint of the server's host key when `ssh` includes it, a
  `git commit or tag`, a `file` signed with `ssh-keygen -Y sign`, or `unknown`.
- **`program` is information, not proof.** It is the name the program gives itself, read when it
  connects, and a program can choose any name. It is empty when the program had already ended, or when
  `/proc` is mounted with `hidepid`.
  `pid` comes from Linux. A git request through a local address shows only the address: Linux tells
  foblet which user made it, not which program.
- **Never logged:** what follows the `?` in an address, headers, bodies, and any username or secret of
  an entry. A path is logged. A run of 20 or more letters and digits in it, with at least one digit,
  is cut to its first 7 characters, since it may be a token. A secret in a path that looks different,
  such as one with a `-` in it, is logged as it is. A value longer than 1,000 characters loses its
  middle part.
- **Who can read it:** root, and members of the groups that may read the system's journal (`adm`,
  `systemd-journal` or `wheel`, depending on the distribution). Your programs can read it if you can,
  but cannot change it. Use `-u foblet`: only the service and systemd can write lines that it shows.
- **How long it is kept** is up to the journal's settings, `/etc/systemd/journald.conf`. By default the
  journal also drops lines of a service that writes more than 10,000 in 30 seconds, and says how
  many. A program that wants to hide a use can send that many requests.

## Removing foblet

```sh
sudo systemctl disable --now foblet.service
sudo rm -rf /etc/systemd/system/foblet.service /etc/systemd/system/user@*.service.d/foblet.conf
sudo rm -rf /etc/ssh/ssh_config.d/50-foblet.conf /usr/local/lib/foblet /usr/local/bin/foblet
sudo rm -rf /etc/foblet /var/lib/foblet
sudo userdel foblet
sudo systemctl daemon-reload
```

Then delete the `[include]` lines for `/etc/foblet/gitconfig` from `/etc/gitconfig`.

## Releases

For the maintainer. The release workflow (`.github/workflows/release.yml`) is started by hand. It
works out the next version from the existing tags, builds foblet for Linux amd64 and arm64 from
`main`, checks that the amd64 build says it is that version, writes the checksums of both to `SHA256SUMS`, signs that file
with the release key into `SHA256SUMS.sig`, and publishes all four files as the GitHub release of
that version. Publishing tags the commit it built with the version.

### Make the release key (once)

The release key is an Ed25519 key pair. Its private half signs releases and exists only as the
secret `RELEASE_SIGNING_KEY` of the GitHub environment `release`, which GitHub never shows again.
Its public half is `internal/cli/release-key.pem`, built into every foblet. No other copy is kept:
if the secret is ever lost, replace the key as below and run the first install steps once more on
each machine.

1. Make the `release` environment, which only runs from `main` can use (replace the owner with
   yours):

   ```sh
   gh api -X PUT repos/thanostourik/foblet/environments/release --input - <<'JSON'
   {"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}
   JSON
   gh api -X POST repos/thanostourik/foblet/environments/release/deployment-branch-policies -f name=main -f type=branch
   ```

   A run started from another branch, with a workflow changed there, cannot get the key. Anyone
   who can start the workflow can release, including an agent that uses your GitHub login.
2. Make the pair in the repo and send the private half straight to GitHub, so it is never written
   to a file or shown:

   ```sh
   key=$(openssl genpkey -algorithm ed25519)
   printf '%s\n' "$key" | openssl pkey -pubout > internal/cli/release-key.pem
   printf '%s\n' "$key" | gh secret set RELEASE_SIGNING_KEY --env release
   unset key
   ```

3. Commit `internal/cli/release-key.pem` through a pull request and merge it.

### Make a release

On GitHub, open **Actions**, click **release** on the left, and click **Run workflow**. Leave the
branch at `main`, pick the bump, tick **Release candidate** if you want one, and click **Run
workflow**. Or, from a terminal:

```sh
gh workflow run release -f bump=minor -f candidate=true
```

The bump counts from the latest release that is not a candidate. With `v0.1.0` as that release:

| Bump  | Release candidate | Version                                               |
|-------|-------------------|-------------------------------------------------------|
| patch | no                | `v0.1.1`                                              |
| minor | no                | `v0.2.0`, also after candidates of it                 |
| minor | yes               | `v0.2.0-rc.1`, then `v0.2.0-rc.2` on the next run     |
| major | no                | `v1.0.0`                                              |

The step **Work out the version** prints the version. When the run ends, the release has four
files: `foblet-linux-amd64`, `foblet-linux-arm64`, `SHA256SUMS` and `SHA256SUMS.sig`, and the
version's tag is on the commit it built. Run `git fetch --tags` to see the tag locally.

A candidate comes before its release: `v0.1.0-rc.2` is older than `v0.1.0`. Every version makes an
ordinary release, so a candidate is what `sudo foblet update` and a first install take while it
is the latest.

### Replace the key

1. Make a new pair with `key=$(openssl genpkey -algorithm ed25519)` and write its public half into
   `internal/cli/release-key.pem` as above, but keep `$key` in that shell and don't send it yet.
   Put the public half in through a pull request.
2. Make a release while `RELEASE_SIGNING_KEY` still holds the old key. Machines check it with the
   key they have and install it, and from then on they check with the new one.
3. Send `$key` into `RELEASE_SIGNING_KEY` as above, `unset key`, and make the next release soon:
   until then, a first install fails its check, because the README takes the new public key from
   `main`. A machine that was not updated while step 2's release was the latest refuses the later
   ones: run the first install steps above on it once more.

The signature protects against a release file that was replaced on GitHub and a download that was
changed on the way. It does not protect against someone who controls the GitHub account and can
start a release. A first install takes the public key from `main`, so it also trusts whoever can
push to `main`; `sudo foblet update` uses the key built into the installed foblet.

## Limits

- **Root can read everything foblet holds.** So can anyone who takes the disk out of a machine
  whose disk is not encrypted, unless the store is sealed: a machine that starts with nobody typing
  has to keep something on its own disk. A sealed store protects a machine that is switched off. It
  does not protect against root on a running, unlocked machine, who can read the service's memory.
- **Anything that makes a user root defeats foblet.** A user in the `docker` group of a normal
  Docker install can become root. Rootless Docker closes that.
- **Use is not limited.** A program of the configured user can use the key and the addresses for
  anything they allow. foblet stops reading, not use. It does log each use: see
  [What was used](#what-was-used).
- **Give each login the narrowest scopes that work.** A login that may create or rotate tokens can be
  used through foblet to make a new one, and the answer holds that new token in a form foblet does
  not know and cannot blank out. A GitLab token with the `api` or `self_rotate` scope can rotate
  itself, for example. For git alone, `read_repository` and `write_repository` are enough. foblet
  refuses only Jira's token creation.
- **Until the source answers after a boot, entries from it are missing.** A request in the
  first 30 seconds waits for it. After that it fails until the source answers, and then works with
  no restart. Entries in the store are there at once. If you need `ssh` to repair the Passbolt or
  Vaultwarden server itself, keep that key in the store.
- **The Passbolt account must not ask for a second login step (MFA).**
- **The Bitwarden account must have a master password.** An account that signs in only through
  single sign-on and unlocks with a trusted device has none, and foblet cannot decrypt its items.
- **Bitwarden's master password is kept in the store,** like Passbolt's key and passphrase. An
  account of foblet's own that can only read one collection limits what it gives away.
- **A login is only blanked out of an answer when it comes back exactly as it was sent,** and only
  if the secret has 8 characters or more. A service that sends it back in another form, for
  example inside a longer encoded text, gives it away.
- **Git LFS does not work through a `git = true` address.** The git server answers an LFS request
  with the login, for the program to use at the server's real address. foblet blanks it out, so
  the download that follows is refused.
- **The git settings are system-wide, so they also reach other Linux users on the machine.** git
  sends their requests for a `git = true` host to the local address, which refuses them. With
  `sign_commits = true` their commits fail, because git tries to sign with a key they cannot use.
  A user's own git config wins over both. On a machine that other people use git on, leave
  `sign_commits` off and add no local address, or have them set their own. The `ssh` setting is for the configured
  user only.
- **Users from a directory service** (LDAP and the like) are found with `id -u`, which must work
  when the service starts.
- **Linux only.** A Windows version is planned. macOS is not.
