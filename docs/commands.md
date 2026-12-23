# Commands

A secret is typed at a prompt, or read from a file. It is never given as an argument, because
every user on the machine can see the arguments of running programs. With a file option, nothing
is asked, so the commands also work with no terminal. A file named `-` is read from standard input.

## Installation and local credentials

### `sudo foblet install [--user <name>]`

Sets up the program, the foblet user, the store, the config file and the service. See [installation](install.md).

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

## Password managers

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
entries. See the [custom source protocol](sources.md#custom-sources).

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

## Store encryption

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

## Configuration and modules

### `sudo foblet apply`

[Apply the configuration](configuration.md#what-apply-changes) and reload the service.

### `sudo foblet module add <file>`

Installs a custom module file into `/etc/foblet/modules/` and tells the running service to read it.
The file is named `<name>.toml`, and its name is the module's name, which can't be the name of an
official module. Today a module file describes one
thing, a front login: a login that foblet adds to every request for some hosts. It is for a sign-in
in front of some services, such as a company's sign-in proxy, that takes a username and password of
its own, or for a service whose program cannot name a login itself, such as
[the GitHub CLI](github.md).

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

## Jira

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

## Status and maintenance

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

[Install the latest signed release](install.md#update).

### `foblet version`

Prints the version of this foblet, such as `v0.1.0`, or `dev` for a build of your own.
