# foblet

Lets programs on a Linux machine use credentials without being able to read them.

On a machine where coding agents work, `ssh`, `git` and web services such as an issue tracker need credentials. An
agent that runs as you can read anything you can read: your SSH key, a token in
`~/.git-credentials`, a password in an environment variable. foblet moves the credentials to a
separate system user. Your programs ask foblet to sign or to forward a request, and never get the
credential itself. It starts at boot, so everything works after a reboot with nobody typing.

## How it works

- **The foblet user.** `foblet install` creates a system user named `foblet`. Nobody logs in as
  it. Linux does not let other users open its files or look into its running programs.
- **The service.** One background program, `foblet.service`, runs as the foblet user from boot and
  holds the credentials in memory.
- **Entries.** An entry is one credential. It has an address (`https://tracker.example.com`) or a
  name (`ssh-key`), and holds an optional username, a secret, and an optional note.
- **The store.** foblet's own folder of entries, `/var/lib/foblet/`. Only the foblet user and root
  can open it.
- **A source.** A password manager that foblet fetches entries from. Passbolt is the only one in
  this version.
- **The lookup.** Whatever needs a credential asks for the entry by its address or name. foblet
  looks in the store first, then in Passbolt, and uses the first match.
- **The signer.** An SSH agent at `/run/foblet/ssh.sock`. It lists its keys and signs with them.
  It never hands a key out, and it refuses to add or remove keys.
- **Local addresses.** An address on the machine, such as `http://127.0.0.1:7411`, that stands for
  one outside service. A request sent to it is forwarded to the real service with the login added.
- **One user.** Only the user named in the config file may use the signer and the local addresses.
  Any other Linux user on the machine is refused. A page in that user's browser is refused too: a local
  address is for programs.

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

To build it yourself instead, use Go 1.26.10 or newer (an older Go, from 1.21 on, downloads the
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

1. Give foblet its credentials: `sudo foblet connect passbolt`, or `sudo foblet set` for each entry.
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

[address.tracker]
upstream = "https://tracker.example.com"
port = 7411
login = "session"
session_login = "/api/login"
session_ended = "X-User: anonymous"
gate = "basic"

[address.gitlab]
upstream = "https://gitlab.example.com"
port = 7412
login = "basic"
git = true
```

- `user`: the Linux user who may use the signer and the local addresses.
- `[ssh] keys`: the names of the entries that hold SSH keys. Leave the list empty to not use the
  signer.
- `[ssh] sign_commits`: `true` makes git sign every commit of every repo on the machine. Without
  it, git is still set up to sign with the first key when asked (`git commit -S`).
- `[address.<name>]`: one local address. The name is yours to choose.
  - `upstream`: the real service, `https://host` or `https://host/path`.
  - `port`: the port of the local address. It listens on `127.0.0.1` and `[::1]` only. Write it
    on its own line as `port = <number>`: other tools read these lines.
  - `login`: how the login is added.
    - `basic`: the entry's username and secret, as an HTTP Basic login.
    - `bearer`: the entry's secret, as a Bearer token.
    - `session`: for a service that gives a session cookie after a login. foblet sends the
      entry's username and secret to the path in `session_login`, as a `POST` with the JSON
      `{"username": "...", "password": "..."}`. It keeps the cookies of the answer, sends them
      with every request, and logs in again when the session ends. A login that the service
      rejects (401) is not sent again until its entry changes, or an hour has passed, so that a
      wrong password does not lock the account. A program's own `POST`, `PUT` or `DELETE` to
      that path is refused, because the address keeps its own session.
  - `session_login`: with `login = "session"`, the path of the service's login, below `upstream`.
  - `session_ended`: optional, with `login = "session"`. foblet takes a 401 answer as an ended
    session. Some services answer an ended session with no error, as they would answer a
    visitor, and name the visitor in a header. Write that header and its value here, as
    `"Header-Name: value"`, and foblet logs in again when an answer has it.
  - `gate`: optional, and only `"basic"`, with `login = "session"`. Use it when a login in front
    of the service, such as a company's sign-in proxy, takes the request's Basic login header
    for a username and password of its own. foblet sends that login with every request.
  - `git`: optional. `true` makes git send every request for `upstream` to the local address.

**Which entry an address uses.** The login's entry is the one whose address is `upstream`. The gate
login's entry is the one whose address is `upstream` plus `/auth-gate`. For the example above:
`https://tracker.example.com`, `https://tracker.example.com/auth-gate` and
`https://gitlab.example.com`.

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

Removes an entry from the store. If Passbolt has an entry for the same address or name, that one
is used from then on.

### `sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>]`

Connects foblet to one Passbolt account: the server's address, the account's private key (the
recovery kit file that Passbolt gave you at setup), and the passphrase of that key. foblet logs in
once to check them. If the login fails, nothing is saved. On a terminal it asks for what you did
not give.

```sh
sudo foblet connect passbolt --url https://passbolt.example.com --key-file /root/passbolt-key.asc --passphrase-file /root/passbolt-pass.txt
```

The key and passphrase are saved in the store, so the service can log in after a reboot. Run the
command again to connect to another account or server.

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
  `sign_commits` is on), and sends requests for each `git = true` address to its local address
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

### `foblet list`

Prints the address or name of every entry, and where it is. Never a username, a secret or a note.

```text
store     https://gitlab.example.com
passbolt  Tracker  https://tracker.example.com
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

addresses
  gitlab       http://127.0.0.1:7412 -> https://gitlab.example.com (basic, used by git)
               login entry https://gitlab.example.com: loaded from store
  tracker      http://127.0.0.1:7411 -> https://tracker.example.com (session behind a basic login)
               login entry https://tracker.example.com: loaded from passbolt
               gate entry https://tracker.example.com/auth-gate: loaded from passbolt
               session: logged in
```

`list` and `status` work for the configured user and for root.

### `sudo foblet update`

Asks GitHub for the latest release. When it is newer than the installed foblet, it downloads
`SHA256SUMS`, `SHA256SUMS.sig` and the program for this machine, and checks, in this order:

1. the signature of `SHA256SUMS`, with the public key built into the installed foblet;
2. the program's checksum in `SHA256SUMS`;
3. that the program runs here and says it is the version of the release.

Then it runs the new program's `install`, which puts it in place and restarts the service, and
prints `foblet updated from v0.1.0 to v0.2.0`. If any check fails, it says which one and changes
nothing: the installed foblet keeps running. When foblet is already the latest, it prints nothing
and changes nothing. A release older than the installed foblet is never installed.

Nothing updates foblet by itself. Run this by hand when you want a new version.

### `foblet version`

Prints the version of this foblet, such as `v0.1.0`, or `dev` for a build of your own.

## How entries map to Passbolt items

foblet reads every item the connected account can see, of Passbolt's older and newer item types.

| foblet asks for | Passbolt item that matches |
| --- | --- |
| an address, such as `https://tracker.example.com` | the item that has this address as its URI. Upper and lower case and a slash at the end do not matter. |
| a name, such as `ssh-key` | the item with this name. Upper and lower case do not matter. |

| part of the entry | where it is in the item |
| --- | --- |
| username | Username |
| secret | Password |
| note | Description (the encrypted one) |

So in Passbolt:

- **A login** is an item whose URI is the service's address, with its username and password.
- **A gate login** is an item whose URI is the service's address plus `/auth-gate`, with the
  username and password that the login in front of the service takes.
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

## Using it

- **`ssh`, `git push`, `scp`:** nothing to do. They sign through foblet with no passphrase.
- **Signed commits:** `git commit -S`, or every commit with `sign_commits = true`. To have GitHub
  or GitLab show them as verified, add `/etc/foblet/signing-key.pub` to your account as a signing
  key. If your own git config already sets `user.signingkey` to another key, yours wins: remove it
  to sign through foblet.
- **git over HTTPS:** nothing to do. Repos keep their remote URLs. Remove the old token from
  `~/.git-credentials`.
- **A service behind a local address:** give the program the local address instead of the real
  one, for example `http://127.0.0.1:7411`. foblet drops any login header and cookie the
  program sends and adds the real login. It does not forward `TRACE` and `CONNECT` requests, or
  a path with `..` in it. If the service sends the login back in an answer, foblet replaces it
  with `x` characters. A program that insists on a username and a token can be
  given any words.
- **Links in answers:** a service writes links to itself into its JSON answers, such as where to
  download an attachment. A JSON value that starts with the service's address gets the local
  address in its place, so a program that follows the link stays logged in. In the JSON a program
  sends, foblet puts the service's address back wherever a link with the local address stands, so
  a link that is saved again is saved right. In an answer, text that mentions the address further in is not
  changed, and neither is an answer that the service marks as a download (`Content-Disposition`).
- **A program that must see the service's real host name:** some programs decide by the host name
  what they talk to, such as the hosted or the self-hosted kind of a product.
  Give such a program the real address with `http` in place of `https`, and the local address as
  its HTTP proxy: `http://tracker.example.com` with the proxy `http://127.0.0.1:7411`. As a proxy, a local address forwards only its own
  upstream and refuses every other host. Set it for that one program only, never as the proxy of
  the whole session (`http_proxy`, `HTTP_PROXY`) or of a browser: a page in a browser that uses it
  as its proxy could send requests with the login. If the program ignored the proxy setting, its requests would leave
  for the service's port 80 with no login. To check, stop foblet and see that the program fails.
- **Another program that wants an SSH agent:** start it with
  `SSH_AUTH_SOCK=/run/foblet/ssh.sock`.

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

For the maintainer. A tag such as `v0.1.0` starts the release workflow
(`.github/workflows/release.yml`). It builds foblet for Linux amd64 and arm64, checks that the
amd64 build says it is the tag's version, writes the checksums of both to `SHA256SUMS`, signs that file with the release key into `SHA256SUMS.sig`, and
publishes all four files as the GitHub release of that tag.

### Make the release key (once)

The release key is an Ed25519 key pair. Its private half signs releases and is only in GitHub and in
Passbolt. Its public half is `internal/cli/release-key.pem`, built into every foblet. Make it on
your own computer, not on a machine where agents work:

1. Make the pair in an empty folder:

   ```sh
   mkdir ~/foblet-key && cd ~/foblet-key
   umask 077
   openssl genpkey -algorithm ed25519 -out foblet-release-signing-key.pem
   openssl pkey -in foblet-release-signing-key.pem -pubout -out release-key.pem
   cat foblet-release-signing-key.pem
   ```

   The last command shows the private key: three lines, from `-----BEGIN PRIVATE KEY-----` to
   `-----END PRIVATE KEY-----`. You copy it twice below.
2. Back it up in Passbolt, signed in to a Passbolt account that no foblet connects to, such as
   the admin account: foblet fetches every item its account can see, so an item there would sit
   in the memory of `foblet.service` on every machine connected to that account, where root can
   read it (on the desktop, the `docker` group too). Do not share the item with the account foblet
   uses. **Create**, **New password**. Name: `foblet release signing key`. Leave URI, username and
   password empty. Paste the three lines into the description (the encrypted one, called note in
   newer Passbolt). Save.
3. Make the `release` environment on GitHub: open
   `https://github.com/thanostourik/foblet/settings/environments`, click **New environment**, name
   it `release`, click **Configure environment**. On that page:
   - **Required reviewers:** tick it, type `thanostourik`, pick it, leave **Prevent self-review**
     unticked, click **Save protection rules**. Every release then waits for an approval from your
     account. An agent that uses your GitHub login could approve too, but no workflow can get the
     key without that approval.
   - **Deployment branches and tags:** pick **Selected branches and tags**, click **Add deployment
     branch or tag rule**, pick **Ref type: Tag**, type `v*`, click **Add rule**. Only a version
     tag can use the key.
   - **Environment secrets:** click **Add environment secret**. Name: `RELEASE_SIGNING_KEY`. Value:
     paste the three lines. Click **Add secret**.
4. Put the public half into foblet: copy `release-key.pem` over `internal/cli/release-key.pem` in a
   branch, commit, open a pull request and merge it. An agent may do this step for you: the public
   half is not a secret. Give it the content of `release-key.pem`, never the other file.
5. Delete the private key from your computer once Passbolt and GitHub have it:
   `shred -u ~/foblet-key/foblet-release-signing-key.pem`.

### Make a release

```sh
git checkout main && git pull
git tag v0.1.0
git push origin v0.1.0
```

Then open the run under **Actions**, click **Review deployments**, tick `release` and click
**Approve and deploy**. When it ends, the release has four files: `foblet-linux-amd64`,
`foblet-linux-arm64`, `SHA256SUMS` and `SHA256SUMS.sig`.

A version is `vX.Y.Z`, or `vX.Y.Z-rc.N` for a release candidate, with numbers written without
leading zeros. The workflow refuses any other tag. A candidate comes before its release: `v0.1.0-rc.2` is older than `v0.1.0`. Every tag makes
an ordinary release, so a candidate is what `sudo foblet update` and a first install take while it
is the latest.

### Replace the key

1. Make a new pair as above, and put its public half into `internal/cli/release-key.pem` through a
   pull request.
2. Tag a release while `RELEASE_SIGNING_KEY` still holds the old key. Machines check it with the
   key they have and install it, and from then on they check with the new one.
3. Put the new private key into `RELEASE_SIGNING_KEY` and Passbolt, and tag the next release soon:
   until then, a first install fails its check, because the README takes the new public key from
   `main`. A machine that was not updated while step 2's release was the latest refuses the later
   ones: run the first install steps above on it once more.

The signature protects against a release file that was replaced on GitHub and a download that was
changed on the way. It does not protect against someone who controls the GitHub account and can
approve a release. A first install takes the public key from `main`, so it also trusts whoever can
push to `main`; `sudo foblet update` uses the key built into the installed foblet.

## Limits

- **Root can read everything foblet holds.** So can anyone who takes the disk out of a machine
  whose disk is not encrypted. The store is not encrypted: a machine that starts with nobody typing
  has to keep something on its own disk. A second mode, where the store is sealed with a password
  typed once after each boot, is planned. The store's `format.json` is there so that it can be
  added without breaking stores that exist.
- **Anything that makes a user root defeats foblet.** A user in the `docker` group of a normal
  Docker install can become root. Rootless Docker closes that.
- **Use is not limited.** A program of the configured user can use the key and the addresses for
  anything they allow. foblet stops reading, not use. That includes misuse: a program that tries
  can still find a way to end the shared session of a `session` login.
- **Until Passbolt answers after a boot, entries from Passbolt are missing.** A request in the
  first 30 seconds waits for it. After that it fails until Passbolt answers, and then works with
  no restart. Entries in the store are there at once. If you need `ssh` to repair the Passbolt
  server itself, keep that key in the store.
- **The Passbolt account must not ask for a second login step (MFA).**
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
  `sign_commits` and `git` off, or have them set their own. The `ssh` setting is for the configured
  user only.
- **Users from a directory service** (LDAP and the like) are found with `id -u`, which must work
  when the service starts.
- **Linux only.** A Windows version is planned. macOS is not.
