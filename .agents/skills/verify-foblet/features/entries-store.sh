# Save entries in foblet's own store with foblet set, see them in foblet list, and remove one with foblet rm.
# touches: internal/cli/entries.go internal/store/store.go internal/entry/entry.go
# covers: foblet set, foblet rm, foblet list
# expects: an entry is saved in the store under its address (README.md: ## `sudo foblet set <address or name> [--username <name>] [--secret-file <file>] [--note-file <file>]`) -> Save address entry
# expects: set saves the username, secret and note it was given under the address or name, the secret without its trailing line breaks (internal/cli/entries.go: set, internal/store/store.go: Set, internal/store/store.go: write, internal/store/store.go: entryFile, internal/entry/entry.go: Normalize) -> Save address entry, Save named entry
# expects: set, rm refuse a user who is not root (internal/cli/cli.go: needRoot) -> Refuse non-root
# expects: an entry is removed from the store (README.md: ## `sudo foblet rm <address or name>`) -> Remove entry
# expects: rm removes the entry and says so (internal/cli/entries.go: remove, internal/store/store.go: Remove) -> Remove entry
# expects: rm of an entry the store does not have says so (internal/cli/entries.go: remove) -> Remove again
# expects: rm without exactly one address or name prints its usage (internal/cli/entries.go: remove) -> Remove again
# expects: list prints every entry and where it is (README.md: ## `foblet list`) -> List entries
# expects: list never prints a username, a secret or a note (README.md:   Prints the address or name of every entry, and where it is. Never a username, a secret or a note.) -> List entries
# expects: list shows the store's entries, read from the store's files (internal/cli/entries.go: list, internal/store/store.go: Keys, internal/store/store.go: read, internal/store/store.go: Get, internal/store/store.go: Open) -> List entries, Remove entry

address=https://verify-entries-store.example.com
name=verify-entries-store-key

step "Start box" "A fresh box boots and foblet installs, with an empty store."
box up > /dev/null
box dev foblet list > "$EVIDENCE/list-empty.txt"
test ! -s "$EVIDENCE/list-empty.txt"

step "Save address entry" "foblet set with --username and --secret-file - saves the entry under its address, the secret without its line break."
printf 'verify-entries-store-secret-1\n' | box root foblet set "$address" --username verify-entries-store-user --secret-file - | tee "$EVIDENCE/set.txt"
grep -q -x "Saved the entry \"$address\" in the store." "$EVIDENCE/set.txt"
box root sh -c 'cat /var/lib/foblet/entries/*' > "$EVIDENCE/stored.json"
jq -e -s --arg key "$address" 'any(.[]; .key == $key and .username == "verify-entries-store-user" and .secret == "verify-entries-store-secret-1")' "$EVIDENCE/stored.json" > /dev/null

step "Save named entry" "foblet set with only --note-file saves a named entry whose note is the file, line breaks kept."
printf 'verify note line 1\nline 2\n' | box root foblet set "$name" --note-file - > /dev/null
box root sh -c 'cat /var/lib/foblet/entries/*' > "$EVIDENCE/stored.json"
jq -e -s --arg key "$name" 'any(.[]; .key == $key and .note == "verify note line 1\nline 2\n" and .secret == null)' "$EVIDENCE/stored.json" > /dev/null

step "List entries" "foblet list, as the configured user, prints both entries from the store, and no username, secret or note."
box dev foblet list | tee "$EVIDENCE/list.txt"
grep -q -x "store     $address" "$EVIDENCE/list.txt"
grep -q -x "store     $name" "$EVIDENCE/list.txt"
if grep -q -e verify-entries-store-user -e verify-entries-store-secret -e 'verify note' "$EVIDENCE/list.txt"; then
  echo "list printed a username, secret or note"
  exit 1
fi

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
