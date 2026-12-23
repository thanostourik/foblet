# foblet

foblet lets Linux programs use SSH keys and access tokens without reading them.
A separate system user holds the credentials. The foblet service signs SSH
requests or adds a login before forwarding a request over HTTPS.

For example, a coding agent can clone a private repository without a token in
its environment or `~/.git-credentials`. **The agent can still push if the token
allows it.** Give it a read-only token if it only needs to clone and fetch.

## Install

On Linux with systemd (amd64 or arm64), [install a signed release](docs/install.md)
or build from source with Git and Go 1.26.12 or newer:

```sh
git clone https://github.com/thanostourik/foblet.git
cd foblet
go build -o foblet .
sudo ./foblet install
```

Run this from the account that will use the credentials. The installer selects
the user who ran `sudo`, creates `/etc/foblet/foblet.toml`, and starts the service
now and at boot.

## Use Git over HTTPS

This example uses a GitLab server that accepts a username and token over HTTP
Basic authentication. Replace `gitlab.example.com` throughout with your host.

### 1. Save a token

```sh
sudo foblet set https://gitlab.example.com
```

Enter your GitLab username and paste the token at the **Secret** prompt.
Remove any old copy from your shell or Git credential helper.

### 2. Route Git through foblet

This changes Git settings system-wide. On a shared machine, [check the limits](docs/security.md#limits)
first, since other users can’t use your local address.

Run `sudoedit /etc/foblet/foblet.toml` and append this block.
Choose another local port if 7412 is in use.

```toml
[address.gitlab]
upstream = "https://gitlab.example.com"
port = 7412
login = "basic"
git = true
```

```sh
sudo foblet apply
foblet status
```

Look for `loaded from store` under `addresses`.

### 3. Clone a private repository

Use your repository's usual HTTPS URL:

```sh
git clone https://gitlab.example.com/team/project.git
```

Git sends the request to foblet on localhost. foblet adds the token and sends
the request to GitLab. Existing repositories keep their remote URLs.

## Security limits

- Any process running as the configured user can use the credentials through
  foblet. Limit each key or token to the permissions you need.
- Root can read the credentials while the service is unlocked.
- The local store is unencrypted by default. [Seal it](docs/commands.md#store-encryption)
  to protect it at rest. You'll need to unlock it after each restart.

## Guides

- [Install, update, or remove foblet](docs/install.md)
- [Configure SSH, commit signing, and Git](docs/configuration.md)
- [Connect Passbolt, Bitwarden, Vaultwarden, or a custom source](docs/sources.md)
- [Use the GitHub CLI](docs/github.md) or [work with Jira](docs/commands.md#jira)
- [Look up a command](docs/commands.md)
- [Understand the security limits and audit credential use](docs/security.md)
- [Publish a release](docs/releases.md)
