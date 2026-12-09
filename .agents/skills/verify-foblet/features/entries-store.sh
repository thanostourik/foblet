# Save entries in foblet's own store with foblet set, see them in foblet list, and remove one with foblet rm.
# touches: internal/cli/entries.go internal/store/store.go internal/entry/entry.go internal/cli/cli.go
# covers: foblet set, foblet rm, foblet list
# expects: an entry is saved in the store under its address (README.md: ## `sudo foblet set <address or name> [--username <name>] [--secret-file <file>] [--note-file <file>]`) -> Save address entry
# expects: set saves the username, secret and note it was given under the address or name, the secret without its trailing line breaks (internal/cli/entries.go: set, internal/store/store.go: Set, internal/entry/entry.go: Normalize) -> Save address entry, Save named entry
# expects: set, rm refuse a user who is not root (internal/cli/cli.go: needRoot) -> Refuse non-root
# expects: an entry is removed from the store (README.md: ## `sudo foblet rm <address or name>`) -> Remove entry
# expects: rm removes the entry and says so (internal/cli/entries.go: remove, internal/store/store.go: Remove) -> Remove entry
# expects: rm of an entry the store does not have says so (internal/cli/entries.go: remove) -> Remove again
# expects: rm without exactly one address or name prints its usage (internal/cli/entries.go: remove) -> Remove again
# expects: list prints every entry and where it is (README.md: ## `foblet list`) -> List entries
# expects: list never prints a username, a secret or a note (README.md:   Prints the address or name of every entry, and where it is. Never a username, a secret or a note.) -> List entries
# expects: list shows the store's entries sorted, read from the store's files (internal/cli/entries.go: list, internal/store/store.go: Keys, internal/store/store.go: read, internal/store/store.go: Open) -> List entries, Remove entry
# expects: list ignores files in the entries folder that do not end in .json (internal/store/store.go: Keys) -> List entries
# expects: list and status skip an entry file that is gone by the time it is read, as when foblet rm runs during the call (internal/store/store.go: Keys) -> Entry gone while listed
# expects: each entry is one file named by the hash of its normalized key (internal/store/store.go: entryFile) -> Store files
# expects: an entry file is written through a temporary file that is gone afterwards, mode 600, owned by the store folder's owner (internal/store/store.go: write) -> Store files
# expects: set on a terminal asks for the username and the secret (internal/cli/entries.go: set) -> Prompt for set
# expects: the secret typed at the prompt is not shown (internal/cli/cli.go: askHidden) -> Prompt for set
# expects: set on a terminal does not ask for the username when --username is given (internal/cli/entries.go: set) -> Prompt for set
# expects: set without exactly one address or name prints its usage, before it asks for root (internal/cli/entries.go: set) -> Refuse set input
# expects: set refuses both --secret-file and --note-file being standard input (internal/cli/entries.go: set) -> Refuse set input
# expects: set with no secret and no note saves nothing and says so (internal/cli/entries.go: set) -> Refuse set input
# expects: set refuses a secret file or note file it cannot read (internal/cli/entries.go: set, internal/cli/cli.go: readFile) -> Refuse set input
# expects: set of the same address in another spelling replaces the entry, and says the address without surrounding spaces (internal/cli/entries.go: set, internal/store/store.go: Set, internal/store/store.go: entryFile, internal/entry/entry.go: Normalize) -> Replace by spelling
# expects: the service uses an entry saved in the store, the one set last (internal/store/store.go: Get) -> Replace by spelling
# expects: rm finds the entry whatever the case or trailing slash of the address (internal/cli/entries.go: remove, internal/store/store.go: Remove, internal/entry/entry.go: Normalize) -> Replace by spelling
# expects: a store file that is not valid JSON makes the store unreadable, and status says so (internal/store/store.go: read, internal/store/store.go: Keys) -> Corrupt entry
# expects: a store whose format file is not valid JSON, or has a format this version cannot read, is refused (internal/store/store.go: Open) -> Unreadable store
# expects: a missing store folder is refused (internal/store/store.go: Open) -> Missing store folder

address=https://verify-entries-store.example.com
name=verify-entries-store-key
address2=https://verify-entries-store-two.example.com
host2=verify-entries-store-two.example.com
entries=/var/lib/foblet/entries

cleanup() {
  stub forget "$host2" || true
  box root sh -c '[ ! -f /root/format.bak ] || mv -f /root/format.bak /var/lib/foblet/format.json' || true
  box root sh -c '[ ! -d /var/lib/foblet.away ] || mv /var/lib/foblet.away /var/lib/foblet' || true
}

stored() { box root sh -c "cat $entries/*.json" > "$EVIDENCE/stored.json"; }
b64() { printf '%s' "$1" | base64 -w0; }
call() { box dev curl -s -o /dev/null -w '%{http_code}' --unix-socket /run/foblet/api.sock -H 'Foblet-Login: basic' -H "Foblet-Address: $1" "http://${1#https://}/"; }
sent() { stub requests "$1" | jq -r '.[-1].headers.Authorization[0]'; }

step "Start box" "A fresh box boots and foblet installs, with an empty store."
box up > /dev/null
box dev foblet list > "$EVIDENCE/list-empty.txt"
test ! -s "$EVIDENCE/list-empty.txt"

step "Save address entry" "foblet set with --username and --secret-file - saves the entry under its address, the secret without its line break."
printf 'verify-entries-store-secret-1\n' | box root foblet set "$address" --username verify-entries-store-user --secret-file - | tee "$EVIDENCE/set.txt"
grep -q -x "Saved the entry \"$address\" in the store." "$EVIDENCE/set.txt"
stored
jq -e -s --arg key "$address" 'any(.[]; .key == $key and .username == "verify-entries-store-user" and .secret == "verify-entries-store-secret-1")' "$EVIDENCE/stored.json" > /dev/null

step "Save named entry" "foblet set with only --note-file saves a named entry whose note is the file, line breaks kept."
printf 'verify note line 1\nline 2\n' | box root foblet set "$name" --note-file - > /dev/null
stored
jq -e -s --arg key "$name" 'any(.[]; .key == $key and .note == "verify note line 1\nline 2\n" and .secret == null)' "$EVIDENCE/stored.json" > /dev/null

step "Store files" "Each entry is a file named by the sha256 of its lowercase key, mode 600 and owned by the store folder's owner, with no temporary file left."
hash=$(printf '%s' "$address" | sha256sum | cut -d' ' -f1)
box root stat -c '%U %a' "$entries/$hash.json" | tee "$EVIDENCE/stat.txt"
owner=$(box root stat -c '%U' /var/lib/foblet/entries)
grep -q -x "$owner 600" "$EVIDENCE/stat.txt"
box root sh -c "ls -A $entries" > "$EVIDENCE/files.txt"
test "$(wc -l < "$EVIDENCE/files.txt")" -eq 2
leftovers=$(grep -v '\.json$' "$EVIDENCE/files.txt" || true)
test -z "$leftovers"

step "List entries" "foblet list, as the configured user, prints both entries sorted from the store, ignores a stray file, and prints no username, secret or note."
box root sh -c "echo stray > $entries/verify-entries-store-stray.txt"
box dev foblet list | tee "$EVIDENCE/list.txt"
test "$(wc -l < "$EVIDENCE/list.txt")" -eq 2
sed -n 1p "$EVIDENCE/list.txt" | grep -q -x "store     $address"
sed -n 2p "$EVIDENCE/list.txt" | grep -q -x "store     $name"
if grep -q -e verify-entries-store-user -e verify-entries-store-secret -e 'verify note' -e stray "$EVIDENCE/list.txt"; then
  echo "list printed a username, secret, note or the stray file"
  exit 1
fi
box root rm -f "$entries/verify-entries-store-stray.txt"

step "Refuse non-root" "foblet set and foblet rm run by the configured user are refused with a hint to use sudo, and the store is unchanged."
if box dev foblet rm "$address" > "$EVIDENCE/rm-dev.txt" 2>&1; then exit 1; fi
grep -q '"foblet rm" changes the machine: run it with sudo' "$EVIDENCE/rm-dev.txt"
if printf 'x\n' | box dev foblet set "$address" --secret-file - > "$EVIDENCE/set-dev.txt" 2>&1; then exit 1; fi
grep -q '"foblet set" changes the machine: run it with sudo' "$EVIDENCE/set-dev.txt"
box dev foblet list > "$EVIDENCE/list.txt"
test "$(grep -c '^store ' "$EVIDENCE/list.txt")" -eq 2

step "Remove entry" "foblet rm removes the address entry and says so; foblet list then shows only the named entry."
box root foblet rm "$address" | tee "$EVIDENCE/rm.txt"
grep -q -x "Removed the entry \"$address\" from the store." "$EVIDENCE/rm.txt"
box dev foblet list > "$EVIDENCE/list-after.txt"
grep -q -x "store     $name" "$EVIDENCE/list-after.txt"
if grep -q "$address" "$EVIDENCE/list-after.txt"; then exit 1; fi

step "Remove again" "A second foblet rm of the same address says the store has no such entry; foblet rm with no address prints its usage."
if box root foblet rm "$address" > "$EVIDENCE/rm-again.txt" 2>&1; then exit 1; fi
grep -q "the store has no entry \"$address\"" "$EVIDENCE/rm-again.txt"
if box root foblet rm > "$EVIDENCE/rm-usage.txt" 2>&1; then exit 1; fi
grep -q 'usage: sudo foblet rm <address or name>' "$EVIDENCE/rm-usage.txt"

step "Entry gone while listed" "An entry file that is listed but gone when read, as when foblet rm runs during the call, stands in as a link to a missing file: foblet list prints no empty name and foblet status does not count it."
box root ln -s verify-entries-store-missing-target "$entries/verify-entries-store-gone.json"
box dev foblet list | tee "$EVIDENCE/list-gone.txt"
box dev foblet status | tee "$EVIDENCE/status-gone.txt"
box root rm "$entries/verify-entries-store-gone.json"
test "$(wc -l < "$EVIDENCE/list-gone.txt")" -eq 1
grep -q -x "store     $name" "$EVIDENCE/list-gone.txt"
grep -q -x 'store  *1 entry' "$EVIDENCE/status-gone.txt"

step "Prompt for set" "On a terminal foblet set asks for the username and the secret, and the secret is not shown; with --username it asks only for the secret."
box-tty 'Username (optional): =verify-entries-store-ptyuser' 'Secret: =verify-entries-store-ptysecret' -- foblet set verify-entries-store-pty > "$EVIDENCE/prompt.txt"
grep -q 'Username (optional): ' "$EVIDENCE/prompt.txt"
grep -q 'Secret: ' "$EVIDENCE/prompt.txt"
if grep -q verify-entries-store-ptysecret "$EVIDENCE/prompt.txt"; then echo "the secret was shown"; exit 1; fi
stored
jq -e -s 'any(.[]; .key == "verify-entries-store-pty" and .username == "verify-entries-store-ptyuser" and .secret == "verify-entries-store-ptysecret")' "$EVIDENCE/stored.json" > /dev/null
box-tty 'Secret: =verify-entries-store-ptysecret2' -- foblet set verify-entries-store-pty2 --username verify-entries-store-given > "$EVIDENCE/prompt2.txt"
grep -q 'Secret: ' "$EVIDENCE/prompt2.txt"
if grep -q 'Username (optional)' "$EVIDENCE/prompt2.txt"; then echo "the username was asked for"; exit 1; fi
stored
jq -e -s 'any(.[]; .key == "verify-entries-store-pty2" and .username == "verify-entries-store-given" and .secret == "verify-entries-store-ptysecret2")' "$EVIDENCE/stored.json" > /dev/null

step "Refuse set input" "foblet set refuses no or two addresses, two files read from standard input, nothing to save and unreadable files, and saves nothing."
if box dev foblet set > "$EVIDENCE/set-none.txt" 2>&1; then exit 1; fi
grep -q 'usage: sudo foblet set <address or name>' "$EVIDENCE/set-none.txt"
if grep -q 'run it with sudo' "$EVIDENCE/set-none.txt"; then exit 1; fi
if box root foblet set verify-entries-store-bad verify-entries-store-bad2 > "$EVIDENCE/set-two.txt" 2>&1; then exit 1; fi
grep -q 'usage: sudo foblet set <address or name>' "$EVIDENCE/set-two.txt"
if printf 'x\n' | box root foblet set verify-entries-store-bad --secret-file - --note-file - > "$EVIDENCE/set-stdin.txt" 2>&1; then exit 1; fi
grep -q 'only one file can be "-": standard input can be read once' "$EVIDENCE/set-stdin.txt"
if box root foblet set verify-entries-store-bad < /dev/null > "$EVIDENCE/set-nothing.txt" 2>&1; then exit 1; fi
grep -q 'nothing to save: give the secret at the prompt, or with --secret-file or --note-file' "$EVIDENCE/set-nothing.txt"
if box root foblet set verify-entries-store-bad --username verify-entries-store-user < /dev/null > "$EVIDENCE/set-user-only.txt" 2>&1; then exit 1; fi
grep -q 'nothing to save' "$EVIDENCE/set-user-only.txt"
if printf '\n' | box root foblet set verify-entries-store-bad --secret-file - > "$EVIDENCE/set-empty.txt" 2>&1; then exit 1; fi
grep -q 'nothing to save' "$EVIDENCE/set-empty.txt"
if box root foblet set verify-entries-store-bad --secret-file /verify-entries-store-missing-secret < /dev/null > "$EVIDENCE/set-no-secret-file.txt" 2>&1; then exit 1; fi
grep -q 'no such file or directory' "$EVIDENCE/set-no-secret-file.txt"
if box root foblet set verify-entries-store-bad --note-file /verify-entries-store-missing-note < /dev/null > "$EVIDENCE/set-no-note-file.txt" 2>&1; then exit 1; fi
grep -q 'no such file or directory' "$EVIDENCE/set-no-note-file.txt"
box dev foblet list > "$EVIDENCE/list.txt"
if grep -q verify-entries-store-bad "$EVIDENCE/list.txt"; then exit 1; fi
grep -q -x "store     $name" "$EVIDENCE/list.txt"

step "Replace by spelling" "foblet set of an address in another case, with a slash and a leading space, replaces the entry and the service uses the new login at once; foblet rm in a third spelling removes it."
printf 'verify-entries-store-s1\n' | box root foblet set "$address2" --username verify-entries-store-a1 --secret-file - > /dev/null
stub jira-state "$host2" > /dev/null 2>&1 || true
before=$(box root sh -c "ls $entries | wc -l")
test "$(call "$address2")" = 200
test "$(sent "$host2")" = "Basic $(b64 verify-entries-store-a1:verify-entries-store-s1)"
printf 'verify-entries-store-s2\n' | box root foblet set " HTTPS://VERIFY-ENTRIES-STORE-TWO.example.com/" --username verify-entries-store-a2 --secret-file - | tee "$EVIDENCE/set-spelled.txt"
grep -q -x 'Saved the entry "HTTPS://VERIFY-ENTRIES-STORE-TWO.example.com/" in the store.' "$EVIDENCE/set-spelled.txt"
test "$(box root sh -c "ls $entries | wc -l")" -eq "$before"
hash2=$(printf '%s' "$address2" | sha256sum | cut -d' ' -f1)
box root cat "$entries/$hash2.json" > "$EVIDENCE/spelled.json"
jq -e '.username == "verify-entries-store-a2" and .secret == "verify-entries-store-s2"' "$EVIDENCE/spelled.json" > /dev/null
test "$(call "$address2")" = 200
test "$(sent "$host2")" = "Basic $(b64 verify-entries-store-a2:verify-entries-store-s2)"
box root foblet rm "$address2/" | tee "$EVIDENCE/rm-spelled.txt"
grep -q -x "Removed the entry \"$address2/\" from the store." "$EVIDENCE/rm-spelled.txt"
test "$(box root sh -c "ls $entries | wc -l")" -eq "$((before - 1))"
requests=$(stub requests "$host2" | jq length)
if [[ "$(call "$address2")" == 200 ]]; then echo "the removed entry was still used"; exit 1; fi
test "$(stub requests "$host2" | jq length)" -eq "$requests"

step "Corrupt entry" "A store file that is not JSON makes foblet list fail and foblet status report a store problem; removing the file repairs both."
box root sh -c "echo '{' > $entries/verify-entries-store-corrupt.json"
if box dev foblet list > "$EVIDENCE/list-corrupt.txt" 2>&1; then exit 1; fi
grep -q 'in the store' "$EVIDENCE/list-corrupt.txt"
box dev foblet status > "$EVIDENCE/status-corrupt.txt" 2>&1 || true
grep -q '^store      PROBLEM: .*in the store' "$EVIDENCE/status-corrupt.txt"
box root rm "$entries/verify-entries-store-corrupt.json"
box dev foblet list | grep -q -x "store     $name"

step "Unreadable store" "foblet set refuses a store whose format file is not JSON or has another version."
box root sh -c 'cp -p /var/lib/foblet/format.json /root/format.bak; echo "{" > /var/lib/foblet/format.json'
if printf 'x\n' | box root foblet set verify-entries-store-bad --secret-file - > "$EVIDENCE/set-bad-format.txt" 2>&1; then exit 1; fi
grep -q 'format.json in the store' "$EVIDENCE/set-bad-format.txt"
box root sh -c 'printf "{\"version\":2,\"sealing\":\"none\"}" > /var/lib/foblet/format.json'
if printf 'x\n' | box root foblet set verify-entries-store-bad --secret-file - > "$EVIDENCE/set-format-2.txt" 2>&1; then exit 1; fi
grep -q 'has format 2 with sealing "none", which this version of foblet cannot read' "$EVIDENCE/set-format-2.txt"
box root sh -c 'cat /root/format.bak > /var/lib/foblet/format.json; rm /root/format.bak'
printf 'x\n' | box root foblet set verify-entries-store-bad --secret-file - > /dev/null
box root foblet rm verify-entries-store-bad > /dev/null

step "Missing store folder" "foblet set with no store folder fails to open it."
box root mv /var/lib/foblet /var/lib/foblet.away
if printf 'x\n' | box root foblet set verify-entries-store-bad --secret-file - > "$EVIDENCE/set-no-folder.txt" 2>&1; then
  box root mv /var/lib/foblet.away /var/lib/foblet
  exit 1
fi
box root mv /var/lib/foblet.away /var/lib/foblet
grep -q 'no such file or directory' "$EVIDENCE/set-no-folder.txt"
