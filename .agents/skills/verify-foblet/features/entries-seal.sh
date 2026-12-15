# Seal the store with a password, unlock the service after each start, and unseal it again.
# touches: internal/store/seal.go internal/store/store.go internal/cli/seal.go internal/cli/status.go internal/service/service.go internal/cli/cli.go internal/cli/connect.go
# covers: foblet seal, foblet unlock, foblet unseal, foblet status, foblet set, control POST /unlock
# expects: seal encrypts every entry and the source's settings on disk (README.md: ## `sudo foblet seal [--password-file <file>]`; internal/store/seal.go: Seal, internal/store/seal.go: sealFile, internal/store/seal.go: newPasswordSeal, internal/cli/seal.go: seal) -> Seal
# expects: the service starts locked after seal and after each restart, and nothing that needs an entry works (README.md:   From then on, the service starts locked: after a boot, a restart and `sudo foblet update`. While it is locked, nothing that needs an entry works: `ssh`, git, Jira and the source all wait for `sudo foblet unlock`, and `foblet status` says so. `set`, `rm` and `connect` still work, and what they save is sealed too.; internal/store/store.go: opener, internal/service/service.go: reload) -> Locked after seal, Locked after restart
# expects: status says the store is locked and the source unknown, and exits with 1 (README.md:   With a sealed store, the store line ends in `, sealed`. While the service is locked it says:; internal/cli/status.go: status) -> Locked after seal
# expects: set still works while locked, and what it saves is sealed (README.md:   From then on, the service starts locked: after a boot, a restart and `sudo foblet update`. While it is locked, nothing that needs an entry works: `ssh`, git, Jira and the source all wait for `sudo foblet unlock`, and `foblet status` says so. `set`, `rm` and `connect` still work, and what they save is sealed too.; internal/store/store.go: write) -> Set while locked
# expects: unlock gives the service the password, and everything works until it stops, the source included (README.md: ## `sudo foblet unlock [--password-file <file>]`; internal/store/seal.go: Unlock, internal/store/seal.go: openFile, internal/cli/seal.go: unlock) -> Unlock, Locked after restart
# expects: a wrong password is refused and changes nothing (README.md:   Gives the service the password of the sealed store. The service keeps the store's key in memory until it stops, so everything works again until the next boot. A wrong password is refused and changes nothing.) -> Wrong password
# expects: POST /unlock on the control socket answers only root: the configured user gets 403, even with the right password (internal/service/service.go: POST /unlock, internal/service/service.go: allow) -> Wrong password
# expects: seal, unlock and unseal refuse a user who is not root, and seal refuses an empty password and two different ones (internal/cli/seal.go: storePassword) -> Refuse password input
# expects: seal again asks for the password and seals any file left open (README.md:   Running `seal` again asks for the password and seals any file a run that stopped half way left open. To change the password, `unseal`, then `seal` again. If you forget the password, the entries are lost: remove `/var/lib/foblet`, run `sudo foblet install` and `sudo systemctl restart foblet` to start with an empty store.; internal/store/seal.go: rewrite) -> Seal again
# expects: seal of a store the service has unlocked keeps it unlocked and says to unlock only after each boot (internal/cli/seal.go: seal) -> Seal again
# expects: status reports a sealed store that still has plain files, as a seal that was stopped leaves it (internal/store/seal.go: CheckSealed, internal/service/service.go: GET /status) -> Seal again
# expects: seal removes the temporary files an interrupted write left, which may hold a secret in plain text (internal/store/seal.go: removeUnfinished) -> Seal again
# expects: unseal writes every file decrypted again and the service works after a start with nobody typing (README.md: ## `sudo foblet unseal [--password-file <file>]`; internal/store/seal.go: Unseal, internal/cli/seal.go: unseal) -> Unseal
# expects: unlock of a store that is not sealed says so (internal/store/seal.go: Unlock) -> Unseal
# expects: a locked store with no entry of its own is still reported as locked (internal/store/store.go: Keys) -> Locked with no entries
# expects: connect while locked, with a source saved in the sealed store, says the store hides which source and needs --replace to replace it (internal/cli/connect.go: connectedSource, internal/store/store.go: HasSource) -> Locked with no entries
# expects: connect while locked saves the source and says the service fetches from it after unlock (internal/cli/connect.go: connectSource) -> Locked with no entries
# expects: unlock answers once the source has made its first fetch, so its items are listed right after (internal/service/service.go: waitForSource, internal/service/service.go: POST /unlock) -> Locked with no entries

email=verify-entries-seal-$(date +%s)@example.com
h=verify-entries-seal
store=/var/lib/foblet

cleanup() {
  passbolt delete-user "$email" > /dev/null 2>&1 || true
  for host in "$h-a.example.com" "$h-b.example.com" "$h-c.example.com" "$h-pb.example.com"; do stub forget "$host" || true; done
}

b64() { printf '%s' "$1" | base64 -w0; }
sent() { stub requests "$1" | jq -r '.[-1].headers.Authorization[0]'; }
call() {
  local out
  out=$(box dev curl -sS -w '\n%{http_code}' --unix-socket /run/foblet/api.sock -H "Foblet-Login: basic" -H "Foblet-Address: https://$1" "http://$1/")
  printf '%s' "${out%$'\n'*}" > "$EVIDENCE/call-body.txt"
  printf '%s' "${out##*$'\n'}"
}
password() { printf '%s\n' "$1" | box root sh -c 'cat > /root/password.txt'; }
on_disk() { box root sh -c "grep -r -l -e verify-entries-seal-secret -e '$h-pb-pass' -e 'BEGIN PGP' $store || true"; }
works() {
  test "$(call "$h-a.example.com")" = 200
  test "$(sent "$h-a.example.com")" = "Basic $(b64 user-a:verify-entries-seal-secret-a)"
  test "$(call "$h-pb.example.com")" = 200
  test "$(sent "$h-pb.example.com")" = "Basic $(b64 user-pb:$h-pb-pass)"
}
locked() {
  if box dev foblet status > "$EVIDENCE/$1.txt" 2>&1; then echo "status passed while locked"; exit 1; fi
  grep -q -x 'store      PROBLEM: the store is sealed and foblet is locked: run "sudo foblet unlock"' "$EVIDENCE/$1.txt"
  grep -q -x 'source     unknown while foblet is locked' "$EVIDENCE/$1.txt"
  test "$(call "$h-a.example.com")" != 200
  grep -q 'the store is sealed and foblet is locked' "$EVIDENCE/call-body.txt"
}

step "Start box" "A box with two store entries and a connected Passbolt account uses all of them."
box up > /dev/null
printf 'verify-entries-seal-secret-a\n' | box root foblet set "https://$h-a.example.com" --username user-a --secret-file - > /dev/null
printf 'verify-entries-seal-secret-b\n' | box root foblet set "https://$h-b.example.com" --username user-b --secret-file - > /dev/null
passbolt user "$email" > /dev/null
passbolt create "$email" "$(jq -n -c --arg uri "https://$h-pb.example.com" --arg password "$h-pb-pass" '{type:"v5",name:"verify-entries-seal-pb",username:"user-pb",uri:$uri,password:$password,description:""}')" > /dev/null
pb-connect "$email" > /dev/null
works
on_disk > "$EVIDENCE/plain-files.txt"
test -s "$EVIDENCE/plain-files.txt"

step "Refuse password input" "seal, unlock and unseal refuse the configured user; seal refuses an empty password and two different ones, and changes nothing."
for command in seal unlock unseal; do
  if box dev foblet "$command" > "$EVIDENCE/dev-$command.txt" 2>&1; then exit 1; fi
  grep -q "\"foblet $command\" changes the machine: run it with sudo" "$EVIDENCE/dev-$command.txt"
done
if box root foblet seal --password-file /dev/null > "$EVIDENCE/seal-empty.txt" 2>&1; then exit 1; fi
grep -q 'the password is empty: nothing was changed' "$EVIDENCE/seal-empty.txt"
if box-tty 'Password: =verify-entries-seal-one' 'Password again: =verify-entries-seal-two' -- foblet seal > "$EVIDENCE/seal-differ.txt"; then exit 1; fi
grep -q 'the two passwords differ: nothing was changed' "$EVIDENCE/seal-differ.txt"
if grep -q verify-entries-seal-one "$EVIDENCE/seal-differ.txt"; then echo "the password was shown"; exit 1; fi
box root cat $store/format.json | jq -e '.sealing == "none"' > /dev/null

step "Seal" "foblet seal with a password file seals the store: format.json holds the key pair, and no file holds a secret or the Passbolt key in plain text."
password verify-entries-seal-password
box root foblet seal --password-file /root/password.txt | tee "$EVIDENCE/seal.txt"
grep -q -x 'The store is sealed. Run "sudo foblet unlock" now and after each boot.' "$EVIDENCE/seal.txt"
box root cat $store/format.json | tee "$EVIDENCE/format-sealed.json" | jq -e '.version == 1 and .sealing == "password" and (.password | .public_key and .private_key and .salt and .time == 3 and .memory == 65536 and .threads == 4)' > /dev/null
box root sh -c "cat $store/entries/*.json $store/source.json" | jq -e -s 'length == 3 and all(.[]; keys == ["sealed"])' > /dev/null
on_disk > "$EVIDENCE/sealed-files.txt"
test ! -s "$EVIDENCE/sealed-files.txt"

step "Locked after seal" "Right after seal the service is locked: status reports it and exits with 1, and a request through the service socket fails with the unlock hint."
locked status-locked

step "Set while locked" "foblet set saves a third entry while the service is locked, and its file is sealed."
printf 'verify-entries-seal-secret-c\n' | box root foblet set "https://$h-c.example.com" --username user-c --secret-file - > /dev/null
hash=$(printf '%s' "https://$h-c.example.com" | sha256sum | cut -d' ' -f1)
box root cat "$store/entries/$hash.json" | jq -e 'keys == ["sealed"]' > /dev/null

step "Wrong password" "foblet unlock with a wrong password is refused, POST /unlock from the configured user is refused with 403 even with the right password, and the service stays locked."
box dev curl -sS -w '\n%{http_code}' --unix-socket /run/foblet/control.sock -X POST -d "{\"Password\":\"$(b64 verify-entries-seal-password)\"}" http://foblet/unlock > "$EVIDENCE/unlock-dev.txt"
test "$(tail -n 1 "$EVIDENCE/unlock-dev.txt")" = 403
password verify-entries-seal-wrong
if box root foblet unlock --password-file /root/password.txt > "$EVIDENCE/unlock-wrong.txt" 2>&1; then exit 1; fi
grep -q 'wrong password' "$EVIDENCE/unlock-wrong.txt"
locked status-wrong

step "Unlock" "foblet unlock with the password unlocks the service: status shows the sealed store and Passbolt, and the store, the entry saved while locked and Passbolt's item are used."
password verify-entries-seal-password
box root foblet unlock --password-file /root/password.txt | tee "$EVIDENCE/unlock.txt"
grep -q -x 'Unlocked: foblet uses the sealed store until the service stops.' "$EVIDENCE/unlock.txt"
box dev foblet status | tee "$EVIDENCE/status-unlocked.txt"
grep -q -x 'store      3 entries, sealed' "$EVIDENCE/status-unlocked.txt"
grep -q '^passbolt   https://passbolt.example.com, 1 entry, fetched' "$EVIDENCE/status-unlocked.txt"
works
test "$(call "$h-c.example.com")" = 200
test "$(sent "$h-c.example.com")" = "Basic $(b64 user-c:verify-entries-seal-secret-c)"

step "Locked after restart" "A restart of the service, as at boot, locks it again, and foblet unlock on a terminal, with the password not shown, unlocks it."
box root systemctl restart foblet
locked status-restarted
box-tty 'Password: =verify-entries-seal-password' -- foblet unlock > "$EVIDENCE/unlock-tty.txt"
grep -q 'Unlocked' "$EVIDENCE/unlock-tty.txt"
if grep -q verify-entries-seal-password "$EVIDENCE/unlock-tty.txt"; then echo "the password was shown"; exit 1; fi
works

step "Seal again" "A plain entry file and a temporary file left in the sealed store: the entry is read and status reports it as not sealed, and foblet seal again with a wrong password is refused; with the right one it seals the entry, removes the temporary file, and the service stays unlocked."
plain_hash=$(printf '%s' verify-entries-seal-left | sha256sum | cut -d' ' -f1)
box root sh -c "printf '%s' '{\"key\":\"verify-entries-seal-left\",\"secret\":\"verify-entries-seal-secret-left\"}' > $store/entries/$plain_hash.json && chown foblet:foblet $store/entries/$plain_hash.json"
box root sh -c "printf '%s' '{\"secret\":\"verify-entries-seal-secret-unfinished\"}' > $store/entries/$plain_hash.json.new-0123456789abcdef"
box dev foblet status > "$EVIDENCE/status-plain-left.txt" || true
grep -q -x 'store      PROBLEM: the store has files that are not sealed (1): run "sudo foblet seal" again' "$EVIDENCE/status-plain-left.txt"
box dev foblet list | grep -q -x 'store     verify-entries-seal-left'
password verify-entries-seal-wrong
if box root foblet seal --password-file /root/password.txt > "$EVIDENCE/seal-again-wrong.txt" 2>&1; then exit 1; fi
grep -q 'wrong password' "$EVIDENCE/seal-again-wrong.txt"
password verify-entries-seal-password
box root foblet seal --password-file /root/password.txt | tee "$EVIDENCE/seal-again.txt"
grep -q -x 'The store is sealed. Run "sudo foblet unlock" after each boot.' "$EVIDENCE/seal-again.txt"
box root cat "$store/entries/$plain_hash.json" | jq -e 'keys == ["sealed"]' > /dev/null
box root test ! -e "$store/entries/$plain_hash.json.new-0123456789abcdef"
on_disk > "$EVIDENCE/sealed-again-files.txt"
test ! -s "$EVIDENCE/sealed-again-files.txt"
box dev foblet status | grep -q -x 'store      4 entries, sealed'
works

step "Unseal" "foblet unseal writes every file decrypted, the service works after a restart with nobody typing, and foblet unlock then says the store is not sealed."
box root foblet unseal --password-file /root/password.txt | tee "$EVIDENCE/unseal.txt"
grep -q -x 'The store is no longer sealed: foblet works after a boot with nobody typing.' "$EVIDENCE/unseal.txt"
box root cat $store/format.json | tee "$EVIDENCE/format-unsealed.json" | jq -e '. == {"version":1,"sealing":"none"}' > /dev/null
box root sh -c "cat $store/entries/$hash.json" | jq -e '.secret == "verify-entries-seal-secret-c"' > /dev/null
box root systemctl restart foblet
box dev foblet status | tee "$EVIDENCE/status-unsealed.txt"
grep -q -x 'store      4 entries' "$EVIDENCE/status-unsealed.txt"
works
if box root foblet unlock --password-file /root/password.txt > "$EVIDENCE/unlock-unsealed.txt" 2>&1; then exit 1; fi
grep -q 'the store is not sealed' "$EVIDENCE/unlock-unsealed.txt"

step "Locked with no entries" "A sealed store with only a source and no entry of its own still reports locked after a restart; connect while locked needs --replace for the source the sealed store hides, then says the source is used after unlock, and unlock answers once the source has fetched, so list shows its item at once."
password verify-entries-seal-password
box root foblet seal --password-file /root/password.txt > /dev/null
box root foblet unlock --password-file /root/password.txt > /dev/null
for key in "https://$h-a.example.com" "https://$h-b.example.com" "https://$h-c.example.com" verify-entries-seal-left; do box root foblet rm "$key" > /dev/null; done
box root systemctl restart foblet
if box dev foblet status > "$EVIDENCE/status-locked-empty.txt" 2>&1; then echo "status passed while locked"; exit 1; fi
grep -q -x 'store      PROBLEM: the store is sealed and foblet is locked: run "sudo foblet unlock"' "$EVIDENCE/status-locked-empty.txt"
if pb-connect "$email" > "$EVIDENCE/connect-locked-refused.txt" 2>&1 < /dev/null; then echo "connect replaced the hidden source without --replace"; exit 1; fi
grep -q -F 'foblet is connected to a source that the sealed store hides, and connecting to Passbolt replaces it: give --replace to do that' "$EVIDENCE/connect-locked-refused.txt"
pb-connect "$email" --replace | tee "$EVIDENCE/connect-locked.txt"
grep -q -x 'foblet is locked: the service fetches from it after "sudo foblet unlock".' "$EVIDENCE/connect-locked.txt"
box root sh -c 'cat /var/lib/foblet/source.json' | jq -e 'keys == ["sealed"]' > /dev/null
box root foblet unlock --password-file /root/password.txt > /dev/null
box dev foblet list | tee "$EVIDENCE/list-after-unlock.txt"
grep -q '^passbolt  verify-entries-seal-pb  https://verify-entries-seal-pb.example.com$' "$EVIDENCE/list-after-unlock.txt"
