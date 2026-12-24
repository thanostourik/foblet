# How it works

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

## Service socket

A module sends plain HTTP over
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

## What was used

The service writes one line to the systemd journal each time a login or a key is used:

```sh
journalctl -u foblet | grep 'INFO used'
```

```text
Dec 23 10:14:02 laptop foblet[812]: INFO used program=curl pid=4121 login=https://gitlab.example.com method=GET url=https://gitlab.example.com/api/v4/user status=200
Dec 23 10:14:09 laptop foblet[812]: INFO used address=gitlab login=https://gitlab.example.com method=POST url=https://gitlab.example.com/team/app.git/git-receive-pack status=200
Dec 23 10:14:40 laptop foblet[812]: INFO used program=curl pid=4127 login=https://gitlab.example.com method=GET url=https://gitlab.example.com/api/v4/user status=failed error="could not reach gitlab.example.com: dial tcp: lookup gitlab.example.com: no such host"
Dec 23 10:15:31 laptop foblet[812]: INFO used program=ssh pid=4130 key=ssh-key for="ssh login" user=root server=SHA256:uNiVztksCsDhcc0u9e8BgrJXVGDgUT2kZZJgnzJ7sgQ
Dec 23 10:16:12 laptop foblet[812]: INFO used program=ssh-keygen pid=4144 key=ssh-key for="git commit or tag"
```

- **A request** shows the entry of the login (`login`), of the front login (`front`), or both, and the
  status the service answered with. `status=failed` means foblet has no answer to pass on, and `error`
  says why, such as a name that could not be looked up: the request may still have reached the
  service. A request that foblet refuses itself is not logged, and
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
  an entry. The one exception is `error`, which can quote a line of an answer that is not valid HTTP.
  A path is logged. A run of 20 or more letters and digits in a path or an `error`, with at least one digit,
  is cut to its first 7 characters, since it may be a token. A secret in a path that looks different,
  such as one with a `-` in it, is logged as it is. A value longer than 1,000 characters loses its
  middle part.
- **Who can read it:** root, and members of the groups that may read the system's journal (`adm`,
  `systemd-journal` or `wheel`, depending on the distribution). Your programs can read it if you can,
  but cannot change it. Use `-u foblet`: only the service and systemd can write lines that it shows.
- **How long it is kept** is up to the journal's settings, `/etc/systemd/journald.conf`. By default the
  journal also drops lines of a service that writes more than 10,000 in 30 seconds, and says how
  many. A program that wants to hide a use can send that many requests.
