# Run foblet install again, and see it change nothing, keep an existing config, restart only on a change, and refuse bad input.
# touches: internal/cli/install.go
# covers: foblet install
# expects: install prints nothing when it succeeds, and running it again changes nothing (internal/cli/install.go: install, internal/cli/install.go: writeFile, internal/cli/apply.go: apply) -> Rerun changes nothing, Restore modes
# expects: an existing /etc/foblet/foblet.toml is never touched (internal/cli/install.go: install) -> Keep existing config
# expects: install runs only when every check passed, and a failed check ends the block with "foblet was not installed" (internal/cli/update.go: fetchProgram) -> Reject bad signature, Reject bad checksum, Reject wrong version
# expects: when every check passed but install failed, it prints its error first, and the same command run again in the same folder installs (internal/cli/install.go: install) -> Fail install after checks, Install again in the same folder
# expects: install prints its usage for an argument or an unknown option (internal/cli/install.go: install) -> Refuse usage
# expects: install refuses a user who is not root (internal/cli/cli.go: needRoot; internal/cli/install.go: install) -> Refuse non-root
# expects: install refuses an existing config this version cannot load, before replacing the program (internal/cli/install.go: install) -> Refuse invalid config
# expects: install refuses modules this version cannot load, before replacing the program (internal/cli/install.go: install) -> Refuse invalid module
# expects: with no config yet, install asks for --user when none is given or the user is root (internal/cli/install.go: install) -> Refuse missing user
# expects: with no config yet, install refuses a user that does not exist and writes no config (internal/cli/install.go: install) -> Refuse unknown user
# expects: install restarts a running service when the unit changed (internal/cli/install.go: install, internal/cli/install.go: startService, internal/cli/install.go: writeFile) -> Restart on a changed unit
# expects: an upgrade from a version whose unit left the service more rights restarts it with none of root's capabilities, a limited set of system calls and a host name of its own (internal/cli/install.go: unit, internal/cli/install.go: install) -> Take rights away on upgrade
# expects: install restarts a running service when the program changed (internal/cli/install.go: install, internal/cli/install.go: startService, internal/cli/install.go: writeFile) -> Restart on a changed program
# expects: install starts a service that is not running (internal/cli/install.go: startService) -> Start a stopped service
# expects: install leaves a running service alone when neither program nor unit changed, and puts the file modes back (internal/cli/install.go: startService, internal/cli/install.go: writeFile) -> Rerun changes nothing, Restore modes

bin_path=/usr/local/bin/foblet
unit_path=/etc/systemd/system/foblet.service
toml=/etc/foblet/foblet.toml

cleanup() { for b in fresh rel; do BOX=$b box rm || true; done; }
pid() { box root systemctl show -p MainPID --value foblet.service; }
snap() { box root sh -c "stat -c '%n %i %y %a' $bin_path $unit_path $toml"; }

step "Start box" "A box with foblet installed has the service running."
box up > /dev/null
test "$(box root systemctl is-active foblet.service)" = active
box root cp "$unit_path" /root/unit.orig
box root cp "$toml" /root/toml.orig
pid > "$EVIDENCE/pid-start.txt"
test "$(cat "$EVIDENCE/pid-start.txt")" -gt 0

step "Rerun changes nothing" "A second install prints nothing, and the program, unit, config and the service's process stay as they were."
snap > "$EVIDENCE/snap-before.txt"
box root foblet install > "$EVIDENCE/rerun.txt" 2>&1
test ! -s "$EVIDENCE/rerun.txt"
snap > "$EVIDENCE/snap-after.txt"
cmp "$EVIDENCE/snap-before.txt" "$EVIDENCE/snap-after.txt"
test "$(pid)" = "$(cat "$EVIDENCE/pid-start.txt")"

step "Restore modes" "With the program and unit set to mode 600 and the config to 600, install (run from the same program, as it is not executable) puts the program and unit back to 755 and 644, leaves the config at 600, and does not restart."
box root chmod 600 "$bin_path" "$unit_path" "$toml"
box root /opt/foblet/foblet install > "$EVIDENCE/restore.txt" 2>&1
test ! -s "$EVIDENCE/restore.txt"
test "$(box root stat -c %a "$bin_path")" = 755
test "$(box root stat -c %a "$unit_path")" = 644
test "$(box root stat -c %a "$toml")" = 600
test "$(pid)" = "$(cat "$EVIDENCE/pid-start.txt")"
box root chmod 644 "$toml"

step "Keep existing config" "A config the admin changed stays byte for byte as it was after install --user dev, and nothing is printed."
printf 'user = "other"\n\n[ssh]\nkeys = []\n\n# verify-install-rerun comment\n' | box root sh -c "cat > $toml"
box root cp "$toml" /root/toml.mine
box root foblet install --user dev > "$EVIDENCE/keep.txt" 2>&1
test ! -s "$EVIDENCE/keep.txt"
box root cmp /root/toml.mine "$toml"
box root cp /root/toml.orig "$toml"

step "Restart on a changed unit" "With the unit file edited, install writes the unit back, and the service restarts with a new process."
box root sh -c "echo '# changed' >> $unit_path"
before=$(pid)
box root foblet install > "$EVIDENCE/unit.txt" 2>&1
test ! -s "$EVIDENCE/unit.txt"
box root cmp /root/unit.orig "$unit_path"
test "$(box root systemctl is-active foblet.service)" = active
test "$(pid)" -gt 0
test "$(pid)" != "$before"

step "Take rights away on upgrade" "With the unit of an earlier version, which lacks the newer limits, the service runs with root's capabilities still within reach; install then restarts it with none, with more system call filters and with its own host name."
rights() { box root sh -c 'cat "/proc/$1/status" && readlink "/proc/$1/ns/uts" /proc/1/ns/uts' - "$(pid)" > "$EVIDENCE/$1"; }
box root sed -i -E '/^(ProtectKernelLogs|ProtectClock|ProtectHostname|CapabilityBoundingSet|RestrictNamespaces|RestrictRealtime|RemoveIPC|SystemCall[A-Za-z]*)=/d' "$unit_path"
box root systemctl daemon-reload
box root systemctl restart foblet.service
rights rights-before.txt
if grep -q -E '^CapBnd:\s+0+$' "$EVIDENCE/rights-before.txt"; then exit 1; fi
test "$(tail -n 2 "$EVIDENCE/rights-before.txt" | sort -u | wc -l)" -eq 1
box root foblet install > "$EVIDENCE/upgrade.txt" 2>&1
test ! -s "$EVIDENCE/upgrade.txt"
rights rights-after.txt
grep -q -E '^CapBnd:\s+0+$' "$EVIDENCE/rights-after.txt"
test "$(tail -n 2 "$EVIDENCE/rights-after.txt" | sort -u | wc -l)" -eq 2
filters() { awk '/^Seccomp_filters:/ { print $2 }' "$EVIDENCE/$1"; }
test "$(filters rights-after.txt)" -gt "$(filters rights-before.txt)"

step "Restart on a changed program" "Installing another release's program replaces the installed one and restarts the service with a new process."
release publish v9.9.9
box root curl -fsSL -o /root/foblet-new https://github.com/thanostourik/foblet/releases/download/v9.9.9/foblet-linux-amd64
box root chmod +x /root/foblet-new
before=$(pid)
box root /root/foblet-new install > "$EVIDENCE/program.txt" 2>&1
test ! -s "$EVIDENCE/program.txt"
box root cmp /root/foblet-new "$bin_path"
test "$(box root foblet version)" = v9.9.9
test "$(box root systemctl is-active foblet.service)" = active
test "$(pid)" != "$before"

step "Start a stopped service" "With the service stopped, install starts it again."
box root systemctl stop foblet.service
if box root systemctl is-active --quiet foblet.service; then exit 1; fi
box root foblet install > "$EVIDENCE/start.txt" 2>&1
test ! -s "$EVIDENCE/start.txt"
test "$(box root systemctl is-active foblet.service)" = active

step "Refuse usage" "install with an extra argument, and with an unknown option, prints its usage."
if box root foblet install extra > "$EVIDENCE/usage-arg.txt" 2>&1; then exit 1; fi
grep -q 'usage: sudo foblet install \[--user <name>\]' "$EVIDENCE/usage-arg.txt"
if box root foblet install --bogus > "$EVIDENCE/usage-flag.txt" 2>&1; then exit 1; fi
grep -q 'usage: sudo foblet install \[--user <name>\]' "$EVIDENCE/usage-flag.txt"

step "Refuse non-root" "install run by dev is refused with a hint to use sudo."
if box dev foblet install > "$EVIDENCE/non-root.txt" 2>&1; then exit 1; fi
grep -q '"foblet install" changes the machine: run it with sudo' "$EVIDENCE/non-root.txt"

step "Refuse invalid config" "With an unknown setting in the config, install of the dev build fails naming it, and the installed program and service stay as they were."
installed=$(box root sha256sum "$bin_path")
before=$(pid)
printf 'user = "dev"\nbogus = 1\n' | box root sh -c "cat > $toml"
if box root /opt/foblet/foblet install > "$EVIDENCE/config.txt" 2>&1; then exit 1; fi
grep -q "$toml: unknown setting \"bogus\"" "$EVIDENCE/config.txt"
test "$(box root sha256sum "$bin_path")" = "$installed"
test "$(box root foblet version)" = v9.9.9
test "$(pid)" = "$before"
box root cp /root/toml.orig "$toml"

step "Refuse invalid module" "With a module file whose name is not allowed, install of the dev build fails with the module name rule, and the installed program stays as it was."
box root mkdir -p /etc/foblet/modules
box root sh -c 'echo x > /etc/foblet/modules/Bad_Name.toml'
if box root /opt/foblet/foblet install > "$EVIDENCE/module.txt" 2>&1; then exit 1; fi
grep -q '/etc/foblet/modules: a module file is named <name>.toml' "$EVIDENCE/module.txt"
test "$(box root sha256sum "$bin_path")" = "$installed"
box root rm -f /etc/foblet/modules/Bad_Name.toml

step "Refuse missing user" "On a machine with no config, install with no --user, and with --user root, asks for a user and writes no config or program."
BOX=fresh box up --bare > /dev/null
if BOX=fresh box root /opt/foblet/foblet install > "$EVIDENCE/no-user.txt" 2>&1; then exit 1; fi
grep -q 'which user may use the credentials? Say it with --user <name>' "$EVIDENCE/no-user.txt"
if BOX=fresh box root /opt/foblet/foblet install --user root > "$EVIDENCE/root-user.txt" 2>&1; then exit 1; fi
grep -q 'which user may use the credentials? Say it with --user <name>' "$EVIDENCE/root-user.txt"
BOX=fresh box root sh -c 'test ! -e /etc/foblet/foblet.toml && test ! -e /usr/local/bin/foblet'

step "Refuse unknown user" "With --user naming nobody on the machine, install fails saying the user does not exist, and writes no config or program; with dev it then succeeds."
if BOX=fresh box root /opt/foblet/foblet install --user verify-install-rerun-nobody > "$EVIDENCE/unknown-user.txt" 2>&1; then exit 1; fi
grep -q 'user "verify-install-rerun-nobody" does not exist on this machine' "$EVIDENCE/unknown-user.txt"
BOX=fresh box root sh -c 'test ! -e /etc/foblet/foblet.toml && test ! -e /usr/local/bin/foblet'
BOX=fresh box root /opt/foblet/foblet install --user dev > "$EVIDENCE/fresh-ok.txt" 2>&1
test ! -s "$EVIDENCE/fresh-ok.txt"
test "$(BOX=fresh box root systemctl is-active foblet.service)" = active

step "Reject bad signature" "The README block with a release signed by another key prints a verification failure and 'foblet was not installed', and installs nothing."
BOX=rel box up --bare > /dev/null
release_for_rel() { BOX=rel release "$@"; }
release_for_rel publish v9.9.9 --bad-signature
if BOX=rel readme-install dev > "$EVIDENCE/bad-signature.txt" 2>&1; then exit 1; fi
grep -q 'Signature Verification Failure' "$EVIDENCE/bad-signature.txt"
grep -q 'foblet was not installed: see the lines above' "$EVIDENCE/bad-signature.txt"
BOX=rel box root sh -c 'test ! -e /usr/local/bin/foblet && test ! -e /etc/foblet'

step "Reject bad checksum" "A release whose checksum list is wrong prints FAILED for the program and 'foblet was not installed', and installs nothing."
release_for_rel publish v9.9.9 --bad-checksum
if BOX=rel readme-install dev > "$EVIDENCE/bad-checksum.txt" 2>&1; then exit 1; fi
grep -q 'foblet-linux-amd64: FAILED' "$EVIDENCE/bad-checksum.txt"
grep -q 'foblet was not installed: see the lines above' "$EVIDENCE/bad-checksum.txt"
BOX=rel box root sh -c 'test ! -e /usr/local/bin/foblet && test ! -e /etc/foblet'

step "Reject wrong version" "A release whose program says another version passes both checks, then ends with 'foblet was not installed' and nothing of its own, and installs nothing."
release_for_rel publish v9.9.9 --says v1.0.0
if BOX=rel readme-install dev > "$EVIDENCE/wrong-version.txt" 2>&1; then exit 1; fi
grep -q -x 'Signature Verified Successfully' "$EVIDENCE/wrong-version.txt"
grep -q -x 'foblet-linux-amd64: OK' "$EVIDENCE/wrong-version.txt"
test "$(tail -n 1 "$EVIDENCE/wrong-version.txt")" = 'foblet was not installed: see the lines above'
test "$(wc -l < "$EVIDENCE/wrong-version.txt")" -eq 3
BOX=rel box root sh -c 'test ! -e /usr/local/bin/foblet && test ! -e /etc/foblet'

step "Fail install after checks" "With a good release but --user naming nobody, the block prints both checks, then install's own error first, then 'foblet was not installed'."
release_for_rel publish v9.9.9
BOX=rel box root rm -rf /root/download
if BOX=rel readme-install verify-install-rerun-nobody > "$EVIDENCE/install-fails.txt" 2>&1; then exit 1; fi
grep -q -x 'Signature Verified Successfully' "$EVIDENCE/install-fails.txt"
grep -q -x 'foblet-linux-amd64: OK' "$EVIDENCE/install-fails.txt"
grep -q 'user "verify-install-rerun-nobody" does not exist on this machine' "$EVIDENCE/install-fails.txt"
test "$(tail -n 1 "$EVIDENCE/install-fails.txt")" = 'foblet was not installed: see the lines above'
test "$(grep -n 'does not exist on this machine' "$EVIDENCE/install-fails.txt" | cut -d: -f1)" -lt "$(grep -n 'foblet was not installed' "$EVIDENCE/install-fails.txt" | cut -d: -f1)"

step "Install again in the same folder" "Running the downloaded file's install with --user dev in the same folder installs foblet and prints nothing."
BOX=rel box root sh -c 'cd /root/download && ./foblet-linux-amd64 install --user dev' > "$EVIDENCE/again.txt" 2>&1
test ! -s "$EVIDENCE/again.txt"
test "$(BOX=rel box root foblet version)" = v9.9.9
test "$(BOX=rel box root systemctl is-active foblet.service)" = active
