# List the SSH keys foblet's signer holds, from entries in the store and in Passbolt, and see what is wrong with the ones it cannot load.
# touches: internal/signer/signer.go
# covers: ssh-agent List
# slow: the Passbolt step restarts foblet while Passbolt is unreachable, and a lookup then waits for Passbolt's first answer
# expects: foblet looks in the store first, then in Passbolt, and the signer lists the keys that entries hold (README.md: ## How it works) -> List keys, List Passbolt key
# expects: an entry holds the private key as its note and the key's passphrase as its secret (README.md:   **Entries.** An entry is one credential. It has an address (`https://tracker.example.com`) or a name (`ssh-key`), and holds an optional username, a secret, and an optional note.) -> Save entries, List keys
# expects: a custom module is a file installed with foblet module add, and foblet status shows it next to the keys (README.md:   **Modules.** What foblet knows about one kind of service. An official module is built into foblet, for a product many companies use: `jira` is the first. A custom module is a file for something specific to one company, such as the sign-in in front of its services (a front login). It is installed with `sudo foblet module add`.) -> Add custom module
# expects: until Passbolt answers after a boot, the keys from Passbolt are missing while the keys in the store are there (README.md:   **Until the source answers after a boot, entries from it are missing.** A request in the first 30 seconds waits for it. After that it fails until the source answers, and then works with no restart. Entries in the store are there at once. If you need `ssh` to repair the Passbolt or Vaultwarden server itself, keep that key in the store.) -> Boot without Passbolt
# expects: after Passbolt answers again, the missing key is listed with no restart (README.md:   **Until the source answers after a boot, entries from it are missing.** A request in the first 30 seconds waits for it. After that it fails until the source answers, and then works with no restart. Entries in the store are there at once. If you need `ssh` to repair the Passbolt or Vaultwarden server itself, keep that key in the store.) -> Passbolt answers again
# expects: only the entries named in [ssh] keys are served as keys (internal/signer/signer.go: New) -> List keys
# expects: status shows each key's entry, where it was loaded from, its type and its fingerprint (internal/signer/signer.go: Status, internal/signer/signer.go: load) -> Report keys
# expects: status shows the public half of a key with the entry's name as its comment (internal/signer/signer.go: Status) -> List keys
# expects: a key whose entry does not exist is a problem that status names (internal/signer/signer.go: load) -> Report keys
# expects: a key whose entry has an empty note is refused, and status says the note must hold the private key (internal/signer/signer.go: parse) -> Report keys
# expects: a key with a passphrase and an entry with an empty secret is refused, and status says the secret must hold it (internal/signer/signer.go: parse) -> Report keys
# expects: a key whose entry secret is not its passphrase is refused, and status says so (internal/signer/signer.go: parse) -> Report keys
# expects: a note that is not a private key is refused, and status says it cannot be read (internal/signer/signer.go: parse) -> Report keys
# expects: a key with a passphrase is opened with the entry's secret (internal/signer/signer.go: parse) -> List keys
# expects: List leaves out the keys that cannot be loaded and logs why (internal/signer/signer.go: List) -> List keys
# expects: List returns the loaded keys in the order of [ssh] keys, each with its entry name as comment (internal/signer/signer.go: List) -> List keys
# expects: a key is parsed again when its entry changes (internal/signer/signer.go: load) -> Change entry

p=verify-signer-keys-plain l=verify-signer-keys-locked e=verify-signer-keys-empty n=verify-signer-keys-nopass
w=verify-signer-keys-wrong j=verify-signer-keys-junk m=verify-signer-keys-missing u=verify-signer-keys-unlisted
pb=verify-signer-keys-pbkey account=verify-signer-keys-1@example.com
sock=/run/foblet/ssh.sock

cleanup() { passbolt delete-user "$account" > /dev/null 2>&1 || true; }
config() { printf 'user = "dev"\n\n[ssh]\nkeys = [%s]\n' "$1" | box root sh -c 'cat > /etc/foblet/foblet.toml'; }
fp() { box dev ssh-keygen -lf "/home/dev/keys/$1.pub" | cut -d' ' -f2; }
agent_list() { box dev env SSH_AUTH_SOCK=$sock ssh-add -L; }
key_line() { box dev cut -d' ' -f1,2 "/home/dev/keys/$1.pub"; }

step "Save entries" "foblet set stores each key as an entry: the private key as the note, the passphrase as the secret."
box up > /dev/null
box dev sh -c 'mkdir -p /home/dev/keys && cd /home/dev/keys &&
  ssh-keygen -q -t ed25519 -N "" -f plain -C plain && ssh-keygen -q -t ed25519 -N verifypass -f locked -C locked &&
  ssh-keygen -q -t ed25519 -N verifypass2 -f pbkey -C pbkey'
box root foblet set "$p" --note-file /home/dev/keys/plain < /dev/null > /dev/null
box root foblet set "$u" --note-file /home/dev/keys/plain < /dev/null > /dev/null
printf 'verifypass\n' | box root foblet set "$l" --note-file /home/dev/keys/locked --secret-file - > /dev/null
printf 'x\n' | box root foblet set "$e" --secret-file - > /dev/null
box root foblet set "$n" --note-file /home/dev/keys/locked < /dev/null > /dev/null
printf 'wrongpass\n' | box root foblet set "$w" --note-file /home/dev/keys/locked --secret-file - > /dev/null
printf 'this is not a key\n' | box root foblet set "$j" --note-file - > /dev/null
config "\"$p\", \"$e\", \"$n\", \"$w\", \"$j\", \"$m\", \"$l\""
box root foblet apply > "$EVIDENCE/apply.txt" 2>&1
box root sh -c 'cat /var/lib/foblet/entries/*' > "$EVIDENCE/stored.json"
jq -e -s --arg k "$l" 'any(.[]; .key == $k and .secret == "verifypass" and (.note | startswith("-----BEGIN OPENSSH PRIVATE KEY-----")))' "$EVIDENCE/stored.json" > /dev/null

step "Report keys" "foblet status shows the two good keys with type and fingerprint and a named problem for each key that cannot be loaded."
box dev foblet status > "$EVIDENCE/status.txt" || true
grep -q "^  $p loaded from store, ssh-ed25519 $(fp plain)$" "$EVIDENCE/status.txt"
grep -q "^  $l loaded from store, ssh-ed25519 $(fp locked)$" "$EVIDENCE/status.txt"
grep -q "^  $m PROBLEM: no entry for \"$m\" in the store" "$EVIDENCE/status.txt"
grep -q "^  $e PROBLEM: the entry's note is empty: it must hold the private key text$" "$EVIDENCE/status.txt"
grep -q "^  $n PROBLEM: the key has a passphrase, and the entry's secret, which must hold it, is empty$" "$EVIDENCE/status.txt"
grep -q "^  $w PROBLEM: the entry's secret is not the key's passphrase$" "$EVIDENCE/status.txt"
grep -q "^  $j PROBLEM: the entry's note is not a private key that can be read: ssh: no key found$" "$EVIDENCE/status.txt"
grep -q 'ssh keys   signer at /run/foblet/ssh.sock' "$EVIDENCE/status.txt"

step "List keys" "ssh-add -L through the signer lists only the plain and locked keys, in config order under their entry names; the unlisted entry and the broken ones are absent."
agent_list > "$EVIDENCE/list.txt"
test "$(wc -l < "$EVIDENCE/list.txt")" -eq 2
test "$(sed -n 1p "$EVIDENCE/list.txt")" = "$(key_line plain) $p"
test "$(sed -n 2p "$EVIDENCE/list.txt")" = "$(key_line locked) $l"
if grep -q -e "$u" -e "$e" -e "$n" -e "$w" -e "$j" -e "$m" "$EVIDENCE/list.txt"; then echo "the list holds an entry that is unlisted or broken"; exit 1; fi
box root cat /etc/foblet/signing-key.pub > "$EVIDENCE/signing-key.pub"
test "$(cat "$EVIDENCE/signing-key.pub")" = "$(key_line plain) $p"
box root journalctl -u foblet -o cat > "$EVIDENCE/journal.txt"
grep -q "signer: key \"$e\": the entry's note is empty" "$EVIDENCE/journal.txt"
grep -q "signer: key \"$w\": the entry's secret is not the key's passphrase" "$EVIDENCE/journal.txt"

step "Change entry" "Changing a key's entry to a wrong passphrase drops it from status and the list; restoring the entry brings it back."
printf 'nope\n' | box root foblet set "$l" --note-file /home/dev/keys/locked --secret-file - > /dev/null
wait_for 10 bash -c "box dev foblet status 2>&1 | grep -q \"^  $l PROBLEM: the entry's secret is not the key's passphrase\$\""
test "$(agent_list | wc -l)" -eq 1
printf 'verifypass\n' | box root foblet set "$l" --note-file /home/dev/keys/locked --secret-file - > /dev/null
wait_for 10 bash -c "box dev foblet status 2>&1 | grep -q \"^  $l loaded from store, ssh-ed25519 \""
test "$(agent_list | wc -l)" -eq 2

step "Add custom module" "foblet module add installs a custom front-login module, and status shows it beside the keys, which are still listed."
host=verify-signer-keys.example.com
printf '[front]\nhosts = ["%s"]\nlogin = "https://%s/auth-gate"\ntype = "basic"\n' "$host" "$host" | box root sh -c 'cat > /root/verify-signer-keys-front.toml'
printf 'frontpass\n' | box root foblet set "https://$host/auth-gate" --username frontuser --secret-file - > /dev/null
box root foblet module add /root/verify-signer-keys-front.toml > "$EVIDENCE/module.txt"
box dev foblet status > "$EVIDENCE/status-module.txt" || true
grep -q "^  verify-signer-keys-front front login for $host$" "$EVIDENCE/status-module.txt"
grep -q "login entry https://$host/auth-gate: loaded from store" "$EVIDENCE/status-module.txt"
test "$(agent_list | wc -l)" -eq 2

step "List Passbolt key" "A key whose entry is only in Passbolt is listed after the store's keys, and status says it was loaded from passbolt."
jq -nc --arg d "$(box root cat /home/dev/keys/pbkey)" --arg n "$pb" '{type:"v4",name:$n,username:"",uri:"",password:"verifypass2",description:$d}' > "$EVIDENCE/pb-item.json"
box root sh -c 'cat /home/dev/keys/pbkey.pub > /dev/null'
passbolt user "$account" > /dev/null
passbolt create "$account" "$(cat "$EVIDENCE/pb-item.json")" > "$EVIDENCE/pb-id.txt"
pb-connect "$account" > "$EVIDENCE/connect.txt"
config "\"$p\", \"$l\", \"$pb\""
box root foblet apply > "$EVIDENCE/apply2.txt" 2>&1
wait_for 20 bash -c "box dev env SSH_AUTH_SOCK=$sock ssh-add -L | grep -q ' $pb\$'"
agent_list > "$EVIDENCE/list-pb.txt"
test "$(wc -l < "$EVIDENCE/list-pb.txt")" -eq 3
test "$(sed -n 3p "$EVIDENCE/list-pb.txt")" = "$(key_line pbkey) $pb"
box dev foblet status > "$EVIDENCE/status-pb.txt" || true
grep -q "^  $pb loaded from passbolt, ssh-ed25519 $(fp pbkey)$" "$EVIDENCE/status-pb.txt"

step "Boot without Passbolt" "With Passbolt unreachable at boot, the store's keys are listed and the Passbolt key is missing."
# slow: the first lookup after the boot waits for Passbolt's first answer (6 s in the run)
box root sh -c 'cp /etc/hosts /root/hosts.bak && { grep -v passbolt.example.com /root/hosts.bak; echo "127.0.0.2 passbolt.example.com"; } > /root/hosts.new && cat /root/hosts.new > /etc/hosts && systemctl restart foblet.service'
agent_list > "$EVIDENCE/list-down.txt"
test "$(wc -l < "$EVIDENCE/list-down.txt")" -eq 2
test "$(sed -n 1p "$EVIDENCE/list-down.txt")" = "$(key_line plain) $p"
test "$(sed -n 2p "$EVIDENCE/list-down.txt")" = "$(key_line locked) $l"
if grep -q " $pb\$" "$EVIDENCE/list-down.txt"; then exit 1; fi

step "Passbolt answers again" "When Passbolt is reachable again, the Passbolt key is listed with no restart of foblet."
box root sh -c 'cat /root/hosts.bak > /etc/hosts'
wait_for 30 bash -c "box dev env SSH_AUTH_SOCK=$sock ssh-add -L | grep -q ' $pb\$'"
agent_list > "$EVIDENCE/list-up.txt"
test "$(wc -l < "$EVIDENCE/list-up.txt")" -eq 3
