# foblet: password after boot

Status: built in pull request 20 and proven by the verify-foblet recipe `entries-seal`.

## Goal

Decision 14 of `2026-12-06-foblet.md`: a second mode, where the store is sealed by a password typed
once after each boot. A machine that is stolen while switched off, or whose disk is taken out, gives
away no credential.

- Opt-in per machine. The current mode (works after a reboot with nobody typing) stays the default
  and is unchanged.
- One pull request.

## Done when

1. `sudo foblet seal` turns a machine's store into a sealed one: no entry file and no source file
   on disk holds a secret in plain text any more.
2. After the service starts (a boot, a restart, an update), it is locked: lookups fail with a
   message that says to run `sudo foblet unlock`, and `foblet status` reports it as a problem.
3. `sudo foblet unlock` with the right password makes everything work until the service stops,
   including the connected source. A wrong password is refused and changes nothing.
4. `sudo foblet set`, `rm` and `connect` keep working while the service is locked, and what they
   save is sealed.
5. `sudo foblet unseal` turns the store back into the default mode, and a store that was never
   sealed behaves exactly as before.

## Design

### Keys

- The store gets one X25519 key pair. The public key is in `format.json`, in plain text. The
  private key is in `format.json` too, encrypted with AES-256-GCM under a key made from the
  password with Argon2id (64 MiB, 3 passes, 4 lanes, a random salt). The Argon2id settings are
  saved with it, so a later version can change them.
- Each entry file and the source file is encrypted to the public key with HPKE (RFC 9180, Go's
  `crypto/hpke`: X25519, HKDF-SHA256, AES-256-GCM), with the file's name as HPKE's `info`, so a
  sealed file cannot be moved to another name. A sealed file is `{"sealed":"<base64>"}`.
- So root can write sealed files (`set`, `connect`) with no password, and only the service, once
  unlocked, can read them.

`format.json` of a sealed store:

```json
{"version":1,"sealing":"password","password":{"public_key":"…","private_key":"…","salt":"…","time":3,"memory":65536,"threads":4}}
```

`version` stays 1: the format was made with a `sealing` field for this, and a foblet that does not
know `password` already refuses the store.

### The service

- It reads `format.json` at every store read, as it reads entries today, so `seal` and `unseal`
  take effect without a restart.
- Locked: the store is sealed and the service holds no private key for its public key. Every
  store read fails with "the store is sealed and foblet is locked: run "sudo foblet unlock"". The
  source cannot start, because its settings are sealed. The service still starts and serves its
  sockets.
- `POST /unlock` on the control socket, root only, with the password. The service derives the
  key, opens the private key, keeps it in memory, and reloads, which starts the source.
- The key is lost when the service stops. `sudo foblet update` and `sudo foblet install` restart
  the service, so the machine is locked again after them.
- `foblet status` shows `store N entries, sealed` when unlocked, and the store and the source as
  problems when locked.

### Commands

- `sudo foblet seal [--password-file <file>]`: asks for a new password twice on a terminal. Makes
  the key pair, writes `format.json`, then seals every entry file and the source file, then asks the
  service to reload. The service is then locked: `seal` says to run `sudo foblet unlock`.
- `sudo foblet unlock [--password-file <file>]`: sends the password to the service.
- `sudo foblet unseal [--password-file <file>]`: checks the password, writes every file in plain
  text, then writes `format.json` without the key, then asks the service to reload.

`seal` writes `format.json` first and `unseal` writes it last, and a sealed store reads both
sealed and plain files. So a `seal` or `unseal` that stops half way leaves a store that works, and
running the command again finishes it. The command says so when it fails, and `foblet status`
reports plain files in a sealed store as a problem. `seal` of a sealed store asks for its password,
seals any plain file left and removes temporary files an interrupted write left. To change the
password: `unseal`, then `seal`.

### Safety of the files

- `set`, `rm`, `connect`, `seal` and `unseal` take a lock on the store folder (`flock`), so two
  commands never rewrite it at once.
- Every write is synced before and after its rename: `format.json` holds the only copy of the key.
- The unit has `MemorySwapMax=0`, so the unlocked key never goes to swap. Hibernation still writes
  memory to disk, and old plain files may stay in the disk's free space after `seal`: the README
  says both.

### Choices

- Unlocking is for root only, like every command that changes what foblet holds. An agent runs as
  the dev user and cannot try passwords.
- `seal` does not unlock the service itself: that would hold two Argon2id derivations of 64 MiB at
  once, in the command and in the service.
- `connect bitwarden` reuses the saved device id only when it can read the source file. With a
  sealed store it can't, so it makes a new one, as on a first connect.
- No `lock` command: stopping the service does it (`sudo systemctl restart foblet`).

## Steps

1. Store: format with `password`, sealing and opening files, `Unlock`, `Seal`, `Unseal`.
2. Service: locked state, `POST /unlock`, status fields.
3. CLI: `seal`, `unlock`, `unseal`, status lines, usage.
4. README: commands, status, Limits. Main plan: decision 14 and After this version.
5. verify-foblet: a recipe `entries-seal` for the whole flow, including a service restart.
