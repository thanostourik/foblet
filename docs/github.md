# The GitHub CLI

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
