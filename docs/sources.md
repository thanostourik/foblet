# Password managers

Use [foblet connect](commands.md#password-managers) to connect one source. Local entries take priority over matching items from that source.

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

## Custom sources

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
