# Describe a front login in a module file (hosts, login, type), and have foblet module add refuse a file that does not follow the rules.
# touches: internal/module/module.go
# covers: foblet module add
# expects: hosts are the host names behind the sign-in, with :port for a port other than 443, and one host can be in only one module (README.md:   `hosts`: the host names behind the sign-in. Add `:port` for a port other than 443. One host can be in only one module.) -> Add module with hosts, Refuse a host in two modules
# expects: login is the address or name of the entry that holds the sign-in's username and password (README.md:   `login`: the address or name of the entry that holds the sign-in's username and password.) -> Add module with hosts, Add module with a named login
# expects: type basic is an HTTP Basic login with every request that goes through the service socket to those hosts (README.md:   `type`: how the sign-in takes them. Only `basic`: as an HTTP Basic login, with every request that goes through the service socket to those hosts.) -> Send requests through the front login
# expects: a module file that is not valid TOML is refused with the module's name (internal/module/module.go: Parse) -> Refuse bad module files
# expects: a setting a module file does not know is refused by name (internal/module/module.go: Parse) -> Refuse bad module files
# expects: a module file with no [front] section is refused (internal/module/module.go: Parse) -> Refuse bad module files
# expects: a front login with no hosts is refused (internal/module/module.go: Parse) -> Refuse bad module files
# expects: a host that is not a host name such as jira.example.com is refused (internal/module/module.go: Parse, internal/module/module.go: ValidHost) -> Refuse bad host names
# expects: a host with a path or user part is refused because the parsed host differs from it (internal/module/module.go: ValidHost) -> Refuse bad host names
# expects: a host with no name before its port is refused (internal/module/module.go: ValidHost) -> Refuse bad host names
# expects: a host that ends in a colon is refused (internal/module/module.go: ValidHost) -> Refuse bad host names
# expects: a port that is not a number is refused (internal/module/module.go: ValidHost) -> Refuse bad ports
# expects: a port outside 1 to 65535 is refused (internal/module/module.go: ValidHost) -> Refuse bad ports
# expects: a port written with leading zeros is refused (internal/module/module.go: ValidHost) -> Refuse bad ports
# expects: a host is kept in lower case and without :443, and other ports are kept (internal/module/module.go: HostKey) -> Add module with hosts
# expects: a host listed twice in a module, in any case or with :443, is refused (internal/module/module.go: Parse, internal/module/module.go: HostKey) -> Refuse bad module files
# expects: a blank login is refused (internal/module/module.go: Parse) -> Refuse bad module files
# expects: a type other than basic, or none, is refused (internal/module/module.go: Parse) -> Refuse bad module files
# expects: a module that is installed skips files that are not .toml and folders (internal/module/module.go: Load) -> Add module with hosts
# expects: two modules that put a front login on one host are refused, and the second is not installed (internal/module/module.go: Load) -> Refuse a host in two modules
# expects: a module file that is added again replaces the installed file of its name, so it does not clash with itself (internal/module/module.go: Load) -> Add module again with more hosts
# expects: an installed file with a wrong name is refused with the folder's name (internal/module/module.go: Load) -> Refuse a badly named installed file
# expects: an installed file that does not parse is refused with the folder's name (internal/module/module.go: Load) -> Refuse a broken installed file
# expects: an installed file that is being replaced is not read, so a broken one can be repaired by adding it again (internal/module/module.go: Load) -> Repair a broken installed file
# expects: modules are listed in the order of their names (internal/module/module.go: Load) -> Add module with a named login
# expects: a modules folder that does not exist is not an error (internal/module/module.go: Load) -> Start box

p=verify-module-settings
dir=/etc/foblet/modules
gate=https://$p-gate.example.com
user=$p-user
pass=$p-pass
front=front-ms.example.com
frontb=front-ms-b.example.com

cleanup() { stub forget "$front" || true; stub forget "$frontb" || true; box rm || true; }

put() { printf '%s' "$2" | box put /dev/stdin "/root/$1.toml"; }
mod() { printf '[front]\nhosts = [%s]\nlogin = "%s"\ntype = "%s"\n' "$1" "$2" "${3:-basic}"; }
# refuse <file name> <body> <expected text>: module add refuses it and installs nothing
refuse() {
  put "$1" "$2"
  if box root foblet module add "/root/$1.toml" > "$EVIDENCE/refuse-$1.txt" 2>&1; then
    echo "module add took $1"
    exit 1
  fi
  grep -q -F -- "$3" "$EVIDENCE/refuse-$1.txt" || { cat "$EVIDENCE/refuse-$1.txt"; echo "expected: $3"; exit 1; }
  box root test ! -e "$dir/$1.toml"
}

step "Start box" "A fresh box boots and has no modules folder yet, and foblet module list works without one."
box up > /dev/null
box root test ! -e "$dir"
box dev foblet module list > "$EVIDENCE/list-empty.txt"
grep -q '^jira  *official' "$EVIDENCE/list-empty.txt"
printf '%s\n' "$pass" | box root foblet set "$gate" --username "$user" --secret-file - > /dev/null
printf '%s\n' "$pass" | box root foblet set "$p-gate-name" --username "$user" --secret-file - > /dev/null

step "Refuse bad module files" "foblet module add refuses a file that is not TOML, has an unknown setting, no front section, no hosts, a repeated host, a blank login or a wrong type, and installs none."
refuse "$p-toml" 'hosts = = =' "module \"$p-toml\":"
refuse "$p-unknown" "$(mod '"a.example.com"' "$gate")"$'\nextra = 1\n' 'unknown setting "front.extra"'
refuse "$p-nofront" $'# nothing here\n' 'a module file needs a [front] section'
refuse "$p-nohosts" "$(mod '' "$gate")" '[front] "hosts" needs at least one host name'
refuse "$p-twice" "$(mod '"A.example.com", "a.example.com:443"' "$gate")" "module \"$p-twice\" lists a.example.com twice"
refuse "$p-blank" "$(mod '"a.example.com"' '  ')" '[front] "login" must name the entry of the front login'
refuse "$p-bearer" "$(mod '"a.example.com"' "$gate" bearer)" '[front] "type" can only be "basic", got "bearer"'
refuse "$p-notype" $'[front]\nhosts = ["a.example.com"]\nlogin = "x"\n' '[front] "type" can only be "basic", got ""'

step "Refuse bad host names" "A host with a path, a user part, no name before its port, or a trailing colon is refused with the hint to use host names."
for host in 'a.example.com/path' 'user@a.example.com' ':8443' 'a.example.com:'; do
  n=$p-host-$(printf '%s' "$host" | md5sum | cut -c 1-6)
  refuse "$n" "$(mod "\"$host\"" "$gate")" "[front] \"hosts\" takes host names such as \"jira.example.com\", got \"$host\""
done

step "Refuse bad ports" "A port that is not a number, is 0 or above 65535, or has leading zeros is refused as a bad host."
for host in 'a.example.com:http' 'a.example.com:0' 'a.example.com:65536' 'a.example.com:0443' 'a.example.com:+443'; do
  n=$p-port-$(printf '%s' "$host" | md5sum | cut -c 1-6)
  refuse "$n" "$(mod "\"$host\"" "$gate")" "got \"$host\""
done

step "Add module with hosts" "A module with mixed-case and :443 hosts and another port is installed; foblet module list shows the hosts in lower case, without :443, and the port kept, beside the entry it logs in with."
box root sh -c "mkdir -p $dir && printf 'not a module\n' > $dir/notes.txt && mkdir $dir/folder.toml"
put "$p-a" "$(mod '"Front-MS.example.com", "front-ms-b.example.com:443", "front-ms-c.example.com:8443"' "$gate")"
box root foblet module add "/root/$p-a.toml"
box dev foblet module list > "$EVIDENCE/list-a.txt"
grep -q "^$p-a  *basic front login for front-ms.example.com, front-ms-b.example.com, front-ms-c.example.com:8443, with the entry $gate\$" "$EVIDENCE/list-a.txt"
box root cat "$dir/$p-a.toml" | grep -q -F 'hosts = ["Front-MS.example.com", "front-ms-b.example.com:443"'
box dev foblet status > "$EVIDENCE/status-a.txt"
grep -q -F "login entry $gate: loaded from store" "$EVIDENCE/status-a.txt"

step "Send requests through the front login" "A GET and a POST through the service socket to two hosts of the module, with no login headers, reach the host with the module's Basic login."
stub forget "$front"; stub forget "$frontb"
box dev curl -sS -f --unix-socket /run/foblet/api.sock http://$front/one > "$EVIDENCE/get.json"
box dev curl -sS -f -X POST --data x=1 --unix-socket /run/foblet/api.sock http://$frontb/two > "$EVIDENCE/post.json"
want="Basic $(printf '%s:%s' "$user" "$pass" | base64 -w0)"
stub requests "$front" > "$EVIDENCE/requests-front.json"
stub requests "$frontb" > "$EVIDENCE/requests-frontb.json"
grep -q -F "$want" "$EVIDENCE/requests-front.json"
grep -q -F "$want" "$EVIDENCE/requests-frontb.json"
jq -e '.method == "GET" and .path == "/one"' "$EVIDENCE/get.json" > /dev/null
jq -e '.method == "POST" and .path == "/two"' "$EVIDENCE/post.json" > /dev/null

step "Add module with a named login" "A module whose login is the name of an entry is installed; status shows it loaded from the store and module list prints both modules in the order of their names."
put "$p-n" "$(mod '"front-ms-n.example.com"' "$p-gate-name")"
box root foblet module add "/root/$p-n.toml"
box dev foblet status > "$EVIDENCE/status-n.txt"
grep -q -F "login entry $p-gate-name: loaded from store" "$EVIDENCE/status-n.txt"
box dev foblet module list > "$EVIDENCE/list-n.txt"
grep -n "^$p-" "$EVIDENCE/list-n.txt" | cut -d: -f2 | cut -d' ' -f1 > "$EVIDENCE/order.txt"
test "$(cat "$EVIDENCE/order.txt")" = "$(printf '%s\n%s' "$p-a" "$p-n")"

step "Refuse a host in two modules" "A second module on a host the first has, written in other case or with :443, is refused naming both modules, and is not installed."
refuse "$p-b" "$(mod '"FRONT-MS.example.com:443"' "$gate")" "the modules \"$p-a\" and \"$p-b\" both put a front login on $front"
refuse "$p-b" "$(mod '"front-ms-c.example.com:8443"' "$gate")" "both put a front login on front-ms-c.example.com:8443"

step "Add module again with more hosts" "The module added again with one more host is installed: its own earlier file is replaced, not a clash."
put "$p-a" "$(mod '"front-ms.example.com", "front-ms-b.example.com", "front-ms-c.example.com:8443", "front-ms-d.example.com"' "$gate")"
box root foblet module add "/root/$p-a.toml"
box dev foblet module list | grep -q "^$p-a  *basic front login for front-ms.example.com, front-ms-b.example.com, front-ms-c.example.com:8443, front-ms-d.example.com, with the entry"

step "Refuse a badly named installed file" "A file in the modules folder with an invalid name makes module add refuse, naming the folder."
box root sh -c "printf 'x' > $dir/Bad.toml"
put "$p-ok" "$(mod '"front-ms-ok.example.com"' "$gate")"
if box root foblet module add "/root/$p-ok.toml" > "$EVIDENCE/bad-name.txt" 2>&1; then exit 1; fi
grep -q -F "$dir: a module file is named <name>.toml" "$EVIDENCE/bad-name.txt"
box root rm "$dir/Bad.toml"
box root test ! -e "$dir/$p-ok.toml"

step "Refuse a broken installed file" "An installed file that does not parse makes module add refuse another file, naming the folder and the broken module."
box root sh -c "printf 'hosts = = =' > $dir/$p-broken.toml"
if box root foblet module add "/root/$p-ok.toml" > "$EVIDENCE/broken.txt" 2>&1; then exit 1; fi
grep -q -F "$dir: module \"$p-broken\":" "$EVIDENCE/broken.txt"
box root test ! -e "$dir/$p-ok.toml"

step "Repair a broken installed file" "Adding a good file under the broken file's name replaces it, and the other module can then be added."
put "$p-broken" "$(mod '"front-ms-fixed.example.com"' "$gate")"
box root foblet module add "/root/$p-broken.toml"
box root foblet module add "/root/$p-ok.toml"
box dev foblet module list > "$EVIDENCE/list-final.txt"
grep -q "^$p-broken  *basic front login for front-ms-fixed.example.com," "$EVIDENCE/list-final.txt"
grep -q "^$p-ok  *basic front login for front-ms-ok.example.com," "$EVIDENCE/list-final.txt"
