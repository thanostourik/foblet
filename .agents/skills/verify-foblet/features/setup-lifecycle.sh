# Set foblet up in the README's order (install, credentials, config, apply, status), then remove it by hand.
# touches: internal/cli/apply.go internal/cli/install.go
# covers: foblet apply, foblet install
# expects: foblet is set up in this order (README.md:   Then set it up in this order:) -> Install, Give credentials, Edit config, Apply, Check status
# expects: foblet gets its credentials with foblet set for each entry (README.md:   Give foblet its credentials: `sudo foblet connect passbolt` or `sudo foblet connect bitwarden`, or `sudo foblet set` for each entry.) -> Give credentials
# expects: the config file at /etc/foblet/foblet.toml is edited, and only apply makes the machine follow it (README.md:   Edit `/etc/foblet/foblet.toml` (next section).) -> Edit config, Apply
# expects: apply wires the machine to the config (README.md:   Run `sudo foblet apply`.) -> Apply
# expects: foblet status shows the user, the store and the configured address (README.md:   Check with `foblet status`.) -> Check status
# expects: the removal commands take foblet off the machine: service, unit, drop-in, ssh config, program folders, config, store and user (README.md: ## Removing foblet) -> Remove foblet
# expects: after removal, the include lines for /etc/foblet/gitconfig are deleted from /etc/gitconfig (README.md:   Then delete the `[include]` lines for `/etc/foblet/gitconfig` from `/etc/gitconfig`.) -> Delete include lines

host=git-verify-lifecycle.example.com

step "Install" "On a bare machine, foblet install --user dev sets foblet up; foblet status then shows user dev, an empty store and no Passbolt."
box up --bare > /dev/null
box root /opt/foblet/foblet install --user dev
box dev foblet status > "$EVIDENCE/status-installed.txt"
grep -q '^user       dev$' "$EVIDENCE/status-installed.txt"
grep -q '^store      0 entries$' "$EVIDENCE/status-installed.txt"
grep -q '^source     not connected$' "$EVIDENCE/status-installed.txt"

step "Give credentials" "foblet set saves a login for the git host, and foblet list shows it."
printf 'verify-lifecycle-secret\n' | box root foblet set "https://$host" --username verify-lifecycle-user --secret-file -
box dev foblet list > "$EVIDENCE/list.txt"
grep -q -x "store     https://$host" "$EVIDENCE/list.txt"

step "Edit config" "Adding a local address to the config file does not change the running service: status still lists no address."
box root sh -c 'cat >> /etc/foblet/foblet.toml' << CONFIG

[address.lifecycle]
upstream = "https://$host"
port = 7412
login = "basic"
git = true
CONFIG
box dev cat /etc/foblet/foblet.toml > "$EVIDENCE/foblet.toml"
grep -q -x 'port = 7412' "$EVIDENCE/foblet.toml"
box dev foblet status > "$EVIDENCE/status-before-apply.txt"
sed -n '/^addresses/,$p' "$EVIDENCE/status-before-apply.txt" | grep -q 'none configured'

step "Apply" "foblet apply prints nothing and wires git to the local address: the git config file, the include in /etc/gitconfig and the user services drop-in."
box root foblet apply > "$EVIDENCE/apply.txt" 2>&1
test ! -s "$EVIDENCE/apply.txt"
box root cat /etc/foblet/gitconfig > "$EVIDENCE/gitconfig"
grep -q "insteadOf = https://$host/" "$EVIDENCE/gitconfig"
box root grep -q -x '	path = /etc/foblet/gitconfig' /etc/gitconfig
box root test -s /etc/systemd/system/user@1000.service.d/foblet.conf
box dev git config --get-regexp 'url\..*\.insteadof' > "$EVIDENCE/git-url.txt"
grep -q "https://$host/" "$EVIDENCE/git-url.txt"

step "Check status" "foblet status lists the address with its local address, upstream and login, and reports no problem."
box dev foblet status > "$EVIDENCE/status.txt"
grep -q "^  lifecycle    .* -> https://$host (basic)$" "$EVIDENCE/status.txt"
grep -q "login entry https://$host: loaded from store" "$EVIDENCE/status.txt"
if grep -q 'problem(s)' "$EVIDENCE/status.txt"; then exit 1; fi

step "Remove foblet" "The README's removal commands stop and disable the service and delete its files, store and user."
box root bash -c '
sudo() { "$@"; }
sudo systemctl disable --now foblet.service
sudo rm -rf /etc/systemd/system/foblet.service /etc/systemd/system/user@*.service.d/foblet.conf
sudo rm -rf /etc/ssh/ssh_config.d/50-foblet.conf /usr/local/lib/foblet /usr/local/bin/foblet
sudo rm -rf /etc/foblet /var/lib/foblet
sudo userdel foblet
sudo systemctl daemon-reload
'
if box root systemctl is-active --quiet foblet.service; then exit 1; fi
if box root id foblet > /dev/null 2>&1; then exit 1; fi
if box root getent group foblet > /dev/null; then exit 1; fi
box root sh -c 'for p in /etc/systemd/system/foblet.service /etc/systemd/system/user@1000.service.d/foblet.conf /etc/ssh/ssh_config.d/50-foblet.conf /usr/local/lib/foblet /usr/local/bin/foblet /etc/foblet /var/lib/foblet /run/foblet; do test ! -e $p || { echo "left: $p"; exit 1; }; done'
box root test -e /etc/ssh/ssh_config.d/20-systemd-ssh-proxy.conf

step "Delete include lines" "Deleting the [include] lines of /etc/foblet/gitconfig leaves /etc/gitconfig without any mention of foblet, and git reads no include."
box root git config --system --get-all include.path > "$EVIDENCE/include-before.txt"
grep -q -x /etc/foblet/gitconfig "$EVIDENCE/include-before.txt"
box root sed -i '/^\[include\]$/{N;/\/etc\/foblet\/gitconfig/d}' /etc/gitconfig
box root cat /etc/gitconfig > "$EVIDENCE/gitconfig-after.txt"
if grep -q foblet "$EVIDENCE/gitconfig-after.txt"; then exit 1; fi
if box root git config --system --get-all include.path > "$EVIDENCE/include-after.txt"; then exit 1; fi
test ! -s "$EVIDENCE/include-after.txt"
