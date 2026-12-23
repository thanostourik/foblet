# The config file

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

## What apply changes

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

## Using SSH and Git

- **`ssh`, `git push`, `scp`:** nothing to do. They sign through foblet with no passphrase.
- **Signed commits:** `git commit -S`, or every commit with `sign_commits = true`. To have GitHub
  or GitLab show them as verified, add `/etc/foblet/signing-key.pub` to your account as a signing
  key. If your own git config already sets `user.signingkey` to another key, yours wins: remove it
  to sign through foblet.
- **git over HTTPS:** nothing to do. Repos keep their remote URLs. Remove the old token from
  `~/.git-credentials`.

- **Another program that wants an SSH agent:** start it with
  `SSH_AUTH_SOCK=/run/foblet/ssh.sock`.
