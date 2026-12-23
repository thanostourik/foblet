# Releases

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
   until then, a first install fails its check, because the [installation guide](install.md) takes the new public key from
   `main`. A machine that was not updated while step 2's release was the latest refuses the later
   ones: run the [first install steps](install.md) on it once more.

The signature protects against a release file that was replaced on GitHub and a download that was
changed on the way. It does not protect against someone who controls the GitHub account and can
start a release. A first install takes the public key from `main`, so it also trusts whoever can
push to `main`; `sudo foblet update` uses the key built into the installed foblet.
