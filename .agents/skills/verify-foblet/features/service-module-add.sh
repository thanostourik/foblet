# Install a custom front-login module file with foblet module add, and have the running service read it.
# touches: internal/cli/module.go internal/module/module.go
# covers: foblet module add
# expects: a module file is installed into /etc/foblet/modules (README.md: ## `sudo foblet module add <file>`) -> Add module
# expects: add installs the file as <name>.toml in /etc/foblet/modules/ and tells the running service to read it (README.md:   Installs a custom module file into `/etc/foblet/modules/` and tells the running service to read it. The file is named `<name>.toml`, and its name is the module's name, which can't be the name of an official module. Today a module file describes one thing, a front login: a sign-in in front of some services, such as a company's sign-in proxy, that takes a username and password of its own with every request.; internal/cli/module.go: addModule, internal/module/module.go: Path) -> Add module
# expects: a module file's name is the module's name, which is taken from the file's own name wherever the file is (internal/module/module.go: NameOf) -> Add module
# expects: a file not named <name>.toml, or with upper case letters or other characters in the name, is refused (internal/module/module.go: NameOf, internal/module/module.go: ValidName) -> Refuse bad file names
# expects: a name of lower case letters, digits, - and _ is accepted (internal/module/module.go: ValidName) -> Accept odd names
# expects: the name of an official module is refused (README.md:   Installs a custom module file into `/etc/foblet/modules/` and tells the running service to read it. The file is named `<name>.toml`, and its name is the module's name, which can't be the name of an official module. Today a module file describes one thing, a front login: a sign-in in front of some services, such as a company's sign-in proxy, that takes a username and password of its own with every request.; internal/cli/module.go: addModule, internal/module/module.go: IsOfficial) -> Refuse bad file names
# expects: add refuses a user who is not root (internal/cli/module.go: addModule) -> Refuse bad calls
# expects: add of a file that cannot be read says so and installs nothing (internal/cli/module.go: addModule) -> Refuse bad calls
# expects: module with no word prints the usage (internal/cli/module.go: modules) -> Refuse bad calls
# expects: add with no file or with two files prints the usage (internal/cli/module.go: modules) -> Refuse bad calls
# expects: add makes the modules folder readable by the service whatever umask root has (internal/cli/module.go: addModule) -> Add module
# expects: the front login takes the request's Authorization header, so a login that needs it on a front host is refused (README.md:   The front login takes the request's `Authorization` header, so a service behind it must log in another way, for example with a session cookie. foblet refuses a request that would need the header twice. Running the command again with the same file changes nothing. To change a module, edit the file and add it again.) -> Refuse the header twice
# expects: running add again with the same file changes nothing (README.md:   The front login takes the request's `Authorization` header, so a service behind it must log in another way, for example with a session cookie. foblet refuses a request that would need the header twice. Running the command again with the same file changes nothing. To change a module, edit the file and add it again.) -> Add again
# expects: to change a module, the edited file is added again and the service reads the change (README.md:   The front login takes the request's `Authorization` header, so a service behind it must log in another way, for example with a session cookie. foblet refuses a request that would need the header twice. Running the command again with the same file changes nothing. To change a module, edit the file and add it again.; internal/cli/module.go: addModule) -> Edit and add again

p=verify-module-add
dir=/etc/foblet/modules
gate=https://$p-gate.example.com
front=front-ma.example.com

cleanup() { stub forget "$front" || true; box rm || true; }

body() { printf '[front]\nhosts = ["%s"]\nlogin = "%s"\ntype = "basic"\n' "$1" "$2"; }
put() { printf '%s' "$2" | box put /dev/stdin "$1"; }
# refused <path> <expected text>: module add of that file is refused
refused() {
  if box root foblet module add "$1" > "$EVIDENCE/refused.txt" 2>&1; then
    echo "module add took $1"
    exit 1
  fi
  grep -q -F -- "$2" "$EVIDENCE/refused.txt" || { cat "$EVIDENCE/refused.txt"; echo "expected: $2"; exit 1; }
}

api() { local out; out=$(box dev curl -sS -w '\n%{http_code}' --unix-socket /run/foblet/api.sock "$@"); printf '%s\n' "${out%$'\n'*}" > "$EVIDENCE/api-body.txt"; printf '%s' "${out##*$'\n'}"; }

step "Start box" "A fresh box boots with foblet installed and a login entry for the front login."
box up > /dev/null
printf 'verify-module-add-pass\n' | box root foblet set "$gate" --username verify-module-add-user --secret-file - > /dev/null
box dev foblet status > "$EVIDENCE/status-0.txt"
grep -q -F 'no custom modules' "$EVIDENCE/status-0.txt"

step "Refuse bad file names" "A file that is not .toml, has upper case letters or another character, an empty name, or an official module's name is refused, and nothing is installed."
good=$(body "$front" "$gate")
put "/root/$p.txt" "$good"
put /root/Upper.toml "$good"
put "/root/$p with space.toml" "$good"
put /root/.toml "$good"
put /root/jira.toml "$good"
refused "/root/$p.txt" "a module file is named <name>.toml, with lower case letters, digits, - and _ in the name, got \"$p.txt\""
refused /root/Upper.toml 'got "Upper.toml"'
refused "/root/$p with space.toml" "got \"$p with space.toml\""
refused /root/.toml 'got ".toml"'
refused /root/jira.toml '"jira" is the name of an official module, built into foblet: give the file another name'
box root test ! -e "$dir/jira.toml"
test "$(box root sh -c "ls $dir 2> /dev/null | wc -l")" -eq 0

step "Refuse bad calls" "module with no word, add with no file or two files print the usage; add of a missing file says so; the configured user is refused with a hint to use sudo; nothing is installed."
if box root foblet module > "$EVIDENCE/usage-none.txt" 2>&1; then exit 1; fi
grep -q 'usage: sudo foblet module add <file>' "$EVIDENCE/usage-none.txt"
grep -q 'sudo foblet module rm <name>' "$EVIDENCE/usage-none.txt"
grep -q 'foblet module list' "$EVIDENCE/usage-none.txt"
refused_usage() { if box root foblet module "$@" > "$EVIDENCE/usage.txt" 2>&1; then exit 1; fi; grep -q 'usage: sudo foblet module add <file>' "$EVIDENCE/usage.txt"; }
refused_usage add
refused_usage add /root/a.toml /root/b.toml
refused /root/verify-module-add-missing.toml 'open /root/verify-module-add-missing.toml: no such file or directory'
put "/root/$p.toml" "$good"
if box dev foblet module add "/root/$p.toml" > "$EVIDENCE/dev.txt" 2>&1; then exit 1; fi
grep -q -F '"foblet module add" changes the machine: run it with sudo' "$EVIDENCE/dev.txt"
test "$(box root sh -c "ls $dir 2> /dev/null | wc -l")" -eq 0

step "Add module" "With a restrictive umask, module add of a file from a subfolder installs it as <name>.toml, unchanged, in a 755 folder with a 644 file, and the running service shows the module with its login entry."
box root mkdir -p /root/sub
put "/root/sub/$p.toml" "$good"
box root sh -c "umask 077; foblet module add /root/sub/$p.toml"
box root cat "$dir/$p.toml" > "$EVIDENCE/installed.toml"
cmp "$EVIDENCE/installed.toml" <(printf '%s' "$good")
test "$(box root stat -c '%a' "$dir")" = 755
test "$(box root stat -c '%a' "$dir/$p.toml")" = 644
box dev foblet status > "$EVIDENCE/status-1.txt"
grep -q -F "$p front login" "$EVIDENCE/status-1.txt"
grep -q -F "front login for $front" "$EVIDENCE/status-1.txt"
grep -q -F "login entry $gate: loaded from store" "$EVIDENCE/status-1.txt"
box dev foblet module list | grep -q "^$p  *basic front login for $front, with the entry $gate\$"

step "Refuse the header twice" "A request through the service socket to the front host that names the basic login is refused with 400, because both would take the Authorization header; with no login headers the front login alone is sent."
code=$(api -H 'Foblet-Login: basic' -H "Foblet-Address: https://$front" "http://$front/x"); cp "$EVIDENCE/api-body.txt" "$EVIDENCE/twice.txt"
test "$code" = 400
grep -q -F "the module \"$p\" puts a front login on $front, which takes the Authorization header, so the login \"basic\" cannot be used there" "$EVIDENCE/twice.txt"
code=$(api -H 'Foblet-Login: bearer' -H "Foblet-Address: https://$front" "http://$front/x")
test "$code" = 400
stub forget "$front"
box dev curl -sS -f --unix-socket /run/foblet/api.sock "http://$front/x" > "$EVIDENCE/alone.json"
jq -e '.path == "/x"' "$EVIDENCE/alone.json" > /dev/null

step "Add again" "The same file added again leaves the installed file, its modification time and the service's status as they were."
before=$(box root stat -c '%y %s' "$dir/$p.toml")
box root foblet module add "/root/sub/$p.toml"
test "$(box root stat -c '%y %s' "$dir/$p.toml")" = "$before"
box root cat "$dir/$p.toml" | cmp - "$EVIDENCE/installed.toml"
box dev foblet status > "$EVIDENCE/status-2.txt"
diff <(grep -v 'fetched' "$EVIDENCE/status-1.txt") <(grep -v 'fetched' "$EVIDENCE/status-2.txt")
test "$(box dev foblet module list | grep -c "^$p ")" -eq 1

step "Edit and add again" "After the file is edited to another host, adding it again replaces the installed file and the service shows the new host and no longer the old one."
put "/root/sub/$p.toml" "$(body front-ma-2.example.com "$gate")"
box root foblet module add "/root/sub/$p.toml"
box root grep -q 'front-ma-2.example.com' "$dir/$p.toml"
box dev foblet status > "$EVIDENCE/status-3.txt"
grep -q -F 'front login for front-ma-2.example.com' "$EVIDENCE/status-3.txt"
if grep -q -F "front login for $front" "$EVIDENCE/status-3.txt"; then exit 1; fi

step "Accept odd names" "Names of digits, - and _ such as 9-lives_x are accepted by module add."
put /root/9-lives_x.toml "$(body front-ma-3.example.com "$gate")"
box root foblet module add /root/9-lives_x.toml
box dev foblet module list | grep -q '^9-lives_x  *basic front login for front-ma-3.example.com'
