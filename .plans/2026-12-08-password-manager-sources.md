# Password managers behind one source interface: Passbolt, Bitwarden and Vaultwarden, and any program

Status: built in three stacked pull requests (#13, #14, #16). Not yet checked against a real Bitwarden cloud account.

## Goal

foblet fetches entries from more than Passbolt. The user and colleagues use Bitwarden's cloud.
The user also wants a self-hosted Vaultwarden to test with (hosted on yeet, set up elsewhere).
Adding the next password manager or secret manager must be one small package, and people must be
able to plug in a password manager that foblet does not include, without changing foblet.

## Terms

- **Source:** a password manager foblet fetches entries from. Exactly one is connected at a time,
  as today.
- **Kind:** which program a source is: `passbolt`, `bitwarden` or `command`. It is the word after
  `foblet connect` and the `type` in the store's `source.json`.
- **Fetcher:** the code of one kind. It does one thing: fetch every item the account can see.
- **Item:** what a fetcher returns: a name, a list of addresses (URIs), and the entry (username,
  secret, note).
- **Refusal:** the password manager answered and said no to the account (deleted, disabled, wrong
  login). foblet then drops what it fetched. Any other failure keeps the last fetch.
- **Command source:** a program installed by root that foblet runs as the foblet user and that
  prints the items as JSON. It is how people plug in a password manager foblet does not include.
- **API key (Bitwarden):** a `client_id` and `client_secret` pair that each Bitwarden account has
  (Settings, Security, Keys, View API key). It logs in without a second login step (2FA) and
  without Bitwarden's check of new devices. The official `bw` CLI uses it for scripts.
- **Master password (Bitwarden):** the password that decrypts the account's items. The server
  never sees it. The API key logs in, the master password decrypts.

## Decisions

From the user, before this plan:

1. Password managers sit behind a common source interface.
2. From day one, people can plug in password managers foblet doesn't include, through a command
   source: a program installed by root, run as the foblet user, that prints entries as JSON, like
   git credential helpers.
3. Passbolt stays supported, with no change in behaviour.
4. Bitwarden cloud and self-hosted Vaultwarden both matter. Vaultwarden speaks the Bitwarden API.

Made in this plan (the user can overturn any of them):

5. **The interface is "fetch everything".** A kind only lists the items it can see. foblet keeps
   doing the rest itself, the same for every kind: fetching at start and every minute, keeping the
   last fetch while the source is away, dropping it on a refusal, waiting at boot for the first
   answer, matching addresses and names, two matches meaning neither, `list` and `status`. This is
   what makes the next kind small, and keeps every kind behaving alike.
6. **Still one source at a time.** `foblet connect <kind>` replaces the connected source, as
   `connect passbolt` does today. Several sources at once (lookup order, disconnect, a source
   name per entry) is a separate step, when someone needs it. The interface does not stand in its
   way: the service would hold a list instead of one.
7. **Bitwarden and Vaultwarden are one kind, `bitwarden`.** Only the address differs.
8. **Bitwarden logs in with the account's API key, and decrypts with its master password.** A
   password login would stop at a 2FA prompt or at Bitwarden cloud's email code for a new device,
   with nobody there to type it. The API key gets neither. The `bw` CLI does the same.
9. **Bitwarden is spoken directly, in Go, with no new dependency.** There is no official Go
   library, and running the `bw` CLI would put Node.js on every machine (decision 8 of the main
   plan). The crypto (PBKDF2 or Argon2id, HKDF, AES-CBC with HMAC, RSA-OAEP) is in Go's standard
   library and `golang.org/x/crypto`, which foblet already uses.
10. **The command source fetches everything too, with one call per fetch,** not one call per
    lookup the way git credential helpers work. So `list`, `status`, the boot wait and "keep the
    last fetch while away" work for it as for the others, and a slow program never slows a request.
    It borrows from git credential helpers what matters: a program root installs, a fixed
    calling convention, the secret on stdin and not as an argument, errors on stderr.
11. **Shared Bitwarden items reach foblet through an organization collection.** The test on
    Vaultwarden 1.37.5 showed it works with a dedicated bot account that can only read the
    collection. This needs nothing in foblet: it reads every item the account can see, personal
    and from organizations. The README recommends the bot account.
12. **Bitwarden Secrets Manager is not built.** Vaultwarden does not have it (its endpoints answer
    404). A Secrets Manager kind is a later package behind the same interface.

## Design

### Packages

```text
internal/entry                Entry, Item, Normalize, IsAddress, Lookup
internal/source               the interface, the kinds, and what every kind shares (cache, refresh, find, list, status)
internal/source/passbolt      Passbolt's fetcher (moved from internal/passbolt)
internal/source/bitwarden     Bitwarden's and Vaultwarden's fetcher
internal/source/command       the command source's fetcher
```

The kind packages import only `entry`. `source` imports the kind packages to know them.

### The interface

```go
package source

type Fetcher interface {
	Fetch(ctx context.Context) (items []entry.Item, unreadable int, err error)
}
```

- `unreadable` counts items the account has but the kind could not read. `status` shows it.
- An error with a `Refused() bool` method that returns true is a refusal. Go's own errors use the
  same style (`Timeout()`, `Temporary()`), and a kind does not have to import `source` for it.
- A fetcher may keep state between calls, such as Passbolt's logged-in client or Bitwarden's
  access token. foblet never calls `Fetch` twice at once.

A kind is registered in one map in `internal/source`:

```go
var kinds = map[string]kind{
	"passbolt":  {name: "Passbolt", open: passbolt.Open},
	"bitwarden": {name: "Bitwarden", open: bitwarden.Open},
	"command":   {name: "the source program", open: command.Open},
}
```

`open` takes the saved `source.json` and returns the fetcher and the address to show in `status`
(the server's URL, or the program's path). `name` goes into messages: `no entry for "x" in the store
or in Bitwarden`, `Bitwarden has 2 items for "x"`, `Bitwarden has not answered yet`.

`source.Open(saved)` reads `type`, finds the kind and returns a `*source.Source`: today's
`passbolt.Source` with the fetch taken out (`Run`, `Refresh`, `Attempted`, `WaitFirstAttempt`,
`Find`, `List`, `Status`). Its timers (`refreshEvery`, `retryEvery`, `firstAnswerWait`) move with
it, and `test-build.sh` shortens them in their new file.

### The store

`source.json` stays one flat JSON object with a `type`. The store hands it over as bytes, and the
kind decodes its own fields. Passbolt's file keeps its exact fields
(`type`, `url`, `key`, `passphrase`), so stores on machines today keep working with no migration.

```json
{"type":"bitwarden","url":"https://vault.bitwarden.com","client_id":"user.…","client_secret":"…","password":"…","device":"<uuid>"}
{"type":"command","program":"/usr/local/lib/foblet/sources/example","secret":"…"}
```

### Commands

- `sudo foblet connect passbolt [--url <address>] [--key-file <file>] [--passphrase-file <file>]`:
  unchanged.
- `sudo foblet connect bitwarden [--url <address>] [--client-id <id>] [--client-secret-file <file>] [--password-file <file>]`
- `sudo foblet connect command --program <path> [--secret-file <file>]`

Every kind's connect does the same after reading its flags: fetch once with what was given, save
nothing when that fails, save `source.json`, print what the fetch found, reload the service. On a
terminal it asks for what was not given, secrets hidden. The client ID is not a secret (it is
`user.` and the account's id), so it may be a flag.

`foblet status` shows the source under its kind:

```text
bitwarden  https://vault.example.com, 4 entries, fetched 12s ago
command    /usr/local/lib/foblet/sources/example, 2 entries, fetched 3s ago
source     not connected
```

`foblet list` names the kind in its first column (`passbolt`, `bitwarden`, `command`). Both stay
exactly as today for Passbolt, except the line with no source connected, which reads
`source     not connected` from pull request 2 on, and the lookup's
`and Passbolt is not connected`, which becomes `and no password manager is connected`.

### Bitwarden and Vaultwarden

**Addresses.** `--url` is the address of the web vault. `https://vault.bitwarden.com` uses
`https://identity.bitwarden.com` and `https://api.bitwarden.com`, and `https://vault.bitwarden.eu`
the same hosts on `.eu`. Any other address is self-hosted (Vaultwarden, or Bitwarden's own
server): `<url>/identity` and `<url>/api`.

**One fetch:**

1. Without an access token, or with one that expires within a minute: log in at
   `POST <identity>/connect/token` with `grant_type=client_credentials`, `scope=api`, the client ID
   and secret, and the device fields: `device` from `source.json` (a UUID made at connect, so each
   machine is one device in the account's device list), the name `foblet`, and type Linux CLI.
2. `GET <api>/sync?excludeDomains=true`. A 401 logs in once more and tries again.
3. Make the master key from the master password, with the KDF and salt of the token answer
   (`UserDecryptionOptions.MasterPasswordUnlock`; older servers: the top-level `Kdf…` fields and
   the profile's email as salt): PBKDF2-SHA256, or Argon2id with its memory and parallelism.
4. Decrypt the account key (`Key`) with the master key, stretched with HKDF into an encryption
   key and a MAC key. Its MAC check failing means the saved master password is wrong.
5. Decrypt the account's RSA private key, then each organization's key (RSA-OAEP) with it.
6. For each item not in the trash: take the organization's key or the account key, then the
   item's own key when it has one (Bitwarden's per-item keys), and decrypt the fields.
7. Make the entries:

| Bitwarden item | name | URIs | username | secret | note |
| --- | --- | --- | --- | --- | --- |
| Login | name | the login's URIs | username | password | notes |
| Secure note | name | none | none | none | notes |
| SSH key | name | none | none | none (Bitwarden's SSH keys have no passphrase) | the private key |

Cards and identities are not credentials foblet uses, and are skipped without being counted. An item
whose fields cannot be decrypted is left out and counted as unreadable.

**Encryption types read:** type 0 (AES-CBC, an old account key without MAC), type 2 (AES-CBC with
HMAC-SHA256, everything else), and types 3 and 4 (RSA-OAEP with SHA-256 and SHA-1, organization
keys). Any other type is a named error (`Bitwarden encryption type 7 is not supported`), so a later
Bitwarden change shows itself in `status`.

**What is a refusal:** the token endpoint answering 400 or 401 (wrong or revoked API key, deleted or
disabled account), or a sync answering 401 or 403 right after a new login. Not a refusal: no
answer, a 5xx, a master password that does not decrypt (it was changed in Bitwarden: the last fetch
stays, and `status` says the saved master password is wrong).

The Vaultwarden test showed the rest needs nothing special: an item the bot account cannot edit is
fine (foblet only reads), a new item shows after the next sync, and a bot removed from the
organization syncs 0 of its items.

### The command source

- `sudo foblet connect command --program <path> [--secret-file <file>]`. The secret is optional,
  saved in the store, and given to the program on stdin at each run. A program that needs several
  settings reads them as one text, such as JSON.
- **Who can change the program decides what foblet holds,** since it runs as the foblet user, which
  can read the store. So foblet runs it only when the program and every folder above it are owned
  by root and writable by nobody else, and checks that before every run, not only at connect.
  The README suggests `/usr/local/lib/foblet/sources/`.
- **Calling convention:** foblet runs `<program> list` as the foblet user, in `/`, with only `PATH`
  in its environment, the secret on stdin, and at most 30 seconds.
- **What it prints on stdout:**

  ```json
  {"items": [{"name": "ssh-key", "uris": [], "username": "", "secret": "", "note": "-----BEGIN…"},
             {"name": "GitLab", "uris": ["https://gitlab.example.com"], "username": "me", "secret": "glpat-…"}]}
  ```

  Every field but `items` may be left out. A field foblet does not know makes the whole fetch fail,
  so a misspelt `password` is not silently an empty secret. An item with neither a name nor a URI
  is left out and counted as unreadable. At most 16 MB.
- **Exit status:** 0 is a fetch. 77 (`EX_NOPERM` in `sysexits.h`) is a refusal: foblet drops what
  it fetched. Anything else, or a timeout, is a failure: foblet keeps the last fetch, and `status`
  shows the last line the program wrote on stderr. Each stderr line goes to foblet's journal.

### Verification

With verify-foblet, in containers of the run's own (isolation level full, so runs of other threads
do not clash):

- **Pull request 1** changes no behaviour: `verify up`, then `verify affected`, then the Passbolt
  features it names by hand (`entries-connect`, `entries-passbolt-lookup`, `entries-passbolt-sync`,
  `entries-passbolt-fields`, `service-status`). Recipes only get their file references updated.
- **Pull request 2** adds Vaultwarden 1.37.5 to the run at `https://vault.example.com`, with the
  run's certificate, as the fake for both Bitwarden cloud and Vaultwarden. A small Go tool in the
  skill (`tools/vwadmin`) makes accounts, an organization with a collection, a read-only member,
  items of each type, per-item keys, API keys, and changes, trash and deletions, encrypting on its
  own the way the Bitwarden clients do. During development, the official `bw` CLI reads what
  `vwadmin` made and `foblet` reads an item `bw` made, so the two are checked against the official
  client and not only against each other. New features: `entries-bitwarden-connect`,
  `entries-bitwarden-fields`, `entries-bitwarden-sync`.
- **Pull request 3**: features `entries-command-connect` and `entries-command-sync`, with shell
  scripts installed in the box as the program.
- **Bitwarden cloud** needs the user's account (a bot account's API key and master password). It is
  asked for once the rest is done, and not guessed.

## Steps

1. **`feature/source-interface`:** the interface, `internal/source`, Passbolt moved to
   `internal/source/passbolt` behind it, the store's source as bytes, `connect` dispatching per kind,
   the status field renamed. No change in behaviour, no README change. This plan is in it.
2. **`feature/bitwarden-source`:** the `bitwarden` kind, `connect bitwarden`, the status and lookup
   wording for any source, README (the sources, `connect bitwarden`, how entries map to Bitwarden
   items, the bot account), Vaultwarden in the verify run.
3. **`feature/command-source`:** the `command` kind, `connect command`, README (the calling
   convention, with an example program).

## Done when

1. Every Passbolt feature passes on pull request 1, with its recipes unchanged except for file
   names.
2. On the run's Vaultwarden, a bot account's API key and master password connect foblet, and its
   personal items and the items of a collection it can only read are used as logins, front logins
   and an SSH key. A change is used after the next fetch, an item in the trash is dropped, and
   removing the bot from the organization drops the organization's items.
3. A deleted Bitwarden account drops its items, and an unreachable server keeps them.
4. A root-owned program connected with `connect command` gives entries, with its secret on stdin;
   a program that others can write to is refused, at connect and at each fetch; exit 77 drops the
   entries and any other failure keeps them.
5. Bitwarden cloud is checked with the user's account once they give it.

## Limits

- **The Bitwarden account must have a master password.** Accounts that sign in only with SSO and
  unlock with a trusted device have none, and foblet cannot decrypt their items.
- **Bitwarden's master password sits in foblet's store,** like Passbolt's key and passphrase. A bot
  account that can only read one collection limits what a stolen disk gives away.
- **Bitwarden cloud is not checked until the user's account is used.** Vaultwarden is the fake.
- **A future Bitwarden encryption type stops the fetch** with a named error, until foblet learns it.
- **A command source's program is fully trusted.** It runs as the foblet user, which can read the
  store.
