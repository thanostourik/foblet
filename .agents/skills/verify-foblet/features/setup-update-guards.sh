# Check the version of foblet and run foblet update, which refuses wrong calls and never installs a release that is not newer.
# touches: internal/cli/update.go
# covers: foblet update, foblet version
# expects: a build of your own says dev as its version, and update replaces it with the latest release (README.md:   A build of your own says `dev` as its version, and `sudo foblet update` replaces it with the latest release.) -> Start box, Replace dev
# expects: update asks for the latest release and installs it, as the update command of the README (README.md: ## `sudo foblet update`) -> Replace dev
# expects: update asks GitHub for the latest release, and installs it only when it is newer than the installed foblet (README.md:   Asks GitHub for the latest release. When it is newer than the installed foblet, it downloads `SHA256SUMS`, `SHA256SUMS.sig` and the program for this machine, and checks, in this order:) -> Replace dev, Newer than a candidate, Numbers compare as numbers
# expects: nothing updates foblet by itself (README.md:   Nothing updates foblet by itself. Run this by hand when you want a new version.) -> Start box
# expects: version is a command of foblet (README.md: ## `foblet version`) -> Start box
# expects: version prints the version of this foblet, such as v0.1.0, or dev for a build of your own (README.md:   Prints the version of this foblet, such as `v0.1.0`, or `dev` for a build of your own.; internal/cli/update.go: showVersion) -> Start box, Replace dev
# expects: version with an argument prints its usage (internal/cli/update.go: showVersion) -> Start box
# expects: update with an argument prints its usage (internal/cli/update.go: update) -> Refuse bad calls
# expects: update refuses a user who is not root (internal/cli/update.go: update) -> Refuse bad calls
# expects: update refuses a foblet built without a release key (internal/cli/update.go: releaseKey) -> Refuse a bad release key
# expects: update refuses a foblet whose release key is broken (internal/cli/update.go: releaseKey) -> Refuse a bad release key
# expects: update refuses a foblet whose release key is not an Ed25519 key (internal/cli/update.go: releaseKey) -> Refuse a bad release key
# expects: update refuses a foblet that is not the installed copy (internal/cli/update.go: update, runningInstalledCopy) -> Refuse another copy
# expects: update says when GitHub answers with an error status (internal/cli/update.go: latestRelease) -> GitHub errors
# expects: update says when GitHub cannot be reached (internal/cli/update.go: latestRelease) -> GitHub errors
# expects: update says when the answer of GitHub is not a release (internal/cli/update.go: latestRelease) -> GitHub errors
# expects: update refuses a latest release whose tag is not a version (internal/cli/update.go: update, parseVersion) -> Unknown tag
# expects: update installs a release candidate over dev and says so (internal/cli/update.go: update, parseVersion) -> Replace dev
# expects: update prints nothing and changes nothing when the latest release is the installed version (internal/cli/update.go: update, compareVersions) -> Nothing to update
# expects: update prints nothing and changes nothing when the latest release is older than the installed foblet (internal/cli/update.go: update, compareVersions) -> Nothing to update, Release beats candidate, Numbers compare as numbers
# expects: a release is newer than its own release candidates (internal/cli/update.go: parseVersion, compareVersions) -> Newer than a candidate
# expects: version numbers compare as numbers, so v0.10.0 is newer than v0.9.0 (internal/cli/update.go: compareVersions) -> Numbers compare as numbers

cleanup() {
  release clear > /dev/null 2>&1 || true
  rm -rf "${keydir:-}"
  box rm || true
}

installed_sum() { box root sha256sum /usr/local/bin/foblet | cut -d' ' -f1; }
box_ip() { docker inspect -f "{{(index .NetworkSettings.Networks \"$VERIFY_NETWORK\").IPAddress}}" "$(box name)"; }
github_calls() { stub requests api.github.com | jq --arg ip "$(box_ip)" '[.[] | select(.from == $ip)] | length'; }

# update prints nothing and changes nothing
silent_update() {
  local name=$1 before
  before=$(installed_sum)
  box root foblet update > "$EVIDENCE/$name.txt" 2>&1
  test ! -s "$EVIDENCE/$name.txt"
  test "$(installed_sum)" = "$before"
}
# update replaces foblet: $1 evidence name, $2 old version, $3 new version
updates() {
  local name=$1 from=$2 to=$3
  box root foblet update > "$EVIDENCE/$name.txt" 2>&1
  grep -q -x "foblet updated from $from to $to" "$EVIDENCE/$name.txt"
  test "$(box dev foblet version)" = "$to"
}
refuses() {
  local name=$1 expected=$2
  shift 2
  if "$@" > "$EVIDENCE/$name.txt" 2>&1; then echo "$name: the command succeeded"; exit 1; fi
  grep -q -F -- "$expected" "$EVIDENCE/$name.txt"
}

step "Start box" "A fresh box says dev as its version, refuses an argument to version, and nothing in it updates foblet by itself."
box up > /dev/null
test "$(box dev foblet version)" = dev
refuses version-args "usage: foblet version" box dev foblet version extra
calls_before=$(github_calls)
box root systemctl list-timers --all --no-legend > "$EVIDENCE/timers.txt"
if grep -qi foblet "$EVIDENCE/timers.txt"; then echo "a timer mentions foblet"; exit 1; fi
box root sh -c 'grep -rli foblet /etc/cron* /var/spool/cron 2> /dev/null || true' > "$EVIDENCE/cron.txt"
test ! -s "$EVIDENCE/cron.txt"
box root systemctl list-unit-files --no-legend 'foblet*' | cut -d' ' -f1 > "$EVIDENCE/units.txt"
grep -q -x foblet.service "$EVIDENCE/units.txt"
test "$(wc -l < "$EVIDENCE/units.txt")" -eq 1
test "$(github_calls)" = "$calls_before"

step "Refuse bad calls" "update with an argument prints its usage, and update run by the configured user is refused with a hint to use sudo."
refuses update-args "usage: sudo foblet update" box root foblet update extra
refuses update-dev '"foblet update" changes the machine: run it with sudo' box dev foblet update

step "Refuse a bad release key" "A foblet built with no release key, a broken one or one that is not Ed25519 refuses update and says why."
keydir=$(mktemp -d)
for mode in empty broken rsa; do key-build "$mode" "$keydir/$mode/foblet" & done
wait
for mode in empty broken rsa; do
  test -x "$keydir/$mode/foblet"
  box put "$keydir/$mode/foblet" "/root/foblet-$mode"
  box root chmod 755 "/root/foblet-$mode"
done
refuses key-empty "this foblet was built without a release key, so it cannot check a release" box root /root/foblet-empty update
refuses key-broken "the release key built into foblet is broken" box root /root/foblet-broken update
refuses key-rsa "the release key built into foblet is not an Ed25519 key" box root /root/foblet-rsa update

step "Refuse another copy" "update run from a copy of foblet that is not /usr/local/bin/foblet is refused with a hint to install first."
refuses other-copy "update replaces an installed foblet: install foblet first, or run sudo /usr/local/bin/foblet update" box root /opt/foblet/foblet update

step "GitHub errors" "update says so when GitHub answers 404, cannot be reached, or answers something that is not a release; nothing is installed."
before=$(installed_sum)
release clear
refuses github-404 "asking GitHub for the latest release: 404 Not Found" box root foblet update
box root sh -c 'echo "127.0.0.1 api.github.com" >> /etc/hosts'
refuses github-down "asking GitHub for the latest release: Get" box root foblet update
grep -q "connection refused" "$EVIDENCE/github-down.txt"
box root sh -c 'grep -v api.github.com /etc/hosts > /tmp/hosts.new; cat /tmp/hosts.new > /etc/hosts'
folder=$VERIFY_RUN_DIR/data/github/$(box_ip)
mkdir -p "$folder"
echo 'this is not json' > "$folder/latest.json"
refuses github-garbage "invalid character" box root foblet update
test "$(installed_sum)" = "$before"

step "Unknown tag" "update refuses a latest release whose tag is not a version, and says which tag."
before=$(installed_sum)
release publish banana --says v0.2.0-rc.1
refuses tag-banana 'the latest release has a version foblet does not understand: "banana"' box root foblet update
release publish v1.2 --says v0.2.0-rc.1
refuses tag-short 'the latest release has a version foblet does not understand: "v1.2"' box root foblet update
test "$(installed_sum)" = "$before"

step "Replace dev" "update replaces a dev build with the latest release, a release candidate, and version then prints its tag."
release publish v0.2.0-rc.1
updates update-rc dev v0.2.0-rc.1

step "Nothing to update" "With the latest release equal to the installed version, or older, update prints nothing and changes nothing."
release publish v0.2.0-rc.1
silent_update same
release publish v0.1.9 --says v0.2.0-rc.1
silent_update older
release publish v0.2.0-rc.0 --says v0.2.0-rc.1
silent_update older-candidate
test "$(box dev foblet version)" = v0.2.0-rc.1

step "Newer than a candidate" "A release v0.2.0 is newer than the installed v0.2.0-rc.1, so update installs it."
release publish v0.2.0
updates update-release v0.2.0-rc.1 v0.2.0

step "Release beats candidate" "A release candidate v0.2.0-rc.2 is older than the installed v0.2.0, so update prints nothing and changes nothing."
release publish v0.2.0-rc.2 --says v0.2.0
silent_update rc-after-release
test "$(box dev foblet version)" = v0.2.0

step "Numbers compare as numbers" "v0.10.0 is newer than v0.2.0 and installs; then v0.9.0 is older than v0.10.0 and prints nothing."
release publish v0.10.0
updates update-ten v0.2.0 v0.10.0
release publish v0.9.0 --says v0.10.0
silent_update nine
test "$(box dev foblet version)" = v0.10.0
