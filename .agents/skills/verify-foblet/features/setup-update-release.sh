# Run foblet update against a newer release, which installs it only when every check passes, and changes nothing otherwise.
# touches: internal/cli/update.go
# covers: foblet update
# expects: update checks the signature of SHA256SUMS with the public key built into the installed foblet (README.md:   the signature of `SHA256SUMS`, with the public key built into the installed foblet; internal/cli/update.go: fetchProgram) -> Bad signature
# expects: update checks the program's checksum in SHA256SUMS (README.md:   the program's checksum in `SHA256SUMS`; internal/cli/update.go: fetchProgram, listedIn) -> Bad checksum
# expects: update refuses a program whose name SHA256SUMS does not list (internal/cli/update.go: listedIn) -> Program not listed
# expects: update checks that the program runs here and says it is the version of the release (README.md:   that the program runs here and says it is the version of the release.; internal/cli/update.go: installProgram) -> Program does not run, Program says another version
# expects: update runs the new program's install, which puts it in place and restarts the service, and prints that foblet updated (README.md:   Then it runs the new program's `install`, which puts it in place and restarts the service, and prints `foblet updated from v0.1.0 to v0.2.0`. With a sealed store, run `sudo foblet unlock` after it. If any check fails, it says which one and changes nothing: the installed foblet keeps running. When foblet is already the latest, it prints nothing and changes nothing. A release older than the installed foblet is never installed.; internal/cli/update.go: update, installProgram) -> Install replaces foblet
# expects: when a check fails update says which one and changes nothing, and the installed foblet keeps running (README.md:   Then it runs the new program's `install`, which puts it in place and restarts the service, and prints `foblet updated from v0.1.0 to v0.2.0`. With a sealed store, run `sudo foblet unlock` after it. If any check fails, it says which one and changes nothing: the installed foblet keeps running. When foblet is already the latest, it prints nothing and changes nothing. A release older than the installed foblet is never installed.; internal/cli/update.go: refused) -> Missing files, Download fails, Bad signature, Bad checksum, Program not listed, Program does not run, Program says another version
# expects: update refuses a release that lacks SHA256SUMS, SHA256SUMS.sig or the program (internal/cli/update.go: fetchProgram, download) -> Missing files
# expects: update says when a file of the release cannot be downloaded, by status or by connection (internal/cli/update.go: download) -> Download fails
# expects: update refuses a program that does not run on this machine (internal/cli/update.go: installProgram) -> Program does not run
# expects: update refuses a program that says it is another version than the release (internal/cli/update.go: installProgram) -> Program says another version
# expects: update says foblet was not replaced when the new program's install fails before replacing it (internal/cli/update.go: installProgram) -> Install fails early
# expects: update says how to finish when the new program's install fails after replacing foblet (internal/cli/update.go: installProgram) -> Install fails late
# expects: update leaves no staging folder behind (internal/cli/update.go: installProgram) -> Install replaces foblet, Install fails late

cleanup() {
  release clear > /dev/null 2>&1 || true
  box rm || true
}

installed_sum() { box root sha256sum /usr/local/bin/foblet | cut -d' ' -f1; }
box_ip() { docker inspect -f "{{(index .NetworkSettings.Networks \"$VERIFY_NETWORK\").IPAddress}}" "$(box name)"; }
# the files the stub serves as the box's latest release
folder() { echo "$VERIFY_RUN_DIR/data/github/$(box_ip)"; }
# SHA256SUMS lists only the program and is signed with the run's release key again
resign() {
  local files
  files=$(folder)/files
  printf '%s  foblet-linux-amd64\n' "$(sha256sum "$files/foblet-linux-amd64" | cut -d' ' -f1)" > "$files/SHA256SUMS"
  openssl pkeyutl -sign -inkey "$(release-key)/private.pem" -rawin -in "$files/SHA256SUMS" -out "$files/SHA256SUMS.sig"
}
step "Start box" "A fresh box has a dev foblet."
box up > /dev/null
test "$(box dev foblet version)" = dev
box dev foblet status > "$EVIDENCE/status-start.txt"
grep -q '^user ' "$EVIDENCE/status-start.txt"
original=$(installed_sum)

step "Missing files" "A release without SHA256SUMS, SHA256SUMS.sig or the program is refused, naming the missing file; nothing changes."
for asset in SHA256SUMS SHA256SUMS.sig foblet-linux-amd64; do
  release publish v0.1.0 --without "$asset"
  if box root foblet update > "$EVIDENCE/missing-$asset.txt" 2>&1; then echo "update accepted a release without $asset"; exit 1; fi
  grep -q -x "foblet: v0.1.0: the release has no file $asset. Nothing was changed" "$EVIDENCE/missing-$asset.txt"
  test "$(installed_sum)" = "$original"
done
test "$(box dev foblet version)" = dev

step "Download fails" "A listed file the host answers 404 for, or whose address cannot be reached, is refused as a failed download; nothing changes."
release publish v0.1.0
rm "$(folder)/files/SHA256SUMS"
if box root foblet update > "$EVIDENCE/download-404.txt" 2>&1; then exit 1; fi
grep -q -x "foblet: v0.1.0: downloading SHA256SUMS: 404 Not Found. Nothing was changed" "$EVIDENCE/download-404.txt"
release publish v0.1.0
rm "$(folder)/files/foblet-linux-amd64"
if box root foblet update > "$EVIDENCE/download-program-404.txt" 2>&1; then exit 1; fi
grep -q -x "foblet: v0.1.0: downloading foblet-linux-amd64: 404 Not Found. Nothing was changed" "$EVIDENCE/download-program-404.txt"
release publish v0.1.0
jq -c '(.assets[] | select(.name == "SHA256SUMS.sig") | .browser_download_url) = "https://127.0.0.1:1/SHA256SUMS.sig"' "$(folder)/latest.json" > "$EVIDENCE/latest-unreachable.json"
cp "$EVIDENCE/latest-unreachable.json" "$(folder)/latest.json"
if box root foblet update > "$EVIDENCE/download-down.txt" 2>&1; then exit 1; fi
grep -q "foblet: v0.1.0: downloading SHA256SUMS.sig: Get " "$EVIDENCE/download-down.txt"
grep -q "Nothing was changed" "$EVIDENCE/download-down.txt"
test "$(installed_sum)" = "$original"

step "Bad signature" "A SHA256SUMS signed with another key is refused, naming the signature; nothing changes."
release publish v0.1.0 --bad-signature
if box root foblet update > "$EVIDENCE/bad-signature.txt" 2>&1; then exit 1; fi
grep -q -x "foblet: v0.1.0: the signature of SHA256SUMS does not match foblet's release key. Nothing was changed" "$EVIDENCE/bad-signature.txt"
test "$(installed_sum)" = "$original"

step "Bad checksum" "A program whose checksum differs from SHA256SUMS is refused, naming the checksum; nothing changes."
release publish v0.1.0 --bad-checksum
if box root foblet update > "$EVIDENCE/bad-checksum.txt" 2>&1; then exit 1; fi
grep -q -x "foblet: v0.1.0: foblet-linux-amd64 does not match its checksum in SHA256SUMS. Nothing was changed" "$EVIDENCE/bad-checksum.txt"
test "$(installed_sum)" = "$original"

step "Program not listed" "A signed SHA256SUMS that has no line for the program is refused as a checksum mismatch; nothing changes."
release publish v0.1.0
printf '%s  foblet-linux-arm64\n' "$(printf 'arm64' | sha256sum | cut -d' ' -f1)" > "$(folder)/files/SHA256SUMS"
openssl pkeyutl -sign -inkey "$(release-key)/private.pem" -rawin -in "$(folder)/files/SHA256SUMS" -out "$(folder)/files/SHA256SUMS.sig"
if box root foblet update > "$EVIDENCE/not-listed.txt" 2>&1; then exit 1; fi
grep -q -x "foblet: v0.1.0: foblet-linux-amd64 does not match its checksum in SHA256SUMS. Nothing was changed" "$EVIDENCE/not-listed.txt"
test "$(installed_sum)" = "$original"

step "Program does not run" "A signed, listed program that fails when run is refused as one that does not run here; nothing changes."
release publish v0.1.0
printf '#!/bin/sh\nexit 3\n' > "$(folder)/files/foblet-linux-amd64"
resign
if box root foblet update > "$EVIDENCE/does-not-run.txt" 2>&1; then exit 1; fi
grep -q "foblet: v0.1.0: the program does not run on this machine: exit status 3. Nothing was changed" "$EVIDENCE/does-not-run.txt"
test "$(installed_sum)" = "$original"

step "Program says another version" "A program that says v0.2.0 in a release tagged v0.1.0 is refused, naming the version it says; nothing changes."
release publish v0.1.0 --says v0.2.0
if box root foblet update > "$EVIDENCE/other-version.txt" 2>&1; then exit 1; fi
grep -q -x 'foblet: v0.1.0: the program says it is version "v0.2.0". Nothing was changed' "$EVIDENCE/other-version.txt"
test "$(installed_sum)" = "$original"
test "$(box dev foblet version)" = dev

step "Install fails early" "When the config file is one the new program refuses, its install fails before replacing foblet and update says foblet was not replaced."
release publish v0.1.0
box root cp /etc/foblet/foblet.toml /root/foblet.toml.good
printf 'user = "verify-release-nosuch"\n' | box root sh -c 'cat > /etc/foblet/foblet.toml'
if box root foblet update > "$EVIDENCE/install-early.txt" 2>&1; then exit 1; fi
grep -q 'user "verify-release-nosuch" does not exist on this machine' "$EVIDENCE/install-early.txt"
grep -q 'foblet install: exit status 1. foblet was not replaced' "$EVIDENCE/install-early.txt"
test "$(installed_sum)" = "$original"
box root sh -c 'cat /root/foblet.toml.good > /etc/foblet/foblet.toml'

step "Install replaces foblet" "With every check passed, update installs the release, restarts the service and prints the update line; no staging folder is left."
pid_before=$(box root systemctl show -p MainPID --value foblet.service)
release publish v0.1.0
box root foblet update | tee "$EVIDENCE/updated.txt"
grep -q -x "foblet updated from dev to v0.1.0" "$EVIDENCE/updated.txt"
test "$(box dev foblet version)" = v0.1.0
test "$(installed_sum)" = "$(sha256sum "$(folder)/files/foblet-linux-amd64" | cut -d' ' -f1)"
box root systemctl is-active foblet.service | grep -q -x active
pid_after=$(box root systemctl show -p MainPID --value foblet.service)
test "$pid_after" != 0
test "$pid_after" != "$pid_before"
box dev foblet list > /dev/null
box root ls -A /usr/local/bin > "$EVIDENCE/bin-after.txt"
test "$(cat "$EVIDENCE/bin-after.txt")" = foblet

step "Install fails late" "When the new program's install fails after it replaced foblet, update says how to finish, and the new foblet is in place."
release publish v0.2.0
box root sh -c 'rm /etc/systemd/system/foblet.service && mkdir /etc/systemd/system/foblet.service'
if box root foblet update > "$EVIDENCE/install-late.txt" 2>&1; then exit 1; fi
grep -q 'Once it is fixed, run "sudo foblet install", then "sudo systemctl restart foblet"' "$EVIDENCE/install-late.txt"
test "$(box dev foblet version)" = v0.2.0
test "$(installed_sum)" = "$(sha256sum "$(folder)/files/foblet-linux-amd64" | cut -d' ' -f1)"
box root ls -A /usr/local/bin > "$EVIDENCE/bin-late.txt"
test "$(cat "$EVIDENCE/bin-late.txt")" = foblet
