# Items others share with the Passbolt account come and go with the sharing, and stay readable when their shared metadata key changes.
# touches: internal/source/passbolt/passbolt.go internal/source/source.go
# expects: an item no longer shared with the account is gone after the next refresh, and is back after it is shared again, for a v4 and a v5 item (internal/source/passbolt/passbolt.go: fetch) -> Stop sharing, Share again
# expects: an item whose metadata is encrypted for a shared key the account does not have is left out and counted (internal/source/passbolt/passbolt.go: fetch, internal/source/passbolt/passbolt.go: read) -> Change the shared key
# expects: an item is read after the next refresh once the account gets the shared metadata key made since foblet logged in (internal/source/passbolt/passbolt.go: fetch, internal/source/passbolt/passbolt.go: read) -> Receive the shared key
# expects: when the shared metadata keys cannot be fetched for a changed item, the whole refresh fails and foblet keeps the items it had (internal/source/passbolt/passbolt.go: fetch, internal/source/source.go: Refresh) -> Keys cannot be fetched

owner=verify-entries-passbolt-sharing-1-$(date +%s)@example.com
reader=verify-entries-passbolt-sharing-2-$(date +%s)@example.com
p=verify-entries-passbolt-sharing
relay=passbolt-entries-passbolt-sharing.example.com

cleanup() {
  passbolt delete-user "$reader" > /dev/null 2>&1 || true
  passbolt delete-user "$owner" > /dev/null 2>&1 || true
  if [[ -s "$EVIDENCE/metadata-key.id" ]]; then passbolt drop-metadata-key "$(cat "$EVIDENCE/metadata-key.id")"; rm "$EVIDENCE/metadata-key.id"; fi
}
refreshed() { box root curl -sS -f --unix-socket /run/foblet/control.sock http://foblet/status | jq -r .Source.Refreshed; }
newer_than() { local now; now=$(refreshed) && [[ -n "$now" && "$now" != "$1" ]]; }
next_refresh() { local last; last=$(refreshed); wait_for 30 newer_than "$last"; }
save_list() { box dev foblet list > "$EVIDENCE/$1.txt"; }

step "Connect" "An account that a v4 and a v5 item are shared with sees both in foblet."
box up > /dev/null
passbolt user "$owner" > /dev/null
passbolt user "$reader" > /dev/null
for v in v4 v5; do
  passbolt create "$owner" "{\"type\":\"$v\",\"name\":\"$p-$v\",\"uri\":\"https://$p-$v.example.com\",\"username\":\"u\",\"password\":\"p\"}" > "$EVIDENCE/$v.id"
  passbolt share "$owner" "$(cat "$EVIDENCE/$v.id")" "$reader"
done
stub break "$relay"
pb-connect "$reader" --url "https://$relay" | grep -q 'it has 2 entries for this account'

step "Stop sharing" "Neither item is listed after the refresh that follows the end of sharing."
for v in v4 v5; do passbolt unshare "$owner" "$(cat "$EVIDENCE/$v.id")" "$reader"; done
next_refresh
next_refresh
save_list list-unshared
if grep -q '^passbolt ' "$EVIDENCE/list-unshared.txt"; then echo "an item that is no longer shared is still listed"; exit 1; fi

step "Share again" "Both items are listed again after the refresh that follows."
for v in v4 v5; do passbolt share "$owner" "$(cat "$EVIDENCE/$v.id")" "$reader"; done
next_refresh
next_refresh
save_list list-shared-again
grep -q "passbolt  $p-v4  https" "$EVIDENCE/list-shared-again.txt"
grep -q "passbolt  $p-v5  https" "$EVIDENCE/list-shared-again.txt"

step "Change the shared key" "The v5 item's metadata is encrypted for a new shared key the reader does not have yet: foblet leaves the item out and counts it."
passbolt add-metadata-key > "$EVIDENCE/metadata-key.id"
passbolt use-metadata-key "$owner" "$(cat "$EVIDENCE/v5.id")" "$(cat "$EVIDENCE/metadata-key.id")"
next_refresh
next_refresh
box dev foblet status > "$EVIDENCE/status-no-key.txt" || true
grep -q 'could not be read and are left out: 1' "$EVIDENCE/status-no-key.txt"
save_list list-no-key
grep -q "passbolt  $p-v4  https" "$EVIDENCE/list-no-key.txt"
if grep -q "$p-v5" "$EVIDENCE/list-no-key.txt"; then echo "the unreadable item is still listed"; exit 1; fi

step "Receive the shared key" "The item did not change, but once the reader has the new shared key it is listed after the next refresh, with no restart."
passbolt grant-metadata-key "$reader" "$(cat "$EVIDENCE/metadata-key.id")"
next_refresh
next_refresh
save_list list-new-key
box dev foblet status > "$EVIDENCE/status-new-key.txt" || true
grep -q "passbolt  $p-v5  https" "$EVIDENCE/list-new-key.txt"
if grep -q 'could not be read' "$EVIDENCE/status-new-key.txt"; then echo "foblet still counts an unreadable item"; exit 1; fi

step "Keys cannot be fetched" "The v5 item changes while Passbolt fails to give out the shared keys: the refresh is reported as failed and both items stay listed; once Passbolt answers again, the next refresh works."
passbolt grant-metadata-key "$owner" "$(cat "$EVIDENCE/metadata-key.id")"
stub break "$relay" /metadata/keys.json
passbolt use-metadata-key "$owner" "$(cat "$EVIDENCE/v5.id")" "$(cat "$EVIDENCE/metadata-key.id")"
failed_and_kept() {
  box dev sh -c 'foblet status; foblet list; foblet status' > "$EVIDENCE/keys-fail.txt" || true
  [[ "$(grep -c 'PROBLEM: the last fetch failed: fetching from Passbolt' "$EVIDENCE/keys-fail.txt")" == 2 && "$(grep -c '^passbolt  verify' "$EVIDENCE/keys-fail.txt")" == 2 ]]
}
wait_for 30 failed_and_kept
stub break "$relay"
fetch_works() { box dev foblet status > "$EVIDENCE/status-keys-back.txt"; }
wait_for 30 fetch_works
save_list list-keys-back
test "$(grep -c '^passbolt ' "$EVIDENCE/list-keys-back.txt")" -eq 2
