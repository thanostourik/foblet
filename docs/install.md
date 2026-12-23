# Install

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
git clone https://github.com/thanostourik/foblet.git
cd foblet
go build -o foblet .
sudo ./foblet install --user thanos
```

A build of your own says `dev` as its version, and `sudo foblet update` replaces it with the latest
release.

`install` and `apply` are silent on success. Reinstalling preserves the existing config file.

Continue with the [Git quick start](../README.md#use-git-over-https) or [configure SSH](configuration.md).

## Update

Run `sudo foblet update`. It asks GitHub for the latest release. When it is newer than the installed foblet, it downloads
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

## Removing foblet

Back up any credentials you need first. These commands delete the local store.

```sh
sudo systemctl disable --now foblet.service
sudo rm -rf /etc/systemd/system/foblet.service /etc/systemd/system/user@*.service.d/foblet.conf
sudo rm -rf /etc/ssh/ssh_config.d/50-foblet.conf /usr/local/lib/foblet /usr/local/bin/foblet
sudo rm -rf /etc/foblet /var/lib/foblet
sudo userdel foblet
sudo systemctl daemon-reload
```

Then delete the `[include]` lines for `/etc/foblet/gitconfig` from `/etc/gitconfig`.
