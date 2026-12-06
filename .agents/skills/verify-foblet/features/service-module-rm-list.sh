# Remove a custom module with foblet module rm, and list the official and custom modules with foblet module list.
# touches: internal/cli/module.go internal/module/module.go
# covers: foblet module rm, foblet module list
# expects: rm removes a custom module (README.md: ## `sudo foblet module rm <name>`) -> Remove module
# expects: rm removes the custom module with that name, and tells the running service (README.md:   Removes the custom module with that name, and tells the running service.; module.go: removeModule) -> Remove module
# expects: module list prints each module (README.md: ## `foblet module list`) -> List modules
# expects: list prints each official and custom module with what it does (README.md:   Prints each official and custom module with what it does.; module.go: listModules) -> Official only, List modules
# expects: list prints the official modules first, each with its summary (module.go: listModules) -> Official only, List modules
# expects: list prints each custom module with its type, hosts and login entry, in the order of their names (module.go: listModules) -> List modules, After remove
# expects: list refuses with the error when a module file cannot be read (module.go: listModules) -> List with a broken file
# expects: rm refuses a user who is not root (module.go: removeModule) -> Refuse non-root
# expects: rm of a name that is not a valid module name says there is no such module (module.go: removeModule) -> Remove unknown
# expects: rm of a valid name with no module file says there is no such module (module.go: removeModule) -> Remove unknown
# expects: module with no subcommand prints its usage (module.go: modules) -> Usage
# expects: module with a subcommand or arguments it does not know prints its usage (module.go: modules) -> Usage

a=verify-service-module-rm-list-a
b=verify-service-module-rm-list-b
front_a=front-a-service-module-rm-list.example.com
front_b=front-b-service-module-rm-list.example.com

module_file() { printf '[front]\nhosts = ["%s"]\nlogin = "https://%s/auth-gate"\ntype = "basic"\n' "$2" "$2" | box put /dev/stdin "/root/$1.toml"; }

step "Official only" "On a fresh box foblet module list prints the official jira module with its summary and no custom module."
box up > /dev/null
box dev foblet module list > "$EVIDENCE/list-empty.txt"
test "$(wc -l < "$EVIDENCE/list-empty.txt")" -eq 1
grep -q -x 'jira         official, "foblet jira": a session login on self-hosted Jira, the email and API token on Jira Cloud' "$EVIDENCE/list-empty.txt"

step "List modules" "After adding two custom modules, list prints jira first, then both modules by name with type, hosts and login entry; status shows both."
module_file "$b" "$front_b"
module_file "$a" "$front_a"
box root foblet module add "/root/$b.toml"
box root foblet module add "/root/$a.toml"
box dev foblet module list > "$EVIDENCE/list.txt"
test "$(wc -l < "$EVIDENCE/list.txt")" -eq 3
sed -n 1p "$EVIDENCE/list.txt" | grep -q '^jira         official, '
sed -n 2p "$EVIDENCE/list.txt" | grep -q -x "$a basic front login for $front_a, with the entry https://$front_a/auth-gate"
sed -n 3p "$EVIDENCE/list.txt" | grep -q -x "$b basic front login for $front_b, with the entry https://$front_b/auth-gate"
box dev foblet status > "$EVIDENCE/status-before.txt" || true
grep -q -F "front login for $front_a" "$EVIDENCE/status-before.txt"
grep -q -F "front login for $front_b" "$EVIDENCE/status-before.txt"

step "Refuse non-root" "foblet module rm run by the configured user is refused with a hint to use sudo, and the module stays."
if box dev foblet module rm "$a" > "$EVIDENCE/rm-dev.txt" 2>&1; then exit 1; fi
grep -q '"foblet module rm" changes the machine: run it with sudo' "$EVIDENCE/rm-dev.txt"
box root test -f "/etc/foblet/modules/$a.toml"
box dev foblet module list | grep -q "^$a "

step "Remove module" "foblet module rm removes the first module's file and prints nothing, and the running service stops listing it."
box root foblet module rm "$a" > "$EVIDENCE/rm.txt"
test ! -s "$EVIDENCE/rm.txt"
box root test ! -e "/etc/foblet/modules/$a.toml"
box dev foblet status > "$EVIDENCE/status-after.txt" || true
grep -q -F "front login for $front_b" "$EVIDENCE/status-after.txt"
if grep -q -F "$front_a" "$EVIDENCE/status-after.txt"; then echo "the service still lists $a"; exit 1; fi

step "After remove" "list now prints jira and only the second module."
box dev foblet module list > "$EVIDENCE/list-after.txt"
test "$(wc -l < "$EVIDENCE/list-after.txt")" -eq 2
sed -n 2p "$EVIDENCE/list-after.txt" | grep -q "^$b basic front login for $front_b"
if grep -q "^$a " "$EVIDENCE/list-after.txt"; then exit 1; fi

step "Remove unknown" "rm of a name that is not valid, and of a valid name with no module, both fail with \"no custom module\"; the other module stays."
if box root foblet module rm 'Bad/Name' > "$EVIDENCE/rm-invalid.txt" 2>&1; then exit 1; fi
grep -q 'no custom module "Bad/Name"' "$EVIDENCE/rm-invalid.txt"
if box root foblet module rm "$a" > "$EVIDENCE/rm-again.txt" 2>&1; then exit 1; fi
grep -q "no custom module \"$a\"" "$EVIDENCE/rm-again.txt"
box root test -f "/etc/foblet/modules/$b.toml"

step "Usage" "module with no subcommand, and with an unknown subcommand or extra arguments, prints its usage and fails."
for args in "" "bogus" "rm" "list extra" "rm one two"; do
  # shellcheck disable=SC2086
  if box root foblet module $args > "$EVIDENCE/usage.txt" 2>&1; then echo "foblet module $args succeeded"; exit 1; fi
  grep -q 'usage: sudo foblet module add <file>' "$EVIDENCE/usage.txt"
  grep -q '       sudo foblet module rm <name>' "$EVIDENCE/usage.txt"
  grep -q '       foblet module list' "$EVIDENCE/usage.txt"
done

step "List with a broken file" "With a module file that does not parse, list fails with that file's error and prints no module."
printf 'x\n' | box put /dev/stdin /etc/foblet/modules/verify-service-module-rm-list-bad.toml
box root chmod 644 /etc/foblet/modules/verify-service-module-rm-list-bad.toml
if box dev foblet module list > "$EVIDENCE/list-bad.txt" 2>&1; then exit 1; fi
grep -q 'module "verify-service-module-rm-list-bad": toml' "$EVIDENCE/list-bad.txt"
if grep -q official "$EVIDENCE/list-bad.txt"; then exit 1; fi
